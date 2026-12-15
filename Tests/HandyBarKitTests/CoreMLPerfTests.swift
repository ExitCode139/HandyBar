import CoreGraphics
import CoreML
import Foundation
import HandyBarKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Task 10's performance baseline gate for the real `CoreMLEngine` path
/// (plan Task 10 Step 3; design §6「性能基线」).
///
/// Two gated measurements on a ≤512×512 in-code fixture (the plan's CI
/// constraint for non-nightly runs), plus one trend-only full-size run:
///
/// - `test_per_tile_prediction_512` — pure model inference: one
///   `[1,3,512,512]` fp32 prediction through `MLModel` (the dominant per-tile
///   cost; `CoreMLEngine.renderTile` wraps exactly this call).
/// - `test_whole_image_512x4` — the full `CoreMLEngine.upscale` pipeline:
///   decode → single padded tile → predict → merge → PNG encode
///   (512×512 → 2048×2048).
/// - `test_large_image_2048_whole_image_trend` — full-size whole-image timing
///   on an in-code 2048×2048 synthetic image (design §6.2: full-size images
///   belong to the nightly benchmark). Trend data ONLY — no assertion, no
///   threshold. Runs only when `Fixtures/perf-large.flag` exists (nightly-only;
///   minutes long, so ordinary suites skip it).
///
/// Baseline + gate: `Fixtures/perf-baseline.json` records the owner-machine
/// baseline (XCTest `measure` after an unmeasured warmup, averaged over the
/// measured iterations). The gated tests assert `average < baseline × 1.25`
/// — the ruling tolerance (「X 裁决值」, plan Task 10 Step 3). The baseline is
/// bound to the owner's hardware, so these assertions are the owner-machine
/// gate (local runs); CI runs this class ONLY in the warn-only nightly job
/// (runner hardware ≠ owner machine) and skips it in the blocking suites —
/// see `.github/workflows/ci.yml`.
///
/// Run-mode switches are FILE flags, not environment variables: `xcodebuild
/// test` scrubs the shell environment (the test process sees none of it — a
/// `HANDBAR_PERF_RECORD=1 xcodebuild test …` export would be silently
/// dropped). Create `Fixtures/perf-record.flag` to measure without gating
/// (numbers print transcription-ready for the baseline JSON); create
/// `Fixtures/perf-large.flag` to run the minutes-long 2048 trend test. Both
/// are gitignored.
///
/// Tests XCTSkip when the model is absent from disk (same pattern as the
/// parity/E2E tests).
final class CoreMLPerfTests: XCTestCase {
    private static let modelFileName = "RealESRGAN_x4plus.mlmodelc"
    private static let modelID = "x4plus"
    /// Ruling tolerance (「X 裁决值」): a measured average must stay under
    /// baseline × 1.25. Mirrored by `toleranceMultiplier` in the baseline JSON;
    /// a JSON/code drift fails the test (the gate is only loosed in code).
    static let toleranceMultiplier = 1.25
    /// Gated fixture edge length (plan: ≤512×512 outside nightly).
    static let fixtureSide = 512
    /// Nightly trend image edge length (design §6.2: ≥2048).
    static let largeSide = 2048
    /// Timed runs for the trend-only large-image test (warmup excluded). One
    /// steady-state run keeps the nightly job ~10 min; the trend is the
    /// night-over-night series, not a within-run average.
    private static let largeTimedRuns = 1
    /// XCTest `measure` iterations. The block is invoked `iterationCount + 1`
    /// times (the first discarded by XCTest); an explicit warmup already ran,
    /// so every recorded sample is steady-state. 2 → 3 samples per gated test.
    private static let measureIterations = 2

    // MARK: - Gated measurements

