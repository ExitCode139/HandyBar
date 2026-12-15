import XCTest
import HandyBarKit

/// Bitwise-equivalence suite: the Phase 2 band-blend `TileProcessor.process`
/// against the verbatim pre-refactor full-canvas reference
/// (`ReferenceFullCanvasTileProcessor`). For every shape, both implementations
/// run on the same source with the same deterministic render mock, and the
/// output canvases must match byte-for-byte — the band refactor retired the
/// full-canvas accumulators without changing a single output byte.
///
/// Scope note (reviewer ruling): the reference shares `TileProcessor.plan`,
/// so tiling geometry is NOT covered here — plan regressions are guarded by
/// `TileProcessorTests`. What this suite guards is the band accumulation
/// pipeline: band splitting, core-row clipping per band, the render
/// carry-over cache, and band-local normalization.
///
/// Shapes are chosen relative to the band height: `TileProcessor.process`
/// accumulates in bands of `bandH` = 256 input rows (builder tuning constant
/// inside `process`), so the list covers a single band, an exact multiple of
/// `bandH`, and a non-divisible tail band.
final class TileProcessorBandTests: XCTestCase {
    // MARK: - Helpers

    /// Source textures under test: a deterministic synthetic gradient and a
    /// solid fill. Helper patterns reused from `TileProcessorTests` (copied
    /// here so this suite stays self-contained).
    private enum Texture {
        case solid, gradient
    }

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

    private func source(for texture: Texture, width: Int, height: Int) -> Data {
        switch texture {
        case .solid: return solidSource(128, width: width, height: height)
        case .gradient: return syntheticSource(width: width, height: height)
        }
    }

    /// Nearest-neighbor ×scale upscale of a contiguous RGBA8 buffer — the
    /// deterministic render mock (same pattern as `TileProcessorTests`).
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

    /// Hex dump of ±8 bytes around `index` (clamped to the buffer) —
    /// failure-localization context for the parity assertion, so a divergence
    /// never requires dumping both full canvases.
    private func hexContext(_ data: Data, at index: Int) -> String {
        let lo = max(0, index - 8)
        let hi = min(data.count, index + 9)
        return (lo..<hi).map { String(format: "%02X", data[$0]) }.joined(separator: " ")
    }

    /// Runs the reference and the band implementation on the same source with
    /// the same deterministic render, then asserts their output canvases are
    /// byte-for-byte identical.
    ///
    /// The render mock is a pure function of (`TileSpec`, padded region):
    /// nearest-neighbor ×scale upscale of the pad-extended region. Both
    /// implementations therefore receive identical render results — any output
    /// difference can only come from the accumulation pipeline, not the render.
    private func assertBitwiseParity(width: Int, height: Int, scale: Int,
                                     texture: Texture,
                                     tileSize: Int = 512, overlap: Int = 24,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let source = source(for: texture, width: width, height: height)
        let render: (TileSpec, Data) -> Data = { spec, padded in
            let paddedW = Int(spec.inputRect.width) + 2 * spec.padAmount
            let paddedH = Int(spec.inputRect.height) + 2 * spec.padAmount
            return self.nearestNeighborUpscale(padded, width: paddedW, height: paddedH, scale: scale)
        }

        var referenceRenders = 0
        var bandRenders = 0
        let reference = try ReferenceFullCanvasTileProcessor.process(
            source: source, width: width, height: height, scale: scale,
            tileSize: tileSize, overlap: overlap) { spec, padded in
                referenceRenders += 1
                return render(spec, padded)
            }
        let band = try TileProcessor.process(
            source: source, width: width, height: height, scale: scale,
            tileSize: tileSize, overlap: overlap) { spec, padded in
                bandRenders += 1
                return render(spec, padded)
            }

        let shape = "\(width)×\(height) @ scale \(scale), texture \(texture), overlap \(overlap)"
        // Count guard first, with early return: a mismatch here must not also
        // fire the byte assertion, or a future failure would dump both
        // multi-megabyte canvases twice.
        guard band.count == reference.count else {
            XCTFail("canvas byte count differs (\(shape)): band \(band.count) vs reference \(reference.count)",
                    file: file, line: line)
            return
        }
        // Byte-for-byte comparison with first-differing-byte localization: on
        // divergence, report the exact index + surrounding context bytes instead
        // of letting XCTest dump both full canvases (up to ~12.8 MB each for
        // the widest shape) — the parity guardian must stay triageable.
        // (Zip2Sequence is a Sequence, not a Collection, so firstIndex is
        // unavailable — enumerated().first(where:) short-circuits the same.)
        if let firstDiff = zip(band, reference).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
            let bandByte = String(format: "%02X", band[firstDiff])
            let referenceByte = String(format: "%02X", reference[firstDiff])
            XCTFail("canvas bytes differ (\(shape)): first differing byte at index \(firstDiff): band 0x\(bandByte) vs reference 0x\(referenceByte); context (±8 bytes) band [\(hexContext(band, at: firstDiff))] vs reference [\(hexContext(reference, at: firstDiff))] — band output is not bitwise identical to the full-canvas reference",
                    file: file, line: line)
            return
        }
        // Reached only when band and reference are byte-identical (any
        // difference fails above with a localized message); kept as the
        // literal full-canvas bitwise assertion.
        XCTAssertEqual(band, reference,
                       "canvas bytes differ (\(shape)): band output is not bitwise identical to the full-canvas reference",
                       file: file, line: line)

