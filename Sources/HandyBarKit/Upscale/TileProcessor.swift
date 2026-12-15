import CoreGraphics
import Foundation

/// Per-tile geometry produced by `TileProcessor.plan` and consumed by
/// `TileProcessor.process` (later wired into CoreMLEngine as its tiling driver).
public struct TileSpec: Sendable, Equatable {
    /// Source crop in integer pixels, clamped inside the image.
    public let inputRect: CGRect
    /// Target region in the upscaled canvas: `inputRect.size` × `scale`.
    public let outputRect: CGRect
    /// Width in pixels of the reflection-pad ring added around `inputRect` on
    /// every side (0 = no padding needed).
    public let padAmount: Int
}

/// Tiling geometry + linear blend for image upscaling. Pure Foundation: no ML
/// dependency — the upscale itself is delegated to the caller's `render`
/// closure (CoreMLEngine plugs its model in there).
///
/// Design (Phase 1 spec §6 leaves tiling parameters to builder tuning):
/// - Tiles stride by `tileSize - overlap`; the last tile per axis aligns to the
///   image edge; a tile fully contained in an earlier one is dropped.
/// - Tiles that meet the image border get a `min(overlap/2, min(tileW, tileH))`
///   reflection ring so the model sees mirrored context past the edge; interior
///   tiles get none (their neighbors already supply the surrounding context).
/// - `process` blends tile cores with weights linear in the distance to the core
///   boundary (+1 so single-coverage pixels never divide by zero), normalized by
///   the accumulated weight. That is a partition-of-unity crossfade: an identity
///   `render` round-trips the canvas byte-for-byte, and seams crossfade instead
///   of hard-cutting.
/// - Phase 2 streaming blend: `process` accumulates in horizontal bands
///   (`bandH` input rows at a time) instead of whole-canvas buffers — peak
///   memory ~78–90 B/input pixel @ scale 4 (the old full-canvas profile of
///   384 B/input pixel is retired) and decoupled from canvas height. Tiles
///   whose cores span bands are rendered exactly once; their remaining core
///   rows are carried over to later bands through a bounded cache. Per-pixel
///   Float accumulation order is unchanged (spec row-major), so the output is
///   bitwise identical to the former full-canvas accumulation.
public enum TileProcessor {
    /// Splits `width`×`height` into overlapping tiles.
    ///
    /// - Parameters:
    ///   - scale: Upscale factor; `outputRect` = `inputRect` × scale.
    ///   - tileSize: Preferred tile edge length in source pixels (default 512).
    ///   - overlap: Blend band between adjacent tiles in source pixels
    ///     (default 24; the spec's 16–32 tuning range).
    /// - Precondition: positive dimensions/scale, `0 ≤ overlap < tileSize`.
    public static func plan(width: Int, height: Int, scale: Int,
                            tileSize: Int = 512, overlap: Int = 24) -> [TileSpec] {
        precondition(width > 0 && height > 0 && scale > 0, "TileProcessor.plan: positive dimensions required")
        precondition(tileSize > 0 && overlap >= 0 && overlap < tileSize,
                     "TileProcessor.plan: require 0 <= overlap < tileSize")
        let stride = tileSize - overlap
        let xs = origins(dim: width, tileSize: tileSize, stride: stride)
        let ys = origins(dim: height, tileSize: tileSize, stride: stride)
        var specs: [TileSpec] = []
        specs.reserveCapacity(xs.count * ys.count)
        for y in ys {
            for x in xs {
                let w = min(tileSize, width - x)
                let h = min(tileSize, height - y)
                let touchesBorder = x == 0 || y == 0 || x + w == width || y + h == height
                let pad = touchesBorder ? min(overlap / 2, min(w, h)) : 0
                specs.append(TileSpec(
                    inputRect: CGRect(x: x, y: y, width: w, height: h),
                    outputRect: CGRect(x: x * scale, y: y * scale, width: w * scale, height: h * scale),
                    padAmount: pad))
            }
        }
        return specs
    }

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
    /// Blending runs in horizontal bands (Phase 2 streaming blend): each band
    /// accumulates into band-local Float buffers, normalizes them, and writes
    /// the band's canvas rows before the buffers are reused for the next band.
    /// A tile whose core spans bands is rendered exactly once (at the first
    /// band its core touches); its not-yet-consumed core rows are carried over
    /// to the following bands through a bounded cache — model calls stay at one
    /// per tile. Per-pixel Float accumulation order is unchanged (spec
    /// row-major), so the output is bitwise identical to the former
    /// full-canvas implementation.
    ///
    /// - Precondition: positive dimensions/scale; `source.count == width*height*4`;
    ///   `render` returns exactly the pad-extended region upscaled by `scale`.
    public static func process(source: Data, width: Int, height: Int, scale: Int,
                               tileSize: Int = 512, overlap: Int = 24,
                               render: (TileSpec, Data) throws -> Data) throws -> Data {
        precondition(width > 0 && height > 0 && scale > 0, "TileProcessor.process: positive dimensions required")
        precondition(source.count == width * height * 4,
                     "TileProcessor.process: source must be contiguous RGBA8 (width*height*4 bytes)")

        let specs = plan(width: width, height: height, scale: scale, tileSize: tileSize, overlap: overlap)
        let canvasW = width * scale
        let canvasH = height * scale

        // Band-local accumulators: one weight per canvas pixel + one channel
        // sum per canvas pixel, for `bandH` input rows at a time — instead of
        // one pair for the whole canvas. Memory profile @ scale 4: ~78–90
        // B/input pixel (source 4 + output canvas 64 + band buffers
        // 320·bandH/H ≈ 20 @ bandH 256, H 4000; the old full-canvas profile of
        // 384 B/input pixel is retired). The bounded carry-over cache adds a
        // further worst-case ~+5–17 B/input pixel @ 24MP (bandH 256: up to
        // `cacheCapacity` tiles' unconsumed core rows held, ≤ coreW·coreH·4 B
        // each), so the honest upper bound is ~105 B/input pixel — still ≪ 384.
        let bandH = 256 // builder tuning value (spec §7): band buffer ≈ 320·bandH/H B/input pixel
        let bandRows = bandH * scale // canvas rows per full band
        var weightSum = [Float](repeating: 0, count: bandRows * canvasW)
        var channelSum = [Float](repeating: 0, count: bandRows * canvasW * 4)

        // Hard capacity of the render cache, derived from the plan: the largest
        // number of tiles whose cores are simultaneously live (rendered, not
        // yet fully consumed) across the band sequence. Only such tiles are
        // ever inserted and dead entries are dropped at each band start, so
        // the cache never exceeds this bound — no unbounded entry growth on
        // ultra-wide images — while every tile still renders exactly once.
        let cacheCapacity = carryOverCapacity(specs: specs, bandH: bandH)
        // Render cache (bounded, hard-capped above): a tile whose core spans
        // bands is rendered once, at the first band its core touches; its
        // remaining core rows wait here (keyed by spec index) for the bands
        // that follow — spec §5.1's carry-over ("cache the relevant part of
        // the rendered result"), not the full render.
        var renderCache: [Int: CarryOverRows] = [:]

        var canvas = Data(repeating: 0, count: canvasW * canvasH * 4)
        var bandStart = 0
        while bandStart < height {
            let bandEnd = min(bandStart + bandH, height) // [bandStart, bandEnd)
            let bandTop = bandStart * scale   // first canvas row of the band
            let bandBottom = bandEnd * scale  // one past the band's last canvas row
            for i in weightSum.indices { weightSum[i] = 0 }
            for i in channelSum.indices { channelSum[i] = 0 }

            // Drop cache entries whose last contributing band is behind us.
            if bandStart > 0 {
                let currentBand = bandStart / bandH
                renderCache = renderCache.filter { $0.value.lastBand >= currentBand }
            }

            // Spec row-major order — per-pixel Float accumulation order matches
            // the former full-canvas implementation exactly (bitwise
            // equivalence): every tile contributes to each band its core
            // touches, in this same order, so each pixel's contribution
            // sequence is the reference's restricted to that band.
            for (specIndex, spec) in specs.enumerated() {
                let inputY = Int(spec.inputRect.minY)
                let tileH = Int(spec.inputRect.height)
                let pad = spec.padAmount
                // Band membership: the tile's padded region (inputRect extended
                // by padAmount) intersects [bandStart, bandEnd). Only the core
                // rows inside the band contribute (clipped to the core).
                guard inputY - pad < bandEnd && inputY + tileH + pad > bandStart else { continue }

                let tileW = Int(spec.inputRect.width)
                let coreX = Int(spec.outputRect.minX)
                let coreY = Int(spec.outputRect.minY)
                let coreW = tileW * scale
                let coreH = tileH * scale
                // Core rows (core-relative upscaled pixels) inside the band.
                let rowStart = max(0, bandTop - coreY)
                let rowEnd = min(coreH, bandBottom - coreY)
                guard rowStart < rowEnd else { continue } // pad-only overlap: nothing to accumulate

                if let carried = renderCache[specIndex] {
                    // Rendered in an earlier band: accumulate the carried rows
                    // from the cache — no second render.
                    let carryStart = max(rowStart, carried.firstRow)
                    guard carryStart < rowEnd else { continue }
                    carried.pixels.withUnsafeBytes { raw in
                        accumulateCoreRows(
                            pixels: raw.bindMemory(to: UInt8.self),
                            rowStride: coreW * 4, rowBase0: -carried.firstRow * coreW * 4,
                            rowStart: carryStart, rowEnd: rowEnd,
                            coreX: coreX, coreY: coreY, coreW: coreW, coreH: coreH,
                            bandTop: bandTop, canvasW: canvasW,
                            weightSum: &weightSum, channelSum: &channelSum)
                    }
                } else {
                    let padded = paddedTile(source: source, width: width, height: height,
                                            originX: Int(spec.inputRect.minX), originY: inputY,
                                            tileW: tileW, tileH: tileH, pad: pad)
                    let upscaled = try render(spec, padded)

                    let upW = (tileW + 2 * pad) * scale
                    let upH = (tileH + 2 * pad) * scale
                    precondition(upscaled.count == upW * upH * 4,
                                 "TileProcessor.process: render must return the pad-extended tile upscaled by \(scale)x")

                    // Accumulate this band's share of the tile's core rows.
                    let ring = pad * scale // pad ring width in upscaled pixels
                    upscaled.withUnsafeBytes { raw in
                        accumulateCoreRows(
                            pixels: raw.bindMemory(to: UInt8.self),
                            rowStride: upW * 4, rowBase0: (ring * upW + ring) * 4,
                            rowStart: rowStart, rowEnd: rowEnd,
                            coreX: coreX, coreY: coreY, coreW: coreW, coreH: coreH,
                            bandTop: bandTop, canvasW: canvasW,
                            weightSum: &weightSum, channelSum: &channelSum)
                    }

                    // Carry the not-yet-consumed core rows into the following
                    // bands; this tile is never rendered again.
                    if rowEnd < coreH {
                        precondition(renderCache.count < cacheCapacity,
                                     "TileProcessor.process: render cache must stay within its plan-derived hard capacity")
                        var carriedPixels = [UInt8](repeating: 0, count: (coreH - rowEnd) * coreW * 4)
                        upscaled.withUnsafeBytes { raw in
                            let src = raw.bindMemory(to: UInt8.self)
                            for r in 0..<(coreH - rowEnd) {
                                let srcStart = ((rowEnd + r + ring) * upW + ring) * 4
                                let dstStart = r * coreW * 4
                                for i in 0..<(coreW * 4) {
                                    carriedPixels[dstStart + i] = src[srcStart + i]
                                }
                            }
                        }
                        renderCache[specIndex] = CarryOverRows(
                            firstRow: rowEnd,
                            lastBand: (Int(spec.inputRect.maxY) - 1) / bandH,
                            pixels: carriedPixels)
                    }
                }
            }

            // Normalize the band's rows and write them into the canvas: same
            // per-pixel formula as the former full-canvas normalization —
            // round(channelSum/weightSum), clamp 0–255.
            canvas.withUnsafeMutableBytes { raw in
                let dst = raw.bindMemory(to: UInt8.self)
                for bandRow in 0..<(bandBottom - bandTop) {
                    let canvasRow = bandTop + bandRow
                    for col in 0..<canvasW {
                        let i = canvasRow * canvasW + col
                        let bandIdx = bandRow * canvasW + col
                        let total = weightSum[bandIdx]
                        precondition(total > 0, "TileProcessor.process: every canvas pixel must be covered by at least one tile")
                        for c in 0..<4 {
                            let v = (channelSum[bandIdx * 4 + c] / total).rounded()
                            dst[i * 4 + c] = UInt8(clamping: Int(v))
                        }
                    }
                }
            }
            bandStart = bandEnd
        }
        return canvas
    }