    func test_per_tile_prediction_512() throws {
        guard let modelURL = EngineTestSupport.modelURL(named: Self.modelFileName) else {
            throw XCTSkip("\(Self.modelFileName) not present on disk — perf test skips")
        }
        let recordMode = Self.perfFlagExists("perf-record.flag")
        let baseline: PerfBaseline?
        do {
            baseline = try Self.loadValidatedBaseline(recordMode: recordMode)
        } catch {
            // Baseline config error: fail BEFORE `measure` and return, so the
            // measured block is never silently suppressed (an XCTFail raised
            // ahead of `measure` makes XCTest skip it → a confusing second
            // "no samples" failure).
            XCTFail("Fixtures/perf-baseline.json: \(error)")
            return
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndGPU // same units the engine ships with
        let model = try MLModel(contentsOf: modelURL, configuration: configuration)
        let input = try Self.syntheticTileInput()
        let box = TimingBox()
        let machineProbe = MachineProbe() // 地基②：每测试独立的探测状态（struct 值语义）

        // Warmup outside the measured region: the first prediction compiles
        // the model program (GPU kernels under `.cpuAndGPU`); that cost
        // belongs to neither the baseline nor a regression signal.
        do {
            let provider = try MLDictionaryFeatureProvider(dictionary: ["tile": input])
            _ = try autoreleasepool { try model.prediction(from: provider) }
        } catch {
            XCTFail("warmup prediction failed: \(error)")
            return
        }

        let options = XCTMeasureOptions.default
        options.iterationCount = Self.measureIterations
        measure(options: options) {
            var probe = machineProbe // 每迭代局部副本（struct 值语义，地基② §9）
            let pre = probe.snapshot()
            let start = CFAbsoluteTimeGetCurrent()
            do {
                let provider = try MLDictionaryFeatureProvider(dictionary: ["tile": input])
                _ = try autoreleasepool { try model.prediction(from: provider) }
                let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
                let post = probe.snapshot()
                let window = probe.sampleWindow(pre: pre, post: post)
                // dirty = 合成窗口样本不满足净窗口判据（R2），或任一探测失败（A1）。
                box.recordProbed(ProbedSample(ms: ms, probe: window,
                                              dirty: !isCleanWindow(window) || !window.probeOK))
            } catch {
                box.recordError(error)
            }
        }

        Self.report(box, label: "perTilePrediction512", recordMode: recordMode,
                    entry: baseline?.perTilePrediction512)
    }

    func test_whole_image_512x4() throws {
        guard let modelURL = EngineTestSupport.modelURL(named: Self.modelFileName) else {
            throw XCTSkip("\(Self.modelFileName) not present on disk — perf test skips")
        }
        let recordMode = Self.perfFlagExists("perf-record.flag")
        let baseline: PerfBaseline?
        do {
            baseline = try Self.loadValidatedBaseline(recordMode: recordMode)
        } catch {
            XCTFail("Fixtures/perf-baseline.json: \(error)") // fail before `measure` (see sibling test)
            return
        }
        let engine = try CoreMLEngine(modelURL: modelURL) // default .cpuAndGPU
        let dir = try makeTempDir()
        let inputURL = try Self.writeSyntheticPNG(side: Self.fixtureSide,
                                                  into: dir, named: "fixture_512.png")
        let outputURL = dir.appendingPathComponent("whole_512_4x.png")
        let box = TimingBox()
        let machineProbe = MachineProbe() // 地基②：每测试独立的探测状态（struct 值语义）

        // Warmup (unmeasured): program compile + full-pipeline sanity before timing.
        runUpscaleSynchronously(engine: engine, input: inputURL, output: outputURL, errors: box)
        XCTAssertTrue(box.errorList.isEmpty, "warmup upscale failed: \(box.errorList)")

        let options = XCTMeasureOptions.default
        options.iterationCount = Self.measureIterations
        measure(options: options) {
            var probe = machineProbe // 每迭代局部副本（struct 值语义，地基② §9）
            let pre = probe.snapshot()
            let start = CFAbsoluteTimeGetCurrent()
            runUpscaleSynchronously(engine: engine, input: inputURL, output: outputURL, errors: box)
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
            let post = probe.snapshot()
            let window = probe.sampleWindow(pre: pre, post: post)
            // dirty = 合成窗口样本不满足净窗口判据（R2），或任一探测失败（A1）。
            box.recordProbed(ProbedSample(ms: ms, probe: window,
                                          dirty: !isCleanWindow(window) || !window.probeOK))
        }

        Self.report(box, label: "wholeImage512x4", recordMode: recordMode,
                    entry: baseline?.wholeImage512x4)
    }

    // Trend-only nightly measurement (no gate). Skipped unless
    // `Fixtures/perf-large.flag` exists: a full-size run takes minutes (the
    // blocking suites and ordinary local runs must not pay for it), and the
    // design puts full-size timing in the nightly benchmark — the CI nightly
    // job creates the flag.
    func test_large_image_2048_whole_image_trend() throws {
        guard Self.perfFlagExists("perf-large.flag") else {
            throw XCTSkip("Fixtures/perf-large.flag absent — full-size trend benchmark is nightly-only (design §6.2); create the flag to run it")
        }
        guard let modelURL = EngineTestSupport.modelURL(named: Self.modelFileName) else {
            throw XCTSkip("\(Self.modelFileName) not present on disk — perf test skips")
        }
        let engine = try CoreMLEngine(modelURL: modelURL)
        let dir = try makeTempDir()
        let inputURL = try Self.writeSyntheticPNG(side: Self.largeSide,
                                                  into: dir, named: "fixture_2048.png")
        let outputURL = dir.appendingPathComponent("large_2048_4x.png")
        let tiles = TileProcessor.plan(width: Self.largeSide, height: Self.largeSide,
                                       scale: 4).count // engine's native scale
        let box = TimingBox()

        // Warmup (unmeasured): ANE compile + pipeline sanity at full size.
        runUpscaleSynchronously(engine: engine, input: inputURL, output: outputURL, errors: box)
        XCTAssertTrue(box.errorList.isEmpty, "warmup large upscale failed: \(box.errorList)")

        var runTimesMS: [Double] = []
        for _ in 0..<Self.largeTimedRuns {
            let start = CFAbsoluteTimeGetCurrent()
            runUpscaleSynchronously(engine: engine, input: inputURL, output: outputURL, errors: box)
            runTimesMS.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        XCTAssertTrue(box.errorList.isEmpty, "large upscale failed: \(box.errorList)")

        // Trend data only — by design no threshold (CI runner hardware varies;
        // the owner-machine baseline gates regressions on the ≤512 fixture).
        let average = runTimesMS.reduce(0, +) / Double(runTimesMS.count)
        print("[perf-trend:largeImage2048x4] tiles=\(tiles) runsMS=\(runTimesMS.map { String(format: "%.1f", $0) }.joined(separator: ",")) averageMS=\(String(format: "%.1f", average)) (trend only, no gate)")
    }

    // MARK: - Reporting / gate

    /// Prints the `[perf:…]` summary line (CI-log/grep friendly) — prefix and
    /// first three fields byte-stable for CI grep, extended (地基② contract
    /// line 1) with `medianMS`/`spreadRatio`/`dirtyFrac`/`hint` — plus one
    /// `[perf-sample:…]` line per measured sample (contract line 2) and a
    /// `[perf:verdict-hint]` line when the hint is not `none` (contract line
    /// 3). In record mode it also emits a transcription-ready JSON line for
    /// the baseline file (contract line 4 extends it with the robust stats);
    /// in gated mode it asserts `average < entry.averageMS × 1.25` (unchanged).
    private static func report(_ box: TimingBox, label: String, recordMode: Bool, entry: PerfEntry?) {
        XCTAssertTrue(box.errorList.isEmpty, "[\(label)] errors during measured runs: \(box.errorList)")
        let samples = box.samples
        XCTAssertFalse(samples.isEmpty, "[\(label)] measure recorded no samples")
        guard !samples.isEmpty else { return }
        let average = samples.reduce(0, +) / Double(samples.count)
        let best = samples.min() ?? average
        let worst = samples.max() ?? average

        // 地基② robust stats, from the per-iteration probed samples.
        // `recordProbed` appends to both box lists, so `probed` mirrors
        // `samples`; the fallback below only guards an (unreachable-today)
        // divergence between the two.
        let probed = box.probed
        let probedMS = probed.map(\.ms)
        let median: Double
        let spreadRatio: Double
        let dirtyFrac: Double
        if probedMS.isEmpty {
            median = average
            spreadRatio = average > 0 ? (worst - best) / average : 0
            dirtyFrac = 0
        } else {
            let sorted = probedMS.sorted()
            median = sorted.count % 2 == 1
                ? sorted[sorted.count / 2]
                : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
            spreadRatio = median > 0 ? (worst - best) / median : 0 // (worst−best)/median，契约判定表
            dirtyFrac = Double(probed.filter(\.dirty).count) / Double(probed.count)
        }
        // Verdict hint（契约 line 1；判定 precedence 同 harness 判定表 1→2）：
        // dirtyFrac > 1/3 → contaminated；否则 spreadRatio > 0.25 → noisy；
        // 否则 none。严格不等（等于门限不触发，与 XCTest 语义一致）。
        let hint: String
        if dirtyFrac > 1.0 / 3.0 { hint = "contaminated" }
        else if spreadRatio > 0.25 { hint = "noisy" }
        else { hint = "none" }

        // Contract line 1: existing prefix + first three fields unchanged
        // (CI-grep compatible, R3); robust-stat fields appended.
        print("[perf:\(label)] iterations=\(samples.count) averageMS=\(String(format: "%.1f", average)) bestMS=\(String(format: "%.1f", best)) worstMS=\(String(format: "%.1f", worst)) medianMS=\(String(format: "%.1f", median)) spreadRatio=\(String(format: "%.3f", spreadRatio)) dirtyFrac=\(String(format: "%.2f", dirtyFrac)) hint=\(hint)")
        // Contract line 2: one line per measured sample, right after the main
        // line, ascending i. load1/memFree/thermal are the worse-of-pre/post
        // values carried by the synthesized window sample; cpuBusy is the
        // iteration-window tick delta; t = window start (epoch seconds).
        for (i, s) in probed.enumerated() {
            print("[perf-sample:\(label)] i=\(i) t=\(String(format: "%.1f", s.probe.timestamp)) ms=\(String(format: "%.1f", s.ms)) state=\(s.dirty ? "dirty" : "clean") load1=\(String(format: "%.2f", s.probe.load1)) cpuBusy=\(String(format: "%.1f", s.probe.cpuBusyPercent)) thermal=\(s.probe.thermal.rawValue) memFree=\(String(format: "%.1f", s.probe.memFreePercent))")
        }
        // Contract line 3: verdict-hint only when hint ≠ none — purely
        // additive; the XCTest gate verdict below is untouched (R3).
        if hint != "none" {
            print("[perf:verdict-hint] \(label): dirtyFrac=\(String(format: "%.2f", dirtyFrac)) spreadRatio=\(String(format: "%.3f", spreadRatio)) hint=\(hint) — 裸跑判定仅供参考，请运行 scripts/perf_gate.py 归因")
        }
        if recordMode {
            // Record mode: emit transcription-ready JSON for the baseline file
            // (contract line 4: existing fields + medianMS/spreadRatio/
            // dirtyFrac/samples/sampleStates).
            let sampleList = probedMS.map { String(format: "%.2f", $0) }.joined(separator: ", ")
            let stateList = probed.map { "\"\($0.dirty ? "dirty" : "clean")\"" }.joined(separator: ", ")
            print("[perf:record] \"\(label)\": { \"iterations\": \(samples.count), \"averageMS\": \(String(format: "%.2f", average)), \"bestMS\": \(String(format: "%.2f", best)), \"worstMS\": \(String(format: "%.2f", worst)), \"medianMS\": \(String(format: "%.2f", median)), \"spreadRatio\": \(String(format: "%.3f", spreadRatio)), \"dirtyFrac\": \(String(format: "%.2f", dirtyFrac)), \"samples\": [\(sampleList)], \"sampleStates\": [\(stateList)] }")
            return
        }
        guard let entry else { return } // defensive: the gated path always supplies one
        let limit = entry.averageMS * toleranceMultiplier
        XCTAssertLessThan(average, limit,
                          "[\(label)] average \(String(format: "%.1f", average)) ms exceeded the owner-machine baseline (\(String(format: "%.1f", entry.averageMS)) ms × \(toleranceMultiplier) = \(String(format: "%.1f", limit)) ms")
    }

    /// Whether a run-mode flag file exists under `Fixtures/` (gitignored).
    private static func perfFlagExists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: EngineTestSupport.fixturesDirectory.appendingPathComponent(name).path)
    }

