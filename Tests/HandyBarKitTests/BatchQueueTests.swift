import XCTest
import Combine
import HandyBarKit

@MainActor
final class BatchQueueTests: XCTestCase {
    // MARK: - Injectable fake engine

    /// Stand-in for Task 6's Core ML engine. Behaviors: immediate success,
    /// gated (waits for `openGate()`, sticky so order never matters),
    /// throw, or partial-write-then-hang-until-cancelled.
    private final class FakeUpscaleEngine: ProgressReportingUpscaleEngine, @unchecked Sendable {
        enum Behavior: Sendable {
            case success
            case gated
            case fail
            case failOnInput(String)
            case partialThenHangOnInput(String)
        }

        let id = "fake"
        private let behavior: Behavior
        private let lock = NSLock()
        private var gateOpened = false
        private var gate: CheckedContinuation<Void, Never>?

        init(_ behavior: Behavior) { self.behavior = behavior }

        /// Idempotent and sticky: safe to call before or after the engine waits.
        func openGate() {
            lock.lock()
            gateOpened = true
            let pending = gate
            gate = nil
            lock.unlock()
            pending?.resume()
        }

        func upscale(input: URL, scale: Int, modelID: String, output: URL) async throws -> URL {
            try await run(input: input, output: output, progress: nil)
        }

        func upscale(input: URL, scale: Int, modelID: String, output: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
            try await run(input: input, output: output, progress: progress)
        }

        private func run(input: URL, output: URL, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
            switch behavior {
            case .success:
                try write(output)
                progress?(1.0)
                return output
            case .gated:
                await waitForGate()
                try write(output)
                progress?(1.0)
                return output
            case .fail:
                throw UpscaleError.unsupportedFormat(input)
            case .failOnInput(let marker):
                if input.path.contains(marker) { throw UpscaleError.unsupportedFormat(input) }
                try write(output)
                progress?(1.0)
                return output
            case .partialThenHangOnInput(let marker):
                if input.path.contains(marker) {
                    // Leave a half-written file behind, then hang; the queue
                    // must delete it when the item is cancelled.
                    try write(output, partial: true)
                    try await Task.sleep(nanoseconds: 600_000_000_000) // throws CancellationError on cancel
                    return output
                }
                try write(output)
                progress?(1.0)
                return output
            }
        }

        private func write(_ url: URL, partial: Bool = false) throws {
            let data = partial ? Data([0x00, 0x01, 0x02]) : Data(repeating: 0xAB, count: 16)
            try data.write(to: url)
        }

