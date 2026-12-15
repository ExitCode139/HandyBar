import XCTest
import HandyBarKit
import Darwin

/// Memory-boundedness guard for the Phase 2 band-blend `TileProcessor.process`.
///
/// The band refactor replaced the old full-canvas accumulators (weightSum +
/// channelSum sized to the whole canvas: 384 B/input pixel @ scale 4, i.e.
/// ~9.2GB on a 24MP image) with band-local accumulators plus the bounded
/// carry-over cache (~88 B/input pixel steady-state, ~2.1–2.5GB @ 24MP worst
/// case with cache populated). This test runs the real `process` on a 24MP
/// synthetic source (6000×4000 — the ticket case) with a deterministic
/// nearest-neighbor mock render (no model cost). The 24MP run fully exercises
/// the band/carry machinery: 4000 rows span 16 bands at bandH = 256, so tile
/// cores straddle bands and the carry-over cache is populated and drained.
///
/// Measurement: `task_vm_info` (`TASK_VM_INFO` flavor) `resident_size`,
/// before/after delta around the `process` call (the synthetic source is
/// constructed inside the measurement window, so its ~96MB is included).
/// Note this is a resident-set delta, not a sampled peak: the old algorithm's
/// accumulators are still live when `process` returns, so a full-canvas
/// regression shows up in this delta (~9.2GB), while the band machinery's
/// footprint is ~1.6–2.5GB. The 4.5GB threshold discriminates the two with a
/// wide margin (old ~9.2GB = 2× over threshold; new expected ~2.5GB = ~1.8×
/// under threshold).
final class TileProcessorMemoryTests: XCTestCase {
    // MARK: - Helpers

    /// Deterministic synthetic gradient (license-clean; no fixture files
    /// needed) — same formula as `TileProcessorTests.syntheticSource` and
    /// `TileProcessorBandTests.syntheticSource`.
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

    /// Nearest-neighbor ×scale upscale of a contiguous RGBA8 buffer — the
    /// deterministic render mock (same pattern as `TileProcessorBandTests`).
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

    /// Process-resident set size in bytes via `task_vm_info`
    /// (`TASK_VM_INFO` flavor, `task_vm_info_data_t.resident_size`).
    private func residentMemoryBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS, "task_info(TASK_VM_INFO) failed: \(result)")
        return UInt64(info.resident_size)
    }

    // MARK: - Test

    /// 6000×4000 = 24MP (the ticket case). Source ~96MB; mock render is
    /// deterministic nearest-neighbor ×4 (no model cost). Old full-canvas
    /// algorithm: ~9.2GB peak @ 24MP (weightSum 4 + channelSum 16 + canvas
    /// 4 B/canvas pixel @ scale 4 = 384 B/input pixel). New band-blend:
    /// ~2.1–2.5GB expected with the carry cache populated. Threshold 4.5GB
    /// sits in between with wide margin on both sides.
    func test_24mp_process_memory_bounded() throws {
        let width = 6000
        let height = 4000
        let scale = 4

        // Measurement window: source construction + process. The synthetic
        // source is built inside the window per the brief's note (its ~96MB
        // counts toward the delta — noise against the 4.5GB threshold).
        let before = residentMemoryBytes()

        let source = syntheticSource(width: width, height: height)
        let render: (TileSpec, Data) throws -> Data = { spec, padded in
            let paddedW = Int(spec.inputRect.width) + 2 * spec.padAmount
            let paddedH = Int(spec.inputRect.height) + 2 * spec.padAmount
            return self.nearestNeighborUpscale(padded, width: paddedW, height: paddedH, scale: scale)
        }
        let out = try TileProcessor.process(source: source, width: width, height: height, scale: scale,
                                            tileSize: 512, overlap: 24, render: render)

        let after = residentMemoryBytes()
        let delta = Int64(after) - Int64(before)
        print("[TileProcessorMemoryTests] 24MP resident-size delta: \(delta) bytes (\(Double(delta) / 1_000_000_000) GB)")

        // Sanity: full canvas produced (24000×16000 RGBA8 = 1.536GB).
        XCTAssertEqual(out.count, width * scale * height * scale * 4)
        XCTAssertGreaterThan(delta, 0, "resident-size delta must be positive (source + canvas retained)")

        // The guard: band-blend footprint stays bounded. Old full-canvas
        // algorithm ~9.2GB @ 24MP fails this; new band machinery passes with
        // ~1.8× margin (expected ~2.1–2.5GB with carry cache populated).
        XCTAssertLessThan(delta, 4_500_000_000,
                          "memory-boundedness violated: 24MP process resident delta \(delta) bytes ≥ 4.5GB "
                          + "(old full-canvas profile was ~9.2GB; band-blend expected ~2.1–2.5GB)")
    }
}