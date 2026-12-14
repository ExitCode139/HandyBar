import Combine
import Foundation
import os

/// Lifecycle state of a queued upscale job.
public enum QueueItemState: String, Codable, Sendable {
    case queued
    case running
    case completed
    case failed
    case cancelled
    /// Was `running` when the queue reloaded from disk (e.g. after a quit).
    /// Never auto-runs — only `retry(id:)` moves it back to `queued`.
    case interrupted
}

/// One unit of batch work, persisted with the queue.
public struct QueueItem: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let inputURL: URL
    public let scale: Int
    public let modelID: String
    /// Resolved at enqueue time (collision-aware per spec §5.3).
    public let outputURL: URL
    public let outputFormat: String
    public var state: QueueItemState
    public var progress: Double
    public var errorMessage: String?
    public var softWarning: Bool
}

/// Runs a batch of upscale jobs through a `ProgressReportingUpscaleEngine`:
/// at most `maxConcurrent` jobs at a time, per-item failure isolation,
/// cooperative cancellation, and JSON persistence of every state change.
///
/// Finished rows are not history (owner ruling 2026-12-13): `completed` and
/// `failed` items leave the queue the moment they reach a terminal state —
/// completed output is already on disk, and failed work is redone by dropping
/// the file again. `cancelled`/`interrupted` rows stay (retryable limbo per
/// the approved mockup, frame 4), and loads strip terminal rows left behind
/// by older builds.
///
/// Main-actor isolated: all mutations happen on the main thread, so SwiftUI
/// can observe `items` directly. Engine work itself runs off-main inside the
/// engine's async method.
@MainActor
public final class BatchQueue: ObservableObject {
    @Published public private(set) var items: [QueueItem] = []

    /// Set when the JSON queue-state write fails (unwritable store, full
    /// disk); `nil` once a write succeeds again. Write failures never block
    /// the in-memory queue — this is the UI's only signal that queue state
    /// isn't persisting (Task 9 minor #3).
    @Published public private(set) var persistenceError: String?

    private let engineFactory: (String) throws -> ProgressReportingUpscaleEngine
    private let storeURL: URL
    private let maxConcurrent: Int
    private let fileManager: FileManager
    private let pixelSizeProvider: (URL) -> (width: Int, height: Int)?
    private var tasks: [UUID: Task<Void, Never>] = [:]

