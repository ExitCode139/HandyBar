import CoreGraphics
import Foundation
import HandyBarKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// End-to-end pipeline tests: `BatchQueue` + the real `CoreMLEngine` over the
/// committed fixture — single image vs golden, a two-image batch, mid-run
/// cancellation leaving no partial output and dropping the row, and reload
/// dropping non-queued rows.
/// Skipped when the x4plus model is absent from disk (CI wiring: Task 10).
@MainActor
final class GoldenE2ETests: XCTestCase {
    private static let modelFileName = "RealESRGAN_x4plus.mlmodelc"
    /// fp32 golden gate (manifest precision verified in CoreMLEngineParityTests).
    private static let fp32MinPSNR = 45.0

    // MARK: - Helpers

    private func requireModel() throws -> URL {
        guard let url = EngineTestSupport.modelURL(named: Self.modelFileName) else {
            throw XCTSkip("\(Self.modelFileName) not present on disk — E2E test skips")
        }
        return url
    }

    private func makeQueue(storeURL: URL, modelURL: URL) -> BatchQueue {
        BatchQueue(engineFactory: { _ in try CoreMLEngine(modelURL: modelURL) },
                   storeURL: storeURL)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("handybar-e2e-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Copies a committed fixture into `dir` (outputs are written next to the
    /// input by `OutputNaming`).
    private func copyFixture(_ name: String, into dir: URL, as newName: String? = nil) throws -> URL {
        let source = EngineTestSupport.fixturesDirectory.appendingPathComponent(name)
        let target = dir.appendingPathComponent(newName ?? name)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    /// Deterministic 1000×1000 RGBA PNG → 3×3 = 9 tiles under TileProcessor's
    /// default plan at scale 4 (stride 488; per-axis origins 0/488/976), so a
    /// cancellation mid-run always has tile boundaries left to observe.
    private func makeMultiTileInput(in dir: URL) throws -> URL {
        let side = 1000
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4
                bytes[i] = UInt8((x * 3 + y * 5) & 0xFF)
                bytes[i + 1] = UInt8((x * 7 + y) & 0xFF)
                bytes[i + 2] = UInt8(((x * x + y * y) >> 4) & 0xFF)
                bytes[i + 3] = 255
            }
        }
        let url = dir.appendingPathComponent("multitile.png")
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                                UTType.png.identifier as CFString,
                                                                1, nil)
        else {
            XCTFail("cannot build synthetic multi-tile input")
            return url
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            XCTFail("cannot write synthetic multi-tile input")
            return url
        }
        return url
    }

    private func item(of id: UUID, in queue: BatchQueue) -> QueueItem? {
        queue.items.first(where: { $0.id == id })
    }

    /// Generous hang-detection budget for `pollUntil`. GitHub's macOS runners are
    /// ~5× slower than the owner's M2 Max on fp32 Core ML (observed on the same
    /// 512-tile parity test: 34.5s local → 168s runner), and the worst case here
    /// (the batch test) runs two full pipelines. The loop exits the instant the
    /// condition holds — this timeout only bounds genuine hangs. Performance gating
    /// lives in CoreMLPerfTests (owner-machine gate), not here.
    private static let pollTimeout: TimeInterval = 600

    /// Polls `condition` on the main actor until true; fails the test on timeout.
    private func pollUntil(timeout: TimeInterval = GoldenE2ETests.pollTimeout,
                           _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("pollUntil timed out waiting for condition")
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - Tests

    func test_single_image_pipeline_matches_golden() async throws {
        let modelURL = try requireModel()
        let dir = try makeTempDir()
        let input = try copyFixture("gradient_64.png", into: dir)
        let queue = makeQueue(storeURL: dir.appendingPathComponent("queue.json"), modelURL: modelURL)
        let item = try queue.enqueue(input: input, scale: 4, modelID: "x4plus")

        queue.start()
        // Completed rows leave the queue immediately (owner ruling
        // 2026-12-13) — the row's disappearance plus its output file on disk
        // are the completion signal.
        try await pollUntil {
            self.item(of: item.id, in: queue) == nil
                && FileManager.default.fileExists(atPath: item.outputURL.path)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: item.outputURL.path),
                      "completed item must have written its output")
        let actual = try XCTUnwrap(ImageMetrics.loadRGB(item.outputURL))
        let golden = try XCTUnwrap(
            ImageMetrics.loadRGB(EngineTestSupport.fixturesDirectory
                .appendingPathComponent("golden_x4plus_256.png")))
        let psnr = ImageMetrics.psnr(actual, golden)
        let byteIdentical = actual.pixels == golden.pixels
        print("[e2e:single] PSNR=\(psnr) dB  byteIdentical=\(byteIdentical)")
        XCTAssertGreaterThanOrEqual(psnr, Self.fp32MinPSNR,
                                    "full-pipeline output below the 45 dB golden gate")
    }