        // Render contract: every tile renders exactly once in both
        // implementations. For the band implementation this also proves the
        // carry-over cache works — a tile whose core spans bands must not be
        // re-rendered in a later band, and no tile may be skipped.
        let tileCount = TileProcessor.plan(width: width, height: height, scale: scale,
                                           tileSize: tileSize, overlap: overlap).count
        XCTAssertEqual(referenceRenders, tileCount,
                       "reference render count differs from plan tile count (\(shape))",
                       file: file, line: line)
        XCTAssertEqual(bandRenders, tileCount,
                       "band implementation rendered a tile the wrong number of times (\(shape)): \(bandRenders) vs \(tileCount) planned tiles",
                       file: file, line: line)
    }

    // MARK: - Parity shapes

    /// Image smaller than tileSize: one tile touching all four borders,
    /// reflection pad on every side. Height far below bandH (single band).
    func test_bitwise_parity_small_image_single_tile() throws {
        for texture in [Texture.solid, Texture.gradient] {
            try assertBitwiseParity(width: 64, height: 64, scale: 4, texture: texture)
        }
    }

    /// Pad capped by the tile's own size (min(overlap/2, min(w, h)) = 6 here,
    /// smaller than the full overlap/2 ring) — single band, single tile.
    func test_bitwise_parity_tiny_image_capped_pad() throws {
        for texture in [Texture.solid, Texture.gradient] {
            try assertBitwiseParity(width: 8, height: 6, scale: 4, texture: texture)
        }
    }

    /// Height < bandH (200 < 256): the whole image fits in one band, while
    /// the width still spans multiple tile columns.
    func test_bitwise_parity_single_band() throws {
        for texture in [Texture.solid, Texture.gradient] {
            try assertBitwiseParity(width: 1000, height: 200, scale: 2, texture: texture)
        }
    }

    /// Height exactly = tileSize = 2×bandH (512): one tile column whose core
    /// spans exactly two bands, with the band boundary landing mid-core —
    /// exercises carry-over at an exact multiple of bandH.
    func test_bitwise_parity_height_equals_tile_size() throws {
        for texture in [Texture.solid, Texture.gradient] {
            try assertBitwiseParity(width: 1000, height: 512, scale: 2, texture: texture)
        }
    }

    /// Non-divisible tail band: 800 = 3×bandH + 32 input rows, so the last
    /// band is short; tiles span up to three bands and carry over between them.
    func test_bitwise_parity_tail_band_not_multiple_of_band_height() throws {
        for texture in [Texture.solid, Texture.gradient] {
            try assertBitwiseParity(width: 1000, height: 800, scale: 2, texture: texture)
        }
    }

    /// Super-wide short image (4000×200): extreme aspect ratio — band buffers
    /// sized by the wide canvas, many tile columns, single band.
    func test_bitwise_parity_ultra_wide_short_image() throws {
        for texture in [Texture.solid, Texture.gradient] {
            try assertBitwiseParity(width: 4000, height: 200, scale: 2, texture: texture)
        }
    }

    /// Reflection-pad fold boundary: height = 12 makes pad = min(overlap/2, h)
    /// = 12 = the full tile height, so the padded region reflects the tile
    /// across itself (36 rows for a 12-row core) — stresses the pad geometry
    /// feeding the band pipeline. Single band, single tile row.
    func test_bitwise_parity_reflection_fold_boundary() throws {
        for texture in [Texture.solid, Texture.gradient] {
            try assertBitwiseParity(width: 100, height: 12, scale: 2, texture: texture)
        }
    }

    /// Overlap lower bound (0): no tile gets a pad ring anywhere — exercises
    /// the pad == 0 path of both implementations, plus a non-divisible tail
    /// band (600 = 2×bandH + 88).
    func test_bitwise_parity_zero_overlap() throws {
        for texture in [Texture.solid, Texture.gradient] {
            try assertBitwiseParity(width: 1000, height: 600, scale: 2, texture: texture, overlap: 0)
        }
    }
}