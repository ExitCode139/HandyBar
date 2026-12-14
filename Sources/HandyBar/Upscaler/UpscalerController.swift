import AppKit
import Combine
import Foundation
import HandyBarKit
import os

/// One input file the user dropped that could not be queued because it was
/// missing or unreadable at add time. Shown as a failed-style row with the
/// localized 「文件不存在或无法读取」 message (Task 9 minor #2: a UI-side
/// pre-check instead of the misleading `.unsupportedFormat` decode error).
struct RejectedInput: Identifiable, Equatable {
    let id: UUID
    let url: URL
}

/// Header-probed pixel dimensions of an input file, for list metadata and the
/// soft-warning copy.
struct InputImageSize: Equatable {
    let width: Int
    let height: Int

    var pixelCount: Int { width * height }
}

/// Engine instances cached per model ID, plus the remembered resolution
/// failure for models that failed to resolve/download/load. The batch queue's
/// synchronous `engineFactory` looks engines up here; `UpscalerController`
/// fills the cache asynchronously before starting/retrying.
///
/// Not actor-isolated itself: every access happens on the main thread through
/// the `@MainActor` controller or the `@MainActor` batch queue.
final class UpscaleEngineCache {
    private var engines: [String: ProgressReportingUpscaleEngine] = [:]
    private var failures: [String: Error] = [:]

    var resolvedModelIDs: Set<String> { Set(engines.keys) }

    /// The cached engine, or the remembered resolution failure; throws
    /// `.modelNotFound` when the model was never resolved at all.
    func engine(for modelID: String) throws -> ProgressReportingUpscaleEngine {
        if let engine = engines[modelID] { return engine }
        throw failures[modelID] ?? UpscaleError.modelNotFound(modelID)
    }

    func store(_ engine: ProgressReportingUpscaleEngine, for modelID: String) {
        engines[modelID] = engine
        failures[modelID] = nil
    }

    func recordFailure(_ error: Error, for modelID: String) {
        failures[modelID] = error
    }
}

/// Thin main-actor coordinator between the upscaler window and the Kit layer:
/// holds the `BatchQueue`, `ModelManager`, and `SettingsStore` references,
/// filters/pre-checks dropped files, caches engines per model ID, and exposes
/// the derived state the window renders.
@MainActor
final class UpscalerController: ObservableObject {

    // MARK: - Observed state

    /// Model picked in the window (initialized from settings, validated
    /// against the manifest so a stale id can't strand the picker).
    @Published var selectedModelID: String

    /// Scale picked in the window (2 or 4; initialized from settings).
    @Published var selectedScale: Int

    /// Files rejected by the pre-enqueue readability check (minor #2).
    @Published private(set) var rejectedInputs: [RejectedInput] = []

    /// Header-probed dimensions per queue item (list metadata + warning copy).
    @Published private(set) var imageSizes: [UUID: InputImageSize] = [:]

    /// True while engines for queued models are being resolved (bundled load
    /// or on-demand download); the Start button reflects it.
    @Published private(set) var isResolvingEngines = false

    let queue: BatchQueue
    let modelManager: ModelManager

    private let settings: SettingsStore
    private let fileManager: FileManager
    private let engineCache: UpscaleEngineCache
    private var cancellables = Set<AnyCancellable>()