        private func waitForGate() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                if gateOpened {
                    lock.unlock()
                    continuation.resume()
                    return
                }
                gate = continuation
                lock.unlock()
            }
        }
    }

    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("handybar-batch-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Existence-only input marker; the fake engine never decodes pixels.
    private func makeInput(in dir: URL, _ name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: url)
        return url
    }

    private func item(_ queue: BatchQueue, _ id: UUID) -> QueueItem? {
        queue.items.first(where: { $0.id == id })
    }

    /// Polls `condition` on the main actor until true; fails the test on timeout.
    private func pollUntil(timeout: TimeInterval = 5.0, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("pollUntil timed out waiting for condition")
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func successQueue(storeURL: URL, maxConcurrent: Int = 1) -> BatchQueue {
        BatchQueue(engineFactory: { _ in FakeUpscaleEngine(.success) },
                   storeURL: storeURL, maxConcurrent: maxConcurrent)
    }

    // MARK: - Tests

    func test_enqueue_resolves_output_with_naming_and_directory_override() throws {
        let dir = try makeTempDir()
        let input = try makeInput(in: dir, "photo.png")
        let other = dir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        // Target already exists in the override directory → collision suffix -1.
        try Data().write(to: other.appendingPathComponent("photo_handybar_4x_x4plus.png"))

        let queue = successQueue(storeURL: dir.appendingPathComponent("queue.json"))
        let nextToInput = try queue.enqueue(input: input, scale: 4, modelID: "x4plus")
        XCTAssertEqual(nextToInput.outputURL, dir.appendingPathComponent("photo_handybar_4x_x4plus.png"))
        XCTAssertEqual(nextToInput.state, .queued)
        XCTAssertEqual(nextToInput.progress, 0)
        XCTAssertFalse(nextToInput.softWarning)

        let overridden = try queue.enqueue(input: input, scale: 4, modelID: "x4plus",
                                           outputFormat: "png", outputDirectory: other)
        XCTAssertEqual(overridden.outputURL, other.appendingPathComponent("photo_handybar_4x_x4plus-1.png"))
    }

    func test_enqueue_soft_warning_over_50mp() throws {
        let dir = try makeTempDir()
        let input = try makeInput(in: dir, "big.png")

        let big = BatchQueue(engineFactory: { _ in FakeUpscaleEngine(.success) },
                             storeURL: dir.appendingPathComponent("queue.json"),
                             pixelSizeProvider: { _ in (width: 8000, height: 7000) }) // 56 MP
        let bigItem = try big.enqueue(input: input, scale: 4, modelID: "x4plus")
        XCTAssertTrue(bigItem.softWarning)

        let small = BatchQueue(engineFactory: { _ in FakeUpscaleEngine(.success) },
                               storeURL: dir.appendingPathComponent("queue2.json"),
                               pixelSizeProvider: { _ in (width: 4000, height: 3000) }) // 12 MP
        let smallItem = try small.enqueue(input: input, scale: 4, modelID: "x4plus")
        XCTAssertFalse(smallItem.softWarning)
    }

    func test_soft_warning_predicate_boundary() {
        XCTAssertFalse(UpscaleLimits.exceedsSoftWarning(width: 5000, height: 10_000)) // exactly 50 MP
        XCTAssertTrue(UpscaleLimits.exceedsSoftWarning(width: 5001, height: 10_000))
    }

    func test_start_runs_items_up_to_max_concurrent() async throws {
        let dir = try makeTempDir()
        var created: [FakeUpscaleEngine] = []
        let queue = BatchQueue(
            engineFactory: {
                _ in
                let engine = FakeUpscaleEngine(.gated)
                created.append(engine)
                return engine
            },
            storeURL: dir.appendingPathComponent("queue.json"),
            maxConcurrent: 2)
        for name in ["a", "b", "c"] {
            _ = try queue.enqueue(input: try makeInput(in: dir, "\(name).png"), scale: 2, modelID: "m")
        }

        queue.start()
        try await pollUntil { created.count == 2 }
        XCTAssertEqual(queue.items.filter { $0.state == .running }.count, 2)
        XCTAssertEqual(queue.items.filter { $0.state == .queued }.count, 1)

        created.forEach { $0.openGate() }
        try await pollUntil { created.count == 3 } // freed slot picks up the third item
        created[2].openGate()
        // Terminal rows leave the queue immediately (owner ruling
        // 2026-12-13): all three complete → the list empties out.
        try await pollUntil { queue.items.isEmpty }
        XCTAssertEqual(created.count, 3)
    }

    func test_failure_isolation_one_bad_input_others_continue() async throws {
        let dir = try makeTempDir()
        let queue = BatchQueue(engineFactory: { _ in FakeUpscaleEngine(.failOnInput("bad")) },
                               storeURL: dir.appendingPathComponent("queue.json"))
        let good1 = try queue.enqueue(input: try makeInput(in: dir, "good1.png"), scale: 2, modelID: "m")
        let bad = try queue.enqueue(input: try makeInput(in: dir, "bad.png"), scale: 2, modelID: "m")
        let good2 = try queue.enqueue(input: try makeInput(in: dir, "good2.png"), scale: 2, modelID: "m")

        queue.start()
        // Completed and failed rows both leave the queue immediately (owner
        // ruling 2026-12-13), so the queue empties once all three reach a
        // terminal state; failure observability moves to the output files
        // (and os_log for the error text).
        try await pollUntil { queue.items.isEmpty }

        // Survivors' outputs were really written; the bad item's was not.
        XCTAssertTrue(FileManager.default.fileExists(atPath: good1.outputURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: good2.outputURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bad.outputURL.path))
    }

    func test_unwritable_output_directory_fails_item_with_writeFailed() async throws {
        let dir = try makeTempDir()
        let missing = dir.appendingPathComponent("no-such-dir", isDirectory: true)
        var enginesCreated = 0
        let queue = BatchQueue(
            engineFactory: {
                _ in
                enginesCreated += 1
                return FakeUpscaleEngine(.success)
            },
            storeURL: dir.appendingPathComponent("queue.json"))
        let doomed = try queue.enqueue(input: try makeInput(in: dir, "photo.png"), scale: 4,
                                       modelID: "m", outputDirectory: missing)
        let survivor = try queue.enqueue(input: try makeInput(in: dir, "ok.png"), scale: 4, modelID: "m")

        queue.start()
        // The doomed item fails fast (unwritable output directory) and leaves
        // the queue immediately — failed rows are no longer kept (owner
        // ruling 2026-12-13), so the observable contract is engine-count and
        // file-system effects rather than a .failed row.
        try await pollUntil { item(queue, survivor.id) == nil } // queue drained
        XCTAssertEqual(enginesCreated, 1, "engine must not run for an unwritable output directory")
        XCTAssertTrue(FileManager.default.fileExists(atPath: survivor.outputURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: doomed.outputURL.path))
    }

    func test_cancel_mid_run_leaves_no_partial_output_and_continues() async throws {
        let dir = try makeTempDir()
        let queue = BatchQueue(
            engineFactory: { _ in FakeUpscaleEngine(.partialThenHangOnInput("slow")) },
            storeURL: dir.appendingPathComponent("queue.json"))
        let slow = try queue.enqueue(input: try makeInput(in: dir, "slow.png"), scale: 2, modelID: "m")
        let fast = try queue.enqueue(input: try makeInput(in: dir, "fast.png"), scale: 2, modelID: "m")

        queue.start()
        try await pollUntil { item(queue, slow.id)?.state == .running }
        try await pollUntil { FileManager.default.fileExists(atPath: slow.outputURL.path) }

        queue.cancel(id: slow.id)
        try await pollUntil { item(queue, slow.id)?.state == .cancelled }
        XCTAssertFalse(FileManager.default.fileExists(atPath: slow.outputURL.path),
                       "cancelled item must not leave partial output behind")

        // A cancelled item does not block the queue: the fast item completes
        // and leaves the queue; only the cancelled row remains (cancelled rows
        // stay for retry — owner-approved mockup frame 4).
        try await pollUntil { item(queue, fast.id) == nil }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fast.outputURL.path))
        XCTAssertEqual(queue.items.map(\.id), [slow.id])
    }

    func test_persistence_roundtrip_and_running_becomes_interrupted_on_reload() async throws {
        let dir = try makeTempDir()
        let store = dir.appendingPathComponent("queue.json")
        let queue = BatchQueue(engineFactory: { _ in FakeUpscaleEngine(.gated) }, storeURL: store)
        let first = try queue.enqueue(input: try makeInput(in: dir, "a.png"), scale: 2, modelID: "m")
        let second = try queue.enqueue(input: try makeInput(in: dir, "b.png"), scale: 2, modelID: "m")
        queue.start()
        try await pollUntil { item(queue, first.id)?.state == .running }
        // Store now holds: first running, second queued.

        let reloaded = successQueue(storeURL: store)
        XCTAssertEqual(reloaded.items.count, 2)
        XCTAssertEqual(item(reloaded, first.id)?.state, .interrupted, "running becomes interrupted on reload")
        XCTAssertEqual(item(reloaded, second.id)?.state, .queued)
        XCTAssertEqual(item(reloaded, second.id)?.inputURL, second.inputURL) // full roundtrip

        // Interrupted items NEVER auto-run; start() only promotes queued.
        reloaded.start()
        // second completes and leaves the queue (terminal rows are removed
        // immediately, owner ruling 2026-12-13); first stays interrupted.
        try await pollUntil { item(reloaded, second.id) == nil }
        XCTAssertEqual(item(reloaded, first.id)?.state, .interrupted)

        // A fresh load sees only the non-terminal row: completed rows are
        // removed as they finish and are never resurrected by loads.
        let fresh = successQueue(storeURL: store)
        XCTAssertEqual(fresh.items.map(\.id), [first.id])
        XCTAssertEqual(item(fresh, first.id)?.state, .interrupted)

        // retry(id:) moves interrupted back to queued; it then runs,
        // completes, and leaves the queue.
        reloaded.retry(id: first.id)
        try await pollUntil { item(reloaded, first.id) == nil }
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.outputURL.path))
    }

    func test_corrupt_store_json_starts_clean() throws {
        let dir = try makeTempDir()
        let store = dir.appendingPathComponent("queue.json")
        try "{not json at all".write(to: store, atomically: true, encoding: .utf8)

        let queue = successQueue(storeURL: store)
        XCTAssertTrue(queue.items.isEmpty, "corrupt store must yield a clean empty queue")

        // The queue still works and overwrites the corrupt store on first change.
        let item = try queue.enqueue(input: try makeInput(in: dir, "a.png"), scale: 2, modelID: "m")
        let data = try Data(contentsOf: store)
        let decoded = try JSONDecoder().decode([QueueItem].self, from: data)
        XCTAssertEqual(decoded.map(\.id), [item.id])
    }

    /// Owner ruling 2026-12-13: failed rows leave the queue immediately —
    /// there is no retry button for them anymore; redoing failed work means
    /// dropping the file again (a fresh enqueue).
    func test_failed_item_leaves_queue_and_is_redone_by_reenqueue() async throws {
        let dir = try makeTempDir()
        var enginesCreated = 0
        let queue = BatchQueue(
            engineFactory: {
                _ in
                enginesCreated += 1
                return FakeUpscaleEngine(.fail)
            },
            storeURL: dir.appendingPathComponent("queue.json"))
        let item = try queue.enqueue(input: try makeInput(in: dir, "a.png"), scale: 2, modelID: "m")

        queue.start()
        // The failed item leaves the queue as soon as it fails...
        try await pollUntil { self.item(queue, item.id) == nil }
        XCTAssertEqual(enginesCreated, 1)
        // ...and retry(id:) on a vanished id is a no-op.
        queue.retry(id: item.id)
        XCTAssertEqual(enginesCreated, 1, "retry of a removed item must not re-run anything")

        // Redoing failed work = dropping the file again: a fresh enqueue runs
        // (and fails again, then leaves the queue the same way).
        let requeued = try queue.enqueue(input: try makeInput(in: dir, "a.png"), scale: 2, modelID: "m")
        queue.start()
        try await pollUntil { self.item(queue, requeued.id) == nil }
        XCTAssertEqual(enginesCreated, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: requeued.outputURL.path),
                       "the engine failed — no output was written")
    }

    func test_persistence_error_surfaces_when_store_unwritable() throws {
        let dir = try makeTempDir()
        // A regular file standing where the queue's store directory should be:
        // both createDirectory and the atomic write fail.
        let blocker = dir.appendingPathComponent("blocker")
        try Data().write(to: blocker)
        let queue = successQueue(storeURL: blocker.appendingPathComponent("queue.json"))
        XCTAssertNil(queue.persistenceError)

        // The in-memory queue keeps working...
        let item = try queue.enqueue(input: try makeInput(in: dir, "a.png"), scale: 2, modelID: "m")
        XCTAssertEqual(queue.items.map(\.id), [item.id])
        // ...but the failed write is no longer silent (Task 9 minor #3).
        XCTAssertNotNil(queue.persistenceError)
    }

    func test_retry_cancelled_item_requeues_and_runs() async throws {
        let dir = try makeTempDir()
        let queue = successQueue(storeURL: dir.appendingPathComponent("queue.json"))
        let first = try queue.enqueue(input: try makeInput(in: dir, "a.png"), scale: 2, modelID: "m")

        // Cancel while queued → outright cancellation, no engine involved.
        queue.cancel(id: first.id)
        XCTAssertEqual(item(queue, first.id)?.state, .cancelled)

        // Owner ruling (Task 8 mockup annotation ②): retry also applies to
        // cancelled items — they requeue and run to completion (then leave
        // the queue like every terminal-completed row).
        queue.retry(id: first.id)
        try await pollUntil { self.item(queue, first.id) == nil }
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.outputURL.path))
    }

    /// Task 9 review (Important #1) precondition: the upscaler window observes
    /// only `UpscalerController`, which forwards `queue.objectWillChange`.
    /// This test pins the queue-side half of that contract — every mutation
    /// path the UI depends on must signal `objectWillChange`: enqueue,
    /// cancel, retry (including running it to completion, the path a
    /// cached-engine retry takes), and the `persistenceError` write.
    func test_object_will_change_signals_on_all_ui_relevant_mutations() async throws {
        let dir = try makeTempDir()
        let queue = successQueue(storeURL: dir.appendingPathComponent("queue.json"))
        var signals = 0
        let cancellable = queue.objectWillChange.sink { signals += 1 }
        defer { cancellable.cancel() }

        let first = try queue.enqueue(input: try makeInput(in: dir, "a.png"), scale: 2, modelID: "m")
        XCTAssertGreaterThan(signals, 0, "enqueue must signal objectWillChange")

        let beforeCancel = signals
        queue.cancel(id: first.id)
        XCTAssertEqual(item(queue, first.id)?.state, .cancelled)
        XCTAssertGreaterThan(signals, beforeCancel, "cancel must signal objectWillChange")

        let beforeRetry = signals
        queue.retry(id: first.id)
        // Runs to completion and leaves the queue — both the state mutation
        // and the removal must signal objectWillChange.
        try await pollUntil { self.item(queue, first.id) == nil }
        XCTAssertGreaterThan(signals, beforeRetry,
                             "retry → run → completion → removal must signal objectWillChange")

        // persistenceError writes signal too (the note renders off the queue).
        let blocker = dir.appendingPathComponent("blocker")
        try Data().write(to: blocker)
        let broken = successQueue(storeURL: blocker.appendingPathComponent("queue.json"))
        var brokenSignals = 0
        let brokenCancellable = broken.objectWillChange.sink { brokenSignals += 1 }
        defer { brokenCancellable.cancel() }
        _ = try broken.enqueue(input: try makeInput(in: dir, "b.png"), scale: 2, modelID: "m")
        XCTAssertNotNil(broken.persistenceError)
        XCTAssertGreaterThan(brokenSignals, 0,
                             "a failed persistence write must signal objectWillChange")
    }

    /// Owner ruling 2026-12-13: stores written by older builds still hold
    /// completed/failed rows; loads must strip them so existing history
    /// disappears on upgrade. Cancelled/interrupted rows survive (they're
    /// retryable limbo, not history).
    func test_load_strips_legacy_terminal_rows() throws {
        let dir = try makeTempDir()
        let store = dir.appendingPathComponent("queue.json")
        let a = try makeInput(in: dir, "a.png")
        let b = try makeInput(in: dir, "b.png")
        let c = try makeInput(in: dir, "c.png")
        func row(_ id: String, _ input: URL, _ state: String) -> String {
            let output = input.deletingLastPathComponent()
                .appendingPathComponent("\(input.deletingPathExtension().lastPathComponent)_out.png")
            return """
            {"id":"\(id)","inputURL":"\(input.absoluteString)","scale":2,"modelID":"m","outputURL":"\(output.absoluteString)","outputFormat":"png","state":"\(state)","progress":1.0,"errorMessage":null,"softWarning":false}
            """
        }
        let json = "[" + [
            row("11111111-1111-1111-1111-111111111111", a, "completed"),
            row("22222222-2222-2222-2222-222222222222", b, "failed"),
            row("33333333-3333-3333-3333-333333333333", c, "cancelled"),
        ].joined(separator: ",") + "]"
        try Data(json.utf8).write(to: store)

        let queue = successQueue(storeURL: store)
        XCTAssertEqual(queue.items.count, 1,
                       "completed/failed rows are stripped on load; the cancelled row stays")
        XCTAssertEqual(queue.items.first?.id, UUID(uuidString: "33333333-3333-3333-3333-333333333333"))
        XCTAssertEqual(queue.items.first?.state, .cancelled)
    }
}