    /// Terminal rows leave the queue immediately (see class doc), so failures
    /// are no longer observable via `items` — this log is the debug trail.
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "Upscaler")

    /// - Parameter engineFactory: Builds the engine for a model ID; a throwing
    ///   factory fails just that item, not the queue.
    /// - Parameter storeURL: JSON queue state is written here atomically on
    ///   every state change. Missing/corrupt content at init yields an empty
    ///   queue (never a crash, never a retry loop).
    /// - Parameter pixelSizeProvider: Seam for the >50MP soft warning; defaults
    ///   to header-only probing via `UpscaleLimits.pixelSize(of:)`.
    public init(engineFactory: @escaping (String) throws -> ProgressReportingUpscaleEngine,
                storeURL: URL,
                maxConcurrent: Int = 1,
                fileManager: FileManager = .default,
                pixelSizeProvider: ((URL) -> (width: Int, height: Int)?)? = nil) {
        self.engineFactory = engineFactory
        self.storeURL = storeURL
        self.maxConcurrent = max(1, maxConcurrent)
        self.fileManager = fileManager
        self.pixelSizeProvider = pixelSizeProvider ?? UpscaleLimits.pixelSize
        self.items = Self.load(from: storeURL, fileManager: fileManager)
    }

    // MARK: - Public API

    /// Adds a job. The output path is resolved now: next to the input via
    /// `OutputNaming`, or — when `outputDirectory` is given — the same
    /// filename written into that directory (collision suffix still applies).
    /// Throws `.unsupportedFormat(input)` when the input file is gone.
    public func enqueue(input: URL, scale: Int, modelID: String,
                        outputFormat: String = "png", outputDirectory: URL? = nil) throws -> QueueItem {
        guard fileManager.fileExists(atPath: input.path) else {
            throw UpscaleError.unsupportedFormat(input)
        }
        let output = resolveOutput(input: input, scale: scale, modelID: modelID,
                                   format: outputFormat, directory: outputDirectory)
        var softWarning = false
        if let size = pixelSizeProvider(input) {
            softWarning = UpscaleLimits.exceedsSoftWarning(width: size.width, height: size.height)
        }
        let item = QueueItem(id: UUID(), inputURL: input, scale: scale, modelID: modelID,
                             outputURL: output, outputFormat: outputFormat,
                             state: .queued, progress: 0, errorMessage: nil, softWarning: softWarning)
        items.append(item)
        persist()
        return item
    }

    /// Promotes queued items to running while concurrency slots are free.
    /// `interrupted` items never auto-run; only `retry(id:)` requeues them.
    public func start() {
        promoteQueued()
    }

    /// Cancels a queued item outright, or a running item cooperatively: the
    /// engine observes the cancellation, the item ends up `cancelled`, any
    /// partial output is deleted, and the freed slot lets the queue continue.
    public func cancel(id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        switch item.state {
        case .queued:
            mutate(id) { $0.state = .cancelled }
        case .running:
            tasks[id]?.cancel()
        case .completed, .failed, .cancelled, .interrupted:
            break
        }
    }

    /// Moves a `cancelled` or `interrupted` item back to `queued` and resumes
    /// processing. No-op for any other state. (Cancelled items are retryable
    /// per the owner-approved interaction spec — mockup frame 4, annotation
    /// ②. Failed items no longer sit in the queue — they leave it on failure,
    /// owner ruling 2026-12-13 — so redoing failed work means dropping the
    /// file again; the `.failed` case in the guard below is kept only as a
    /// defensive no-op.)
    public func retry(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard items[index].state == .failed || items[index].state == .cancelled
                || items[index].state == .interrupted else { return }
        items[index].state = .queued
        items[index].progress = 0
        items[index].errorMessage = nil
        persist()
        promoteQueued()
    }

    // MARK: - State machine

    private func promoteQueued() {
        while runningCount < maxConcurrent {
            guard let next = items.first(where: { $0.state == .queued }) else { return }
            launch(next)
        }
    }

    private var runningCount: Int {
        items.filter { $0.state == .running }.count
    }

    private func launch(_ item: QueueItem) {
        mutate(item.id) { $0.state = .running }

        // Fail fast when the output directory vanished or isn't writable
        // (owner ruling: surfaces as `.writeFailed` on the item; queue continues).
        let outputDirectory = item.outputURL.deletingLastPathComponent()
        guard fileManager.fileExists(atPath: outputDirectory.path),
              fileManager.isWritableFile(atPath: outputDirectory.path) else {
            mutate(item.id) {
                $0.state = .failed
                $0.errorMessage = String(describing: UpscaleError.writeFailed(item.outputURL))
            }
            Self.logger.error("Output directory unwritable — item failed and left the queue: \(item.outputURL.path, privacy: .public)")
            removeTerminalItems()
            return
        }

        let engine: ProgressReportingUpscaleEngine
        do {
            engine = try engineFactory(item.modelID)
        } catch {
            mutate(item.id) {
                $0.state = .failed
                $0.errorMessage = "engine unavailable: \(error)"
            }
            Self.logger.error("Engine unavailable — item failed and left the queue: \(error.localizedDescription, privacy: .public)")
            removeTerminalItems()
            return
        }

        let id = item.id
        let outputURL = item.outputURL
        tasks[id] = Task {
            do {
                let written = try await engine.upscale(input: item.inputURL, scale: item.scale,
                                                       modelID: item.modelID, output: item.outputURL,
                                                       progress: { [weak self] value in
                    Task { @MainActor [weak self] in
                        self?.applyProgress(id: id, value: value)
                    }
                })
                _ = written
                try Task.checkCancellation() // cancellation wins even if the engine finished
                mutate(id) {
                    $0.state = .completed
                    $0.progress = 1
                    $0.errorMessage = nil
                }
                removeTerminalItems()
            } catch is CancellationError {
                // A cancelled item leaves no partial output behind and never
                // blocks the queue.
                try? fileManager.removeItem(at: outputURL)
                mutate(id) {
                    $0.state = .cancelled
                    $0.errorMessage = nil
                }
            } catch {
                mutate(id) {
                    $0.state = .failed
                    $0.errorMessage = String(describing: error)
                }
                Self.logger.error("Upscale failed — item left the queue: \(item.inputURL.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
                removeTerminalItems()
            }
            tasks[id] = nil
            promoteQueued()
        }
    }

    /// Progress ticks update memory only; they deliberately don't hit disk.
    /// Late ticks for non-running items (e.g. after cancellation) are dropped.
    private func applyProgress(id: UUID, value: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].state == .running else { return }
        items[index].progress = min(max(value, 0), 1)
    }

    private func mutate(_ id: UUID, _ body: (inout QueueItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        body(&items[index])
        persist()
    }

    /// Removes `completed`/`failed` rows (owner ruling 2026-12-13) and
    /// persists. Called right after every terminal transition so the list
    /// only ever shows active work plus retryable limbo (cancelled/interrupted).
    private func removeTerminalItems() {
        let survivors = items.filter { $0.state != .completed && $0.state != .failed }
        guard survivors.count != items.count else { return }
        items = survivors
        persist()
    }

    // MARK: - Output naming

    private func resolveOutput(input: URL, scale: Int, modelID: String, format: String, directory: URL?) -> URL {
        guard let directory else {
            return OutputNaming.outputURL(for: input, scale: scale, modelID: modelID, targetFormat: format)
        }
        let stem = "\(input.deletingPathExtension().lastPathComponent)_handybar_\(scale)x_\(modelID)"
        var candidate = directory.appendingPathComponent("\(stem).\(format)")
        var suffix = 1
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(stem)-\(suffix).\(format)")
            suffix += 1
        }
        return candidate
    }

    // MARK: - Persistence

    /// Writes the queue to `storeURL` atomically. Write failures (unwritable
    /// store, full disk) don't block the in-memory queue; they surface through
    /// `persistenceError` so the UI can tell the user queue state isn't
    /// persisting (Task 9 minor #3).
    private func persist() {
        do {
            let data = try JSONEncoder().encode(items)
            try fileManager.createDirectory(at: storeURL.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
            try data.write(to: storeURL, options: .atomic)
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }

    /// Loads persisted items; missing or corrupt JSON yields a clean empty
    /// queue. Items left `running` by a previous session become `interrupted`.
    private static func load(from url: URL, fileManager: FileManager) -> [QueueItem] {
        guard let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode([QueueItem].self, from: data) else {
            return []
        }
        // Legacy cleanup (owner ruling 2026-12-13): terminal rows are no
        // longer persisted — strip completed/failed entries left by older
        // builds so existing stores don't resurrect history on reload.
        decoded.removeAll { $0.state == .completed || $0.state == .failed }
        for index in decoded.indices where decoded[index].state == .running {
            decoded[index].state = .interrupted
        }
        return decoded
    }
}