    // MARK: - Internals

    /// Not-yet-consumed core rows of a tile rendered in an earlier band:
    /// core-relative upscaled rows `[firstRow, coreH)`, stored as contiguous
    /// RGBA8 (`coreW * 4` bytes per row). The carry-over mechanism of spec
    /// §5.1 ("cache the relevant part of the rendered result"): a tile whose
    /// core spans bands is rendered exactly once, and its remaining rows feed
    /// the following bands from here — no repeated model calls.
    private struct CarryOverRows {
        /// First stored row, as a core-relative upscaled pixel row.
        let firstRow: Int
        /// Last band that consumes this entry; dropped once bands advance past it.
        let lastBand: Int
        /// Contiguous RGBA8 pixels, `coreW * 4` bytes per row.
        let pixels: [UInt8]
    }

    /// Accumulates one tile's core rows `[rowStart, rowEnd)` (core-relative
    /// upscaled rows, clipped to the current band) into the band-local
    /// accumulators. `pixels` views the tile's core pixels — a fresh render
    /// (`rowStride = upW * 4`, `rowBase0 = (ring * upW + ring) * 4`) or the
    /// carry-over cache (`rowStride = coreW * 4`, `rowBase0 = -firstRow * coreW * 4`);
    /// a core-relative upscaled row `row` starts at byte `row * rowStride + rowBase0`.
    ///
    /// The weight formula, the per-pixel arithmetic, and the row-major
    /// accumulation order are identical to the reference full-canvas
    /// implementation — bitwise equivalence depends on it.
    private static func accumulateCoreRows(
        pixels: UnsafeBufferPointer<UInt8>,
        rowStride: Int, rowBase0: Int,
        rowStart: Int, rowEnd: Int,
        coreX: Int, coreY: Int, coreW: Int, coreH: Int,
        bandTop: Int, canvasW: Int,
        weightSum: inout [Float], channelSum: inout [Float]
    ) {
        for row in rowStart..<rowEnd {
            let distY = min(row, coreH - 1 - row)
            let srcRowBase = row * rowStride + rowBase0
            let bandRow = coreY + row - bandTop // band-local canvas row
            for col in 0..<coreW {
                let weight = Float(min(col, coreW - 1 - col, distY) + 1)
                let srcIdx = srcRowBase + col * 4
                let dstIdx = bandRow * canvasW + (coreX + col)
                weightSum[dstIdx] += weight
                let dstChannel = dstIdx * 4
                for c in 0..<4 {
                    channelSum[dstChannel + c] += weight * Float(pixels[srcIdx + c])
                }
            }
        }
    }

