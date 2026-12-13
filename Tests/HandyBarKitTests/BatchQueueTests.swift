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
        try await pollUntil { queue.items.allSatisfy { $0.state == .completed } }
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
        try await pollUntil { queue.items.allSatisfy { $0.state == .completed || $0.state == .failed } }

        XCTAssertEqual(item(queue, good1.id)?.state, .completed)
        XCTAssertEqual(item(queue, good2.id)?.state, .completed)
        XCTAssertEqual(item(queue, bad.id)?.state, .failed)
        XCTAssertNotNil(item(queue, bad.id)?.errorMessage)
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
        try await pollUntil { item(queue, doomed.id)?.state == .failed }
        XCTAssertEqual(item(queue, doomed.id)?.errorMessage?.contains("writeFailed"), true)
        // The queue keeps going past the failed item.
        try await pollUntil { item(queue, survivor.id)?.state == .completed }
        XCTAssertEqual(enginesCreated, 1, "engine must not run for an unwritable output directory")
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

        // A cancelled item does not block the queue.
        try await pollUntil { item(queue, fast.id)?.state == .completed }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fast.outputURL.path))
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
        try await pollUntil { item(reloaded, second.id)?.state == .completed }
        XCTAssertEqual(item(reloaded, first.id)?.state, .interrupted)

        // Completed state roundtrips to a fresh queue instance.
        let fresh = successQueue(storeURL: store)
        XCTAssertEqual(item(fresh, second.id)?.state, .completed)
        XCTAssertEqual(item(fresh, first.id)?.state, .interrupted)

        // retry(id:) moves interrupted back to queued (and it then runs).
        reloaded.retry(id: first.id)
        try await pollUntil { item(reloaded, first.id)?.state == .completed }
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

    func test_retry_failed_item() async throws {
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
        try await pollUntil { self.item(queue, item.id)?.state == .failed }
        XCTAssertEqual(enginesCreated, 1)

        queue.retry(id: item.id)
        // Retry requeues and the free slot picks it up again (engine fails again).
        try await pollUntil { enginesCreated == 2 && self.item(queue, item.id)?.state == .failed }
        XCTAssertEqual(enginesCreated, 2)
        XCTAssertNotNil(self.item(queue, item.id)?.errorMessage)

        // Retry on a completed item is a no-op.
        let okQueue = successQueue(storeURL: dir.appendingPathComponent("queue2.json"))
        let done = try okQueue.enqueue(input: try makeInput(in: dir, "b.png"), scale: 2, modelID: "m")
        okQueue.start()
        try await pollUntil { self.item(okQueue, done.id)?.state == .completed }
        okQueue.retry(id: done.id)
        XCTAssertEqual(self.item(okQueue, done.id)?.state, .completed)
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
        // cancelled items — they requeue and run like failed ones.
        queue.retry(id: first.id)
        try await pollUntil { self.item(queue, first.id)?.state == .completed }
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
        try await pollUntil { self.item(queue, first.id)?.state == .completed }
        XCTAssertEqual(item(queue, first.id)?.state, .completed)
        XCTAssertGreaterThan(signals, beforeRetry,
                             "retry → run → completion must signal objectWillChange")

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

    func test_clear_completed_removes_completed_only() async throws {
        let dir = try makeTempDir()
        let queue = BatchQueue(engineFactory: { _ in FakeUpscaleEngine(.failOnInput("bad")) },
                               storeURL: dir.appendingPathComponent("queue.json"))
        let good = try queue.enqueue(input: try makeInput(in: dir, "good.png"), scale: 2, modelID: "m")
        let bad = try queue.enqueue(input: try makeInput(in: dir, "bad.png"), scale: 2, modelID: "m")
        queue.start()
        try await pollUntil {
            self.item(queue, good.id)?.state == .completed && self.item(queue, bad.id)?.state == .failed
        }

        queue.clearCompleted()
        XCTAssertEqual(queue.items.map(\.id), [bad.id])
    }
}