    func test_batch_of_two_images_all_complete() async throws {
        let modelURL = try requireModel()
        let dir = try makeTempDir()
        let first = try copyFixture("gradient_64.png", into: dir, as: "first.png")
        let second = try copyFixture("gradient_64.png", into: dir, as: "second.png")
        let queue = makeQueue(storeURL: dir.appendingPathComponent("queue.json"), modelURL: modelURL)
        let item1 = try queue.enqueue(input: first, scale: 4, modelID: "x4plus")
        let item2 = try queue.enqueue(input: second, scale: 4, modelID: "x4plus")

        queue.start()
        // Both rows complete and leave the queue (terminal rows are removed
        // immediately, owner ruling 2026-12-13).
        try await pollUntil { queue.items.isEmpty }

        for item in [item1, item2] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: item.outputURL.path))
            let size = UpscaleLimits.pixelSize(of: item.outputURL)
            XCTAssertEqual(size?.width, 256)
            XCTAssertEqual(size?.height, 256)
        }
    }

    func test_cancel_mid_run_leaves_no_partial_output() async throws {
        let modelURL = try requireModel()
        let dir = try makeTempDir()
        let input = try makeMultiTileInput(in: dir) // 9 tiles → boundaries to observe
        let queue = makeQueue(storeURL: dir.appendingPathComponent("queue.json"), modelURL: modelURL)
        let item = try queue.enqueue(input: input, scale: 4, modelID: "x4plus")

        queue.start()
        // Cancel as soon as the first tile reports progress: the engine checks
        // cancellation at the next tile boundary (or the queue catches it even
        // if the engine finished first — either path must leave no output).
        try await pollUntil { (self.item(of: item.id, in: queue)?.progress ?? 0) > 0 }
        queue.cancel(id: item.id)
        // Cancelled rows leave the queue immediately (owner ruling
        // 2026-12-14) — the row's disappearance is the cancellation signal.
        try await pollUntil { self.item(of: item.id, in: queue) == nil }

        XCTAssertFalse(FileManager.default.fileExists(atPath: item.outputURL.path),
                       "cancelled run must leave no partial output behind")
    }

    /// Owner ruling 2026-12-14: a reload drops every non-queued row — a
    /// `running` row from a "quit" app never resurrects, and redoing it means
    /// dropping the file again.
    func test_reload_drops_running_row() async throws {
        let modelURL = try requireModel()
        let dir = try makeTempDir()
        let store = dir.appendingPathComponent("queue.json")
        let input = try copyFixture("gradient_64.png", into: dir)

        let first = makeQueue(storeURL: store, modelURL: modelURL)
        let item = try first.enqueue(input: input, scale: 4, modelID: "x4plus")
        first.start()
        try await pollUntil { self.item(of: item.id, in: first)?.state == .running }

        // Simulate an app quit mid-run: a fresh queue loads the persisted
        // store — the running row is dropped, the queue comes back empty.
        let reloaded = makeQueue(storeURL: store, modelURL: modelURL)
        XCTAssertTrue(reloaded.items.isEmpty, "running rows never survive a reload")

        // The original run still finishes naturally: its row completes and
        // leaves, output on disk.
        try await pollUntil { self.item(of: item.id, in: first) == nil }
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.outputURL.path))
    }
}