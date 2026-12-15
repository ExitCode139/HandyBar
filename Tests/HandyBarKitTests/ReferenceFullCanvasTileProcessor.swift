import Foundation
import HandyBarKit

/// Test-only reference: verbatim snapshot of the pre-band (full-canvas
/// accumulator) `TileProcessor.process` algorithm, captured before the
/// Phase 2 streaming-blend refactor. Used by TileProcessorBandTests for
/// bitwise-equivalence comparison. Do NOT "fix" or optimize this file.
///
/// Snapshot taken 2026-12-14 from `Sources/HandyBarKit/Upscale/TileProcessor.swift`
/// at commit `a4df254` (Task 1's soft-warning threshold change; it does not
/// touch TileProcessor). The live API is the Data-based one below — the plan's
/// CGImage skeleton was stale. The blend weight formula lives inline in the
/// accumulation loop exactly as in the live pre-refactor code (there is no
/// separate `blendWeight` helper to copy); the full private-dependency closure
/// of `process` (`paddedTile`, `reflectIndex`) is included so the reference is
/// standalone. The only adaptation from the source file: `plan(...)` is spelled
/// `TileProcessor.plan(...)` (same public function, which the refactor does
/// not touch); tiling geometry is therefore shared, not duplicated.
enum ReferenceFullCanvasTileProcessor {
    /// Upscales `source` (contiguous RGBA8, `width*height*4` bytes) through
    /// `render` and blends the result into the full canvas
    /// `(width*scale)`×`(height*scale)` RGBA8.
    ///
    /// For each planned tile, `render` receives the pad-extended source tile —
    /// contiguous RGBA8 `Data` of size `(w + 2p)` × `(h + 2p)` where `p =
    /// TileSpec.padAmount` and `(w, h) = inputRect.size` — and returns the
    /// upscaled RGBA8 `Data` of that same region, `((w + 2p)*scale) ×
    /// ((h + 2p)*scale)`. `process` crops each result to its core region (the
    /// central `w*scale × h*scale` area, dropping the pad ring on every side)
    /// and blends cores with weights linear in the distance to the core
    /// boundary, into the full canvas.
    ///
    /// - Precondition: positive dimensions/scale; `source.count == width*height*4`;
    ///   `render` returns exactly the pad-extended region upscaled by `scale`.
    static func process(source: Data, width: Int, height: Int, scale: Int,
                        tileSize: Int = 512, overlap: Int = 24,
                        render: (TileSpec, Data) throws -> Data) throws -> Data {
        precondition(width > 0 && height > 0 && scale > 0, "TileProcessor.process: positive dimensions required")
        precondition(source.count == width * height * 4,
                     "TileProcessor.process: source must be contiguous RGBA8 (width*height*4 bytes)")

        let specs = TileProcessor.plan(width: width, height: height, scale: scale, tileSize: tileSize, overlap: overlap)
        let canvasW = width * scale
        let canvasH = height * scale
        // Float accumulators, one weight per pixel + one channel sum per pixel
        // (clean O(canvas) blend; memory note: ~20 bytes/px of canvas).
        var weightSum = [Float](repeating: 0, count: canvasW * canvasH)
        var channelSum = [Float](repeating: 0, count: canvasW * canvasH * 4)

        for spec in specs {
            let tileW = Int(spec.inputRect.width)
            let tileH = Int(spec.inputRect.height)
            let pad = spec.padAmount
            let padded = paddedTile(source: source, width: width, height: height,
                                    originX: Int(spec.inputRect.minX), originY: Int(spec.inputRect.minY),
                                    tileW: tileW, tileH: tileH, pad: pad)
            let upscaled = try render(spec, padded)

            let upW = (tileW + 2 * pad) * scale
            let upH = (tileH + 2 * pad) * scale
            precondition(upscaled.count == upW * upH * 4,
                         "TileProcessor.process: render must return the pad-extended tile upscaled by \(scale)x")

            let coreX = Int(spec.outputRect.minX)
            let coreY = Int(spec.outputRect.minY)
            let coreW = tileW * scale
            let coreH = tileH * scale
            let ring = pad * scale // pad ring width in upscaled pixels
            for row in 0..<coreH {
                let distY = min(row, coreH - 1 - row)
                let upRowStart = (row + ring) * upW
                for col in 0..<coreW {
                    let weight = Float(min(col, coreW - 1 - col, distY) + 1)
                    let srcIdx = (upRowStart + col + ring) * 4
                    let dstIdx = (coreY + row) * canvasW + (coreX + col)
                    weightSum[dstIdx] += weight
                    let dstChannel = dstIdx * 4
                    for c in 0..<4 {
                        channelSum[dstChannel + c] += weight * Float(upscaled[srcIdx + c])
                    }
                }
            }
        }

        var canvas = Data(repeating: 0, count: canvasW * canvasH * 4)
        canvas.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: UInt8.self)
            for i in 0..<(canvasW * canvasH) {
                let total = weightSum[i]
                precondition(total > 0, "TileProcessor.process: every canvas pixel must be covered by at least one tile")
                for c in 0..<4 {
                    let v = (channelSum[i * 4 + c] / total).rounded()
                    dst[i * 4 + c] = UInt8(clamping: Int(v))
                }
            }
        }
        return canvas
    }

    // MARK: - Internals (verbatim copies of the TileProcessor privates `process` depends on)

    /// Extracts the tile's core pixels and extends them with a `pad`-wide
    /// reflection ring into contiguous RGBA8 `Data` of size
    /// `(tileW + 2*pad)` × `(tileH + 2*pad)`.
    private static func paddedTile(source: Data, width: Int, height: Int,
                                   originX: Int, originY: Int,
                                   tileW: Int, tileH: Int, pad: Int) -> Data {
        let outW = tileW + 2 * pad
        let outH = tileH + 2 * pad
        var out = Data(repeating: 0, count: outW * outH * 4)
        if pad == 0 {
            for row in 0..<tileH {
                let srcStart = ((originY + row) * width + originX) * 4
                let dstStart = row * outW * 4
                for c in 0..<(outW * 4) {
                    out[dstStart + c] = source[srcStart + c]
                }
            }
            return out
        }
        // Reflected source-column indices, shared by every output row.
        var cols = [Int](repeating: 0, count: outW)
        for x in 0..<outW {
            cols[x] = reflectIndex(x - pad, tileW)
        }
        for y in 0..<outH {
            let sy = reflectIndex(y - pad, tileH)
            let srcRowStart = ((originY + sy) * width + originX) * 4
            let dstRowStart = y * outW * 4
            for x in 0..<outW {
                let srcColStart = srcRowStart + cols[x] * 4
                let dstColStart = dstRowStart + x * 4
                out[dstColStart] = source[srcColStart]
                out[dstColStart + 1] = source[srcColStart + 1]
                out[dstColStart + 2] = source[srcColStart + 2]
                out[dstColStart + 3] = source[srcColStart + 3]
            }
        }
        return out
    }

    /// Mirror-reflects an out-of-range index into `0..<n` (numpy `reflect`
    /// semantics: the edge pixel is not repeated).
    private static func reflectIndex(_ i: Int, _ n: Int) -> Int {
        precondition(n > 0)
        if n == 1 { return 0 } // single pixel: every reflection lands on it
        var v = i
        while true {
            if v < 0 {
                v = -v
            } else if v >= n {
                v = 2 * (n - 1) - v // may overshoot below 0; loop re-folds
            } else {
                return v
            }
        }
    }
}