    /// Hard capacity for the render cache: the largest number of tiles whose
    /// cores are simultaneously live across the band sequence — a tile is live
    /// from the band its core first touches (`minY / bandH`) through the band
    /// its core last touches (`(maxY - 1) / bandH`). Cache inserts happen only
    /// for live tiles and dead entries are dropped at each band start, so the
    /// cache never exceeds this bound (hard cap — no unbounded entry growth on
    /// ultra-wide images) while every tile still renders exactly once (a fixed
    /// small constant cap would force re-renders once an image is wider than
    /// the cap's tile columns, violating spec §5.1's no-duplicate-render rule).
    private static func carryOverCapacity(specs: [TileSpec], bandH: Int) -> Int {
        var lastBand = 0
        var spans: [(first: Int, last: Int)] = []
        spans.reserveCapacity(specs.count)
        for spec in specs {
            let y0 = Int(spec.inputRect.minY)
            let y1 = y0 + Int(spec.inputRect.height)
            let first = y0 / bandH
            let last = (y1 - 1) / bandH
            spans.append((first, last))
            lastBand = max(lastBand, last)
        }
        var events = [Int](repeating: 0, count: lastBand + 2)
        for span in spans {
            events[span.first] += 1
            events[span.last + 1] -= 1
        }
        var live = 0
        var capacity = 0
        for event in events {
            live += event
            capacity = max(capacity, live)
        }
        return capacity
    }

    /// Non-redundant tile origins along one axis: full-size tiles every `stride`
    /// pixels, the last one shrunk to land on the image edge; a tile fully
    /// contained in an earlier one is dropped (no gaps: stride ≤ tile width).
    private static func origins(dim: Int, tileSize: Int, stride: Int) -> [Int] {
        guard dim > tileSize else { return [0] }
        var result: [Int] = []
        var origin = 0
        var coveredUpTo = 0
        while origin < dim {
            let w = min(tileSize, dim - origin)
            if origin + w > coveredUpTo { // extends coverage to the right
                result.append(origin)
                coveredUpTo = origin + w
            }
            origin += stride
        }
        return result
    }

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