    /// Loads + validates the baseline for a gated run. Returns nil in record
    /// mode (no gate). Throws `BaselineConfigError` when the baseline file is
    /// missing, its tolerance drifted, it was recorded for a different
    /// model/compute configuration, or its methodology version is newer than
    /// this code supports (地基② Task 3-Swift), so the caller can XCTFail +
    /// return early (before `measure`). The identity guards keep the gate
    /// honest: a baseline recorded under another configuration must never
    /// silently gate this one (review 2026-12-14, Minor #2).
    private static func loadValidatedBaseline(recordMode: Bool) throws -> PerfBaseline? {
        guard !recordMode else { return nil }
        let loaded = try loadBaseline()
        guard abs(loaded.toleranceMultiplier - toleranceMultiplier) < 0.0001 else {
            throw BaselineConfigError("toleranceMultiplier \(loaded.toleranceMultiplier) drifted from the code constant \(toleranceMultiplier) (the gate may only be changed in code)")
        }
        guard loaded.modelFileName == modelFileName else {
            throw BaselineConfigError("baseline recorded for model \(loaded.modelFileName), but this class gates \(modelFileName) — re-record the baseline (Fixtures/perf-record.flag)")
        }
        guard loaded.computeUnits == "cpuAndGPU" else { // mirrors MLComputeUnits.cpuAndGPU — the configuration the gated tests run with (shipped since 2026-12-14)
            throw BaselineConfigError("baseline recorded with computeUnits \(loaded.computeUnits), but the gated tests run .cpuAndGPU (the shipped configuration) — re-record the baseline")
        }
        // 地基② methodologyVersion guard (R5, dangerous direction only): a
        // v1 file has no field → 1; old versions are NOT drift and must pass
        // (C2: v1 keeps gating until 地基③ records v2). Only a baseline
        // genuinely NEWER than this code (bv > 2) or a v2 baseline missing
        // medianMS is rejected.
        let bv = loaded.methodologyVersion ?? 1   // v1 文件无字段 → 1；C2：旧版本不算漂移
        guard bv <= 2 else {
            throw BaselineConfigError("baseline methodologyVersion \(bv) exceeds the code's supported version 2 — re-record the baseline (Fixtures/perf-record.flag)")
        }
        if loaded.schemaVersion == 2 {
            guard loaded.perTilePrediction512.medianMS != nil, loaded.wholeImage512x4.medianMS != nil else {
                throw BaselineConfigError("schemaVersion 2 baseline missing medianMS in one or more entries — re-record")
            }
        }
        return loaded
    }

    private struct BaselineConfigError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    // MARK: - Baseline model

    private struct PerfEntry: Codable {
        let iterations: Int
        let averageMS: Double // R3: the gated assertion keeps using averageMS for BOTH v1 and v2 entries
        let bestMS: Double
        let worstMS: Double
        // 地基② schema v2 optional fields: a v1 baseline file has no such
        // keys → nil (Codable's synthesized decoder uses decodeIfPresent for
        // optionals, so the v1 file decodes unchanged). v2 entries (recorded
        // in 地基③) carry the robust stats; averageMS is retained there too
        // for trend display and the R3 gate.
        let medianMS: Double?
        let spreadRatio: Double?
        let samples: [Double]?
        let sampleStates: [String]?
    }

    private struct PerfBaseline: Codable {
        let schemaVersion: Int
        let recordedAt: String
        let machine: String
        let macOS: String
        let computeUnits: String
        let modelID: String
        let modelFileName: String
        let fixture: String
        let toleranceMultiplier: Double
        let methodology: String
        // 地基②: absent in v1 files → nil; readers treat it as 1 via
        // `?? 1` (R5/C2 — an old-version baseline is NOT drift).
        let methodologyVersion: Int?
        let perTilePrediction512: PerfEntry
        let wholeImage512x4: PerfEntry
    }

    private static func loadBaseline() throws -> PerfBaseline {
        let url = EngineTestSupport.fixturesDirectory.appendingPathComponent("perf-baseline.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(PerfBaseline.self, from: data)
    }

    // MARK: - Async → sync bridge for XCTest `measure`

    /// Runs one `CoreMLEngine.upscale` and blocks until it finishes (XCTest
    /// `measure` blocks are synchronous). Errors land in `errors` instead of
    /// throwing, so the measure block stays non-throwing.
    private func runUpscaleSynchronously(engine: CoreMLEngine, input: URL, output: URL,
                                         errors: TimingBox) {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            do {
                _ = try await engine.upscale(input: input, scale: 4, modelID: Self.modelID,
                                             output: output)
            } catch {
                errors.recordError(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("handybar-perf-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - Synthetic fixture (in code — deterministic, license-clean)

    /// Deterministic synthetic RGBA8 pattern: smooth gradients plus mid/high
    /// frequency sine detail, so the model sees genuine edge content. No
    /// randomness (reproducible timings); generated in code (license-clean —
    /// no third-party assets anywhere in the perf path).
    private static func syntheticRGBA8(side: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let twoPi = 2.0 * Double.pi
        for y in 0..<side {
            let v = Double(y) / Double(side)
            for x in 0..<side {
                let u = Double(x) / Double(side)
                let i = (y * side + x) * 4
                let detail = 0.5 * sin(twoPi * 96 * u) * sin(twoPi * 96 * v)
                let r = 127.5 * (1 + sin(twoPi * 2 * u) * cos(twoPi * 3 * v)) + 25.0 * detail
                let g = 127.5 * (1 + sin(twoPi * 3 * v)) + 25.0 * detail
                let b = 127.5 * (1 + cos(twoPi * (2 * u + 5 * v))) + 25.0 * detail
                bytes[i] = UInt8(clamping: Int(r.rounded()))
                bytes[i + 1] = UInt8(clamping: Int(g.rounded()))
                bytes[i + 2] = UInt8(clamping: Int(b.rounded()))
                bytes[i + 3] = 255
            }
        }
        return Data(bytes)
    }

    private static func writeSyntheticPNG(side: Int, into dir: URL, named name: String) throws -> URL {
        let bytes = syntheticRGBA8(side: side)
        let url = dir.appendingPathComponent(name)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                                UTType.png.identifier as CFString, 1, nil)
        else {
            throw FixtureError("cannot build/write the synthetic \(side)×\(side) fixture")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw FixtureError("cannot write the synthetic \(side)×\(side) fixture to \(url.path)")
        }
        return url
    }

    /// The per-tile model input: the same synthetic pattern mapped onto the
    /// fp32 `[1,3,512,512]` NCHW contract (`CoreMLEngine.renderTile`'s layout).
    private static func syntheticTileInput() throws -> MLMultiArray {
        let side = fixtureSide
        let bytes = syntheticRGBA8(side: side)
        let array = try MLMultiArray(shape: [1, 3, side, side].map { NSNumber(value: $0) },
                                     dataType: .float32)
        guard array.strides.map({ $0.intValue }) == [3 * side * side, side * side, side, 1] else {
            throw FixtureError("model input array is unexpectedly non-contiguous")
        }
        let planeSize = side * side
        let pixels = array.dataPointer.bindMemory(to: Float.self, capacity: 3 * planeSize)
        bytes.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: UInt8.self)
            for i in 0..<planeSize {
                pixels[i] = Float(src[i * 4]) / 255.0
                pixels[planeSize + i] = Float(src[i * 4 + 1]) / 255.0
                pixels[2 * planeSize + i] = Float(src[i * 4 + 2]) / 255.0
            }
        }
        return array
    }

    private struct FixtureError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    // MARK: - Timing capture

    /// Lock-protected collection of per-iteration timings (and errors) from
    /// inside the `measure` block; the gate asserts on these after measurement.
    /// 地基②: `recordProbed` carries the per-iteration machine-state probe
    /// alongside the timing (contract lines 1-4); it appends to both lists, so
    /// the `samples`/average/assertion path is unchanged.
    private final class TimingBox: @unchecked Sendable {
        private let lock = NSLock()
        private var samplesMS: [Double] = []
        private var probedSamples: [ProbedSample] = []
        private var errors: [String] = []

        /// Kept for trend-path use (brief Step 2); the gated tests record via
        /// `recordProbed` instead.
        func recordMS(_ ms: Double) {
            lock.lock(); samplesMS.append(ms); lock.unlock()
        }

        func recordProbed(_ sample: ProbedSample) {
            lock.lock(); samplesMS.append(sample.ms); probedSamples.append(sample); lock.unlock()
        }

        func recordError(_ error: Error) {
            lock.lock(); errors.append(String(describing: error)); lock.unlock()
        }

        var samples: [Double] {
            lock.lock(); defer { lock.unlock() }
            return samplesMS
        }

        var probed: [ProbedSample] {
            lock.lock(); defer { lock.unlock() }
            return probedSamples
        }

        var errorList: [String] {
            lock.lock(); defer { lock.unlock() }
            return errors
        }
    }
}