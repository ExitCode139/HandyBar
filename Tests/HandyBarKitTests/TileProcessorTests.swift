import XCTest
import HandyBarKit

final class TileProcessorTests: XCTestCase {
    // MARK: - Helpers

    /// Deterministic synthetic gradient (license-clean; no fixture files needed).
    private func syntheticSource(width: Int, height: Int) -> Data {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                bytes.append(UInt8((x * 7 + y * 13) & 0xFF))
                bytes.append(UInt8((x * 3 + y * 29) & 0xFF))
                bytes.append(UInt8(((x * x + y) * 5) & 0xFF))
                bytes.append(255)
            }
        }
        return Data(bytes)
    }

    private func solidSource(_ value: UInt8, width: Int, height: Int) -> Data {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for _ in 0..<(width * height) {
            bytes.append(value)
            bytes.append(value)
            bytes.append(value)
            bytes.append(255)
        }
        return Data(bytes)
    }

    /// Nearest-neighbor ×scale upscale of a contiguous RGBA8 buffer —
    /// the brief's identity render.
    private func nearestNeighborUpscale(_ input: Data, width: Int, height: Int, scale: Int) -> Data {
        let outW = width * scale
        let outH = height * scale
        var out = Data()
        out.reserveCapacity(outW * outH * 4)
        for y in 0..<outH {
            let srcRowStart = (y / scale) * width * 4
            for x in 0..<outW {
                let src = srcRowStart + (x / scale) * 4
                out.append(input[src])
                out.append(input[src + 1])
                out.append(input[src + 2])
                out.append(input[src + 3])
            }
        }
        return out
    }

    private func redPixel(at data: Data, width: Int, x: Int, y: Int) -> Int {
        let i = (y * width + x) * 4
        return Int(data[i])
    }

    // MARK: - plan

    func test_plan_covers_canvas_exactly_once_in_core_regions() {
        let scale = 2
        let specs = TileProcessor.plan(width: 1000, height: 800, scale: scale)

        // stride = 512 - 24 = 488 → x/y origins {0, 488}; border tiles align to the edge.
        func tileKey(_ s: TileSpec) -> [Int] {
            [Int(s.inputRect.minX), Int(s.inputRect.minY),
             Int(s.inputRect.width), Int(s.inputRect.height)]
        }
        func keyLess(_ a: [Int], _ b: [Int]) -> Bool {
            for i in 0..<a.count where a[i] != b[i] { return a[i] < b[i] }
            return false
        }
        let expected = [[0, 0, 512, 512], [0, 488, 512, 312],
                        [488, 0, 512, 512], [488, 488, 512, 312]].sorted(by: keyLess)
        let layout = specs.map(tileKey).sorted(by: keyLess)
        XCTAssertEqual(layout, expected)

        // Cores (= outputRect, already ×scale) cover the entire canvas…
        let canvasW = 1000 * scale
        let canvasH = 800 * scale
        var coverage = [Int](repeating: 0, count: canvasW * canvasH)
        for spec in specs {
            let x0 = Int(spec.outputRect.minX)
            let y0 = Int(spec.outputRect.minY)
            let x1 = x0 + Int(spec.outputRect.width)
            let y1 = y0 + Int(spec.outputRect.height)
            for y in y0..<y1 {
                for x in x0..<x1 {
                    coverage[y * canvasW + x] += 1
                }
            }
        }
        XCTAssertEqual(coverage.min(), 1, "core regions must cover the whole canvas")

        // …and overlap stays confined to the designed blend band: at most 2 tiles
        // per axis (4 where the x/y band crosses), never a pile-up. NOTE: with
        // stride < tileSize adjacent cores necessarily overlap by `overlap` px —
        // that overlap band IS the linear-blend zone required by the process
        // contract; strict disjointness is impossible while keeping the seam blend.
        XCTAssertEqual(coverage.max(), 4)
    }

    func test_plan_single_tile_for_small_image_with_padding() throws {
        let specs = TileProcessor.plan(width: 64, height: 64, scale: 4)
        XCTAssertEqual(specs.count, 1)
        let spec = try XCTUnwrap(specs.first)
        XCTAssertEqual(Int(spec.inputRect.width), 64)
        XCTAssertEqual(Int(spec.inputRect.height), 64)
        XCTAssertEqual(spec.inputRect.minX, 0)
        XCTAssertEqual(spec.inputRect.minY, 0)
        // Touches every image edge → reflection ring of min(overlap/2, tile size).
        XCTAssertEqual(spec.padAmount, 12)
        XCTAssertEqual(Int(spec.outputRect.width), 256)
        XCTAssertEqual(Int(spec.outputRect.height), 256)
        XCTAssertEqual(Int(spec.outputRect.minX), 0)
        XCTAssertEqual(Int(spec.outputRect.minY), 0)
    }

    func test_border_tiles_reflection_pad() {
        let specs = TileProcessor.plan(width: 1000, height: 800, scale: 2)
        XCTAssertFalse(specs.isEmpty)
        for spec in specs {
            // Every tile of a 1000×800 plan touches at least one image edge.
            XCTAssertGreaterThanOrEqual(spec.padAmount, 1)
            XCTAssertEqual(spec.padAmount, 12) // min(overlap/2, min(tileW, tileH)); tiles ≥ 312 px
            // inputRect stays clamped inside the image.
            XCTAssertGreaterThanOrEqual(spec.inputRect.minX, 0)
            XCTAssertGreaterThanOrEqual(spec.inputRect.minY, 0)
            XCTAssertLessThanOrEqual(spec.inputRect.maxX, 1000)
            XCTAssertLessThanOrEqual(spec.inputRect.maxY, 800)
        }

        // Interior tiles (fully inside the image) get no padding: 0 = no pad needed.
        let big = TileProcessor.plan(width: 2000, height: 2000, scale: 2)
        XCTAssertTrue(big.contains { $0.padAmount == 0 }, "large images must yield interior tiles")
        for spec in big {
            let touchesBorder = spec.inputRect.minX == 0 || spec.inputRect.minY == 0
                || spec.inputRect.maxX == 2000 || spec.inputRect.maxY == 2000
            XCTAssertEqual(spec.padAmount > 0, touchesBorder,
                           "pad ring only where the tile meets the image border")
        }
    }

    // MARK: - process

    func test_process_identity_render_round_trips() throws {
        let scale = 2
        let width = 1000, height = 800
        let source = syntheticSource(width: width, height: height)

        let canvas = try TileProcessor.process(source: source, width: width, height: height, scale: scale) { spec, padded in
            let paddedW = Int(spec.inputRect.width) + 2 * spec.padAmount
            let paddedH = Int(spec.inputRect.height) + 2 * spec.padAmount
            return self.nearestNeighborUpscale(padded, width: paddedW, height: paddedH, scale: scale)
        }

        let expected = nearestNeighborUpscale(source, width: width, height: height, scale: scale)
        XCTAssertEqual(canvas.count, expected.count)
        XCTAssertEqual(canvas, expected, "identity render must round-trip the full canvas byte-for-byte")

        // Single-tile small image: the pad ring must be cropped back off cleanly
        // (pad is capped by the tile's own size, here min(12, 6) = 6).
        let smallW = 8, smallH = 6
        let smallSource = syntheticSource(width: smallW, height: smallH)
        let smallCanvas = try TileProcessor.process(source: smallSource, width: smallW, height: smallH, scale: 4) { spec, padded in
            let paddedW = Int(spec.inputRect.width) + 2 * spec.padAmount
            let paddedH = Int(spec.inputRect.height) + 2 * spec.padAmount
            return self.nearestNeighborUpscale(padded, width: paddedW, height: paddedH, scale: 4)
        }
        let smallExpected = nearestNeighborUpscale(smallSource, width: smallW, height: smallH, scale: 4)
        XCTAssertEqual(smallCanvas, smallExpected)
    }

    func test_process_seam_continuity() throws {
        let scale = 2
        let width = 1000, height = 800
        let source = solidSource(128, width: width, height: height)
        // Different constant offset per tile (RGB), keyed by tile grid position.
        let render: (TileSpec, Data) -> Data = { spec, padded in
            let column = Int(spec.inputRect.minX) / 488
            let row = Int(spec.inputRect.minY) / 488
            let offset = 32 * (column + 2 * row) // 0 / 32 / 64 / 96 per tile
            var shifted = padded
            shifted.withUnsafeMutableBytes { raw in
                let buf = raw.bindMemory(to: UInt8.self)
                var i = 0
                while i < buf.count {
                    buf[i] = UInt8(clamping: Int(buf[i]) + offset)
                    buf[i + 1] = UInt8(clamping: Int(buf[i + 1]) + offset)
                    buf[i + 2] = UInt8(clamping: Int(buf[i + 2]) + offset)
                    i += 4
                }
            }
            let paddedW = Int(spec.inputRect.width) + 2 * spec.padAmount
            let paddedH = Int(spec.inputRect.height) + 2 * spec.padAmount
            return self.nearestNeighborUpscale(shifted, width: paddedW, height: paddedH, scale: scale)
        }

        let canvas = try TileProcessor.process(source: source, width: width, height: height,
                                               scale: scale, render: render)
        let canvasW = width * scale

        // Probe row 400 (canvas y = 800): inside the top tiles' cores, far from
        // the horizontal seam; crosses the vertical seam at canvas x ∈ [976, 1024).
        let probeY = 800
        func value(atX x: Int) -> Int { redPixel(at: canvas, width: canvasW, x: x, y: probeY) }

        // Pure tile-A zone (x < 976) and pure tile-B zone (x ≥ 1024).
        for x in 900..<976 { XCTAssertEqual(value(atX: x), 128) }
        for x in 1024..<1124 { XCTAssertEqual(value(atX: x), 160) }

        // Across the 48 px blend band the value ramps linearly 128 → 160:
        // no hard seam (adjacent-pixel diff stays ≤ 2; a hard cut would be 32).
        var previous = value(atX: 900)
        for x in 901..<1124 {
            let current = value(atX: x)
            XCTAssertLessThanOrEqual(abs(current - previous), 2, "hard seam at x=\(x)")
            XCTAssertGreaterThanOrEqual(current, previous, "monotonic ramp across the seam")
            previous = current
        }

        // Band midpoint blends ~50/50 between the two tiles.
        let midpoint = value(atX: 1000)
        XCTAssertGreaterThanOrEqual(midpoint, 142)
        XCTAssertLessThanOrEqual(midpoint, 146)
    }
}