    init(queue: BatchQueue,
         modelManager: ModelManager,
         settings: SettingsStore,
         engineCache: UpscaleEngineCache = UpscaleEngineCache(),
         fileManager: FileManager = .default) {
        self.queue = queue
        self.modelManager = modelManager
        self.settings = settings
        self.engineCache = engineCache
        self.fileManager = fileManager

        // Settings defaults, validated: an id missing from the manifest (e.g.
        // after a manifest change) falls back to the first entry; any scale
        // other than 2 clamps to 4 (the engine's supported set).
        if modelManager.entries.contains(where: { $0.id == settings.defaultModelID }) {
            selectedModelID = settings.defaultModelID
        } else {
            selectedModelID = modelManager.entries.first?.id ?? settings.defaultModelID
        }
        selectedScale = settings.defaultScale == 2 ? 2 : 4

        // Probe persisted items' dimensions (header-only; vanished files skip).
        for item in queue.items {
            if let size = UpscaleLimits.pixelSize(of: item.inputURL) {
                imageSizes[item.id] = InputImageSize(width: size.width, height: size.height)
            }
        }

        // Forward the queue's change signal to this controller (Task 9 review
        // Important #1): the window reads queue state through
        // `upscaler.queue`, but only this controller is an @EnvironmentObject,
        // so without this forwarding, progress ticks, state transitions
        // (queued→running→completed/failed/cancelled/interrupted), per-row
        // cancel, 全部取消, retry/恢复 (including the cached-engine
        // early-return path, which mutates nothing on the controller itself),
        // and `persistenceError` would never re-render the UI. Registered last
        // so `self` is fully initialized before the closure captures it.
        queue.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Terminal rows leave the queue immediately (owner ruling
        // 2026-12-13); drop their header-probe metadata with them so
        // `imageSizes` can't grow without bound across a long session.
        queue.$items
            .sink { [weak self] items in
                guard let self else { return }
                let live = Set(items.map(\.id))
                let pruned = self.imageSizes.filter { live.contains($0.key) }
                if pruned.count != self.imageSizes.count {
                    self.imageSizes = pruned
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Derived state for the UI

    /// Manifest entries in manifest order — the model picker's options
    /// (Task 9 minor #1: manifest-driven, never hardcoded).
    var modelEntries: [ModelManifestEntry] { modelManager.entries }

    var hasQueuedItems: Bool { queue.items.contains { $0.state == .queued } }
    var isRunning: Bool { queue.items.contains { $0.state == .running } }
    var queuedCount: Int { queue.items.filter { $0.state == .queued }.count }

    /// Inline soft-warning visibility: any queued/running item over 50 MP
    /// (approved mockup frame 5 — non-blocking, Start stays enabled).
    var softWarningActive: Bool {
        queue.items.contains { ($0.state == .queued || $0.state == .running) && $0.softWarning }
    }

    /// Largest pixel count among soft-warned items (warning copy); nil when
    /// no size is known.
    var softWarningPixelCount: Int? {
        queue.items
            .filter { $0.softWarning && ($0.state == .queued || $0.state == .running) }
            .compactMap { imageSizes[$0.id]?.pixelCount }
            .max()
    }

    // MARK: - Actions

    /// Adds dropped/picked files: extension filter → readability pre-check →
    /// enqueue with the window's current model/scale plus the settings' output
    /// format/directory. Unsupported extensions are skipped silently (the
    /// drop-zone hint lists the supported set); missing/unreadable files
    /// become rejected rows instead of enqueuing a misleading decode error.
    func addFiles(_ urls: [URL]) {
        for url in UpscaleInputFilter.supportedURLs(from: urls) {
            guard fileManager.isReadableFile(atPath: url.path) else {
                rejectedInputs.append(RejectedInput(id: UUID(), url: url))
                continue
            }
            do {
                let item = try queue.enqueue(
                    input: url,
                    scale: selectedScale,
                    modelID: selectedModelID,
                    outputFormat: settings.defaultOutputFormat,
                    outputDirectory: settings.outputDirectoryPath.map {
                        URL(fileURLWithPath: $0, isDirectory: true)
                    })
                if let size = UpscaleLimits.pixelSize(of: url) {
                    imageSizes[item.id] = InputImageSize(width: size.width, height: size.height)
                }
            } catch {
                // Vanished between pre-check and enqueue (or another enqueue
                // failure) — same rejected-row treatment.
                rejectedInputs.append(RejectedInput(id: UUID(), url: url))
            }
        }
    }

    /// Re-attempts a rejected file (the pre-check may pass now).
    func retryRejected(_ rejected: RejectedInput) {
        rejectedInputs.removeAll { $0.id == rejected.id }
        addFiles([rejected.url])
    }

    /// Dismisses a rejected row.
    func dismissRejected(_ rejected: RejectedInput) {
        rejectedInputs.removeAll { $0.id == rejected.id }
    }

    /// Resolves engines for every queued model (downloading when needed),
    /// then promotes the queue. Backs the Start button.
    func start() async {
        await ensureEngines(for: queue.items.filter { $0.state == .queued }.map(\.modelID))
        queue.start()
    }

    func cancel(id: UUID) {
        queue.cancel(id: id)
    }

    /// Cancels every queued/running item: queued ones cancel outright, the
    /// running one cancels cooperatively and leaves no partial output.
    func cancelAll() {
        for item in queue.items where item.state == .queued || item.state == .running {
            queue.cancel(id: item.id)
        }
    }

    /// Retry (cancelled) or resume (interrupted): makes sure the item's
    /// engine is available first, then requeues. Interrupted items never
    /// auto-run — only this path (or a fresh Start of a requeued item) moves
    /// them forward (owner ruling, mockup frame 4 annotation ①). Failed items
    /// no longer sit in the queue (they leave it on failure, owner ruling
    /// 2026-12-13) — redoing failed work means dropping the file again.
    func retry(id: UUID) async {
        guard let item = queue.items.first(where: { $0.id == id }) else { return }
        await ensureEngines(for: [item.modelID])
        queue.retry(id: id)
    }

    /// Reveals a completed item's output in Finder (no-op when the file is
    /// gone; the row disables the button in that case).
    func revealOutput(of item: QueueItem) {
        guard fileManager.fileExists(atPath: item.outputURL.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.outputURL])
    }

    // MARK: - Engine resolution

    /// Resolves + loads an engine per model ID that isn't cached yet. Model
    /// loading runs off-main (a 67 MB `.mlmodelc` load would otherwise hitch
    /// the UI). Failures are remembered per model and surface on the affected
    /// queue items when the queue tries to use them.
    private func ensureEngines(for modelIDs: [String]) async {
        let missing = Set(modelIDs).filter { !engineCache.resolvedModelIDs.contains($0) }
        guard !missing.isEmpty else { return }
        isResolvingEngines = true
        defer { isResolvingEngines = false }
        for modelID in missing.sorted() {
            do {
                let url = try await modelManager.modelURL(for: modelID)
                let engine = try await Task.detached(priority: .userInitiated) {
                    try CoreMLEngine(modelURL: url, compute: .cpuAndGPU)
                }.value
                engineCache.store(engine, for: modelID)
            } catch {
                engineCache.recordFailure(error, for: modelID)
                Self.logger.error("Engine resolution failed for \(modelID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Composition root

    /// Wires the live app graph (Task 9 Step 1): manifest decoded from the
    /// app bundle, bundled models located via `Bundle.main.url(forResource:
    /// withExtension: "mlmodelc")`, download cache + queue store under
    /// Application Support, and `CoreMLEngine` at `.cpuAndGPU`
    /// cached per model ID.
    static func live(settings: SettingsStore) -> UpscalerController {
        let modelManager = ModelManager(
            manifest: loadManifest(),
            bundledLocator: { fileName in bundledModelURL(fileName: fileName) },
            cacheDirectory: appSupportDirectory.appendingPathComponent("Models", isDirectory: true))
        let engineCache = UpscaleEngineCache()
        let queue = BatchQueue(
            engineFactory: { modelID in try engineCache.engine(for: modelID) },
            storeURL: appSupportDirectory.appendingPathComponent("upscale-queue.json"))
        return UpscalerController(queue: queue, modelManager: modelManager,
                                  settings: settings, engineCache: engineCache)
    }

    /// `ModelManifest.json` from the app bundle. A missing/corrupt manifest
    /// degrades to an empty one: every model then fails with `.modelNotFound`
    /// and the window shows that per item (Step 1's requirement), instead of
    /// crashing at launch.
    private static func loadManifest() -> ModelManifest {
        guard let url = Bundle.main.url(forResource: "ModelManifest", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(ModelManifest.self, from: data) else {
            logger.error("ModelManifest.json missing or corrupt — all models will report as unavailable")
            return ModelManifest(version: 0, models: [])
        }
        return manifest
    }

    /// Resolves a bundled model's manifest `fileName` (which already carries
    /// the `.mlmodelc` extension, e.g. `"RealESRGAN_x4plus.mlmodelc"`) to its
    /// in-bundle URL. Splitting resource/extension here avoids the
    /// `.mlmodelc.mlmodelc` double-extension trap.
    private static func bundledModelURL(fileName: String) -> URL? {
        let url = URL(fileURLWithPath: fileName)
        return Bundle.main.url(forResource: url.deletingPathExtension().lastPathComponent,
                               withExtension: url.pathExtension)
    }

    private static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("HandyBar", isDirectory: true)
    }

    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "Upscaler")
}