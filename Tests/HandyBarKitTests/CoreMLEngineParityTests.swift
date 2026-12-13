import Foundation
import HandyBarKit
import XCTest

/// Golden parity for `CoreMLEngine`: engine output vs the committed torch MPS
/// fp32 goldens (`Fixtures/golden_*_256.png`, task-5 report §6), judged with
/// the same gates as `scripts/parity_check.py` — fp32 → PSNR ≥ 45 dB,
/// fp16 → SSIM ≥ 0.98 (kept for future fp16 models; all shipped models are
/// fp32 per the manifest). Gate thresholds come from the conversion ruling
/// and must never be adjusted here.
///
/// Models are discovered at `Sources/HandyBar/Resources/Models/<fileName>`
/// (repo root derived from `#filePath`); tests XCTSkip when a model is absent.
final class CoreMLEngineParityTests: XCTestCase {
    private static let fp32MinPSNR = 45.0
    private static let fp16MinSSIM = 0.98

    // MARK: - Test helpers

    /// Collects progress callbacks from the `@Sendable` progress closure.
    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Double] = []

        func append(_ value: Double) {
            lock.lock()
            storage.append(value)
            lock.unlock()
        }

        var values: [Double] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("handybar-parity-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Runs the full golden-parity gate for one model: gradient_64 → 4x →
    /// compare against the committed golden under the manifest-precision gate.
    private func assertGoldenParity(modelFileName: String, goldenFileName: String,
                                    modelID: String) async throws {
        guard let modelURL = EngineTestSupport.modelURL(named: modelFileName) else {
            throw XCTSkip("\(modelFileName) not present on disk — parity test skips")
        }
        let engine = try CoreMLEngine(modelURL: modelURL)
        let dir = try makeTempDir()
        let input = EngineTestSupport.fixturesDirectory.appendingPathComponent("gradient_64.png")
        let output = dir.appendingPathComponent("parity_output.png")

        let progress = ProgressBox()
        _ = try await engine.upscale(input: input, scale: 4, modelID: modelID, output: output) { value in
            progress.append(value)
        }

        let actual = try XCTUnwrap(ImageMetrics.loadRGB(output), "engine output must be a decodable image")
        let golden = try XCTUnwrap(
            ImageMetrics.loadRGB(EngineTestSupport.fixturesDirectory.appendingPathComponent(goldenFileName)),
            "committed golden must be a decodable image")
        XCTAssertEqual(actual.width, 256, "4x of 64×64 is 256×256")
        XCTAssertEqual(actual.height, 256)
        let psnr = ImageMetrics.psnr(actual, golden)
        let ssim = ImageMetrics.ssim(actual, golden)
        let byteIdentical = actual.pixels == golden.pixels
        print("[parity:\(modelID)] PSNR=\(psnr) dB  SSIM=\(ssim)  byteIdentical=\(byteIdentical)")

        switch try EngineTestSupport.manifestPrecision(of: modelID) {
        case "fp32":
            XCTAssertGreaterThanOrEqual(psnr, Self.fp32MinPSNR,
                                        "[\(modelID)] fp32 output below the 45 dB golden gate")
        case "fp16":
            XCTAssertGreaterThanOrEqual(ssim, Self.fp16MinSSIM,
                                        "[\(modelID)] fp16 output below the 0.98 SSIM golden gate")
        default:
            XCTFail("unknown manifest precision for \(modelID)")
        }

        // gradient_64 is a single tile → exactly one progress tick, at 1.0.
        XCTAssertEqual(progress.values, [1.0])
    }

    // MARK: - Golden parity gates

    func test_x4plus_gradient_matches_golden() async throws {
        try await assertGoldenParity(modelFileName: "RealESRGAN_x4plus.mlmodelc",
                                     goldenFileName: "golden_x4plus_256.png",
                                     modelID: "x4plus")
    }

    func test_anime_6b_gradient_matches_golden() async throws {
        try await assertGoldenParity(modelFileName: "RealESRGAN_x4plus_anime_6B.mlmodelc",
                                     goldenFileName: "golden_anime_6B_256.png",
                                     modelID: "anime-6b")
    }

    // MARK: - Scale handling

    func test_scale_2_produces_half_of_4x_output() async throws {
        guard let modelURL = EngineTestSupport.modelURL(named: "RealESRGAN_x4plus.mlmodelc") else {
            throw XCTSkip("RealESRGAN_x4plus.mlmodelc not present on disk — test skips")
        }
        let engine = try CoreMLEngine(modelURL: modelURL)
        let dir = try makeTempDir()
        let input = EngineTestSupport.fixturesDirectory.appendingPathComponent("gradient_64.png")
        let output = dir.appendingPathComponent("two_x.png")

        _ = try await engine.upscale(input: input, scale: 2, modelID: "x4plus", output: output)

        let size = UpscaleLimits.pixelSize(of: output)
        XCTAssertEqual(size?.width, 128)
        XCTAssertEqual(size?.height, 128)
    }

    func test_unsupported_scale_throws_and_writes_nothing() async throws {
        guard let modelURL = EngineTestSupport.modelURL(named: "RealESRGAN_x4plus.mlmodelc") else {
            throw XCTSkip("RealESRGAN_x4plus.mlmodelc not present on disk — test skips")
        }
        let engine = try CoreMLEngine(modelURL: modelURL)
        let dir = try makeTempDir()
        let input = EngineTestSupport.fixturesDirectory.appendingPathComponent("gradient_64.png")
        let output = dir.appendingPathComponent("three_x.png")

        do {
            _ = try await engine.upscale(input: input, scale: 3, modelID: "x4plus", output: output)
            XCTFail("scale 3 must throw .unsupportedScale")
        } catch let error as UpscaleError {
            guard case .unsupportedScale(3) = error else {
                XCTFail("expected .unsupportedScale(3), got \(error)")
                return
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    // MARK: - Decode failures

    func test_undecodable_input_throws_unsupported_format() async throws {
        guard let modelURL = EngineTestSupport.modelURL(named: "RealESRGAN_x4plus.mlmodelc") else {
            throw XCTSkip("RealESRGAN_x4plus.mlmodelc not present on disk — test skips")
        }
        let engine = try CoreMLEngine(modelURL: modelURL)
        let dir = try makeTempDir()
        let badInput = dir.appendingPathComponent("corrupt.png")
        try "this is not an image".write(to: badInput, atomically: true, encoding: .utf8)
        let output = dir.appendingPathComponent("never.png")

        do {
            _ = try await engine.upscale(input: badInput, scale: 4, modelID: "x4plus", output: output)
            XCTFail("undecodable input must throw .unsupportedFormat")
        } catch let error as UpscaleError {
            guard case .unsupportedFormat(let url) = error else {
                XCTFail("expected .unsupportedFormat, got \(error)")
                return
            }
            XCTAssertEqual(url, badInput)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    // MARK: - Protocol conformance

    func test_engine_id_is_coreml() throws {
        guard let modelURL = EngineTestSupport.modelURL(named: "RealESRGAN_x4plus.mlmodelc") else {
            throw XCTSkip("RealESRGAN_x4plus.mlmodelc not present on disk — test skips")
        }
        let engine = try CoreMLEngine(modelURL: modelURL)
        XCTAssertEqual(engine.id, "coreml")
    }
}