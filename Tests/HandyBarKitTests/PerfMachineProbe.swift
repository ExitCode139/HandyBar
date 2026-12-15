import Darwin
import Foundation

/// Per-iteration machine-state probe for the perf gate (地基② design §6.1/§9).
///
/// Mach-level snapshots (`host_statistics` / `host_statistics64` /
/// `getloadavg`) — ~µs each, no shell-out — so they must not perturb the
/// timing windows they sample (constraint C6).
///
/// Usage in the perf tests (design §9): take a `snapshot()` immediately
/// before and after each measured iteration, then combine the pair with
/// `sampleWindow(pre:post:)` into the sample attributed to that iteration.
/// The iteration is dirty when the combined sample fails `isCleanWindow`
/// (the R2 criteria) or either probe failed (A1: unknown machine state ⇒
/// dirty — never a fabricated "clean" reading).
struct MachineSample {
    let load1: Double            // getloadavg()[0]
    let cpuBusyPercent: Double   // HOST_CPU_LOAD_INFO tick delta over the sample window
    let thermal: ThermalBand
    let memFreePercent: Double   // 100 * (free + inactive) / total pages (HOST_VM_INFO64)
    let timestamp: Double        // epoch seconds (CFAbsoluteTimeGetCurrent 转 epoch)

    // Implementation fields (builder's choice, brief Step 1): the raw
    // cumulative CPU ticks so `MachineProbe.sampleWindow` can compute the
    // iteration-window delta, and `probeOK` — false when any syscall failed,
    // which forces the sample dirty (A1) instead of fabricating a
    // clean-looking reading (the brief explicitly rejects the
    // "return clean values and hope" fallback).
    let cpuTicks: CPUTicks
    let probeOK: Bool
}

/// Cumulative CPU tick counters from `host_cpu_load_info.cpu_ticks`
/// (indices per `mach/machine.h`: CPU_STATE_USER=0, SYSTEM=1, IDLE=2, NICE=3).
struct CPUTicks {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    var busyTicks: UInt64 { UInt64(user) + UInt64(system) + UInt64(nice) }
    var totalTicks: UInt64 { busyTicks + UInt64(idle) }

    /// busy% between two snapshots: `100 * Δ(user+system+nice) /
    /// Δ(user+system+nice+idle)`. Ticks are cumulative since boot, so
    /// `later ≥ earlier` holds for genuine snapshots; if the window advanced
    /// no ticks (or the counters go backwards — a failed probe reports zeros)
    /// busy% is undefined and reported as 0. The `>=` guards run BEFORE the
    /// subtractions, so the backwards case returns 0 instead of trapping on
    /// Swift's trapping `-` (the verdict still relies on `probeOK`, A1);
    /// `dTotal > 0` then guards the zero-window divide.
    static func busyPercent(from earlier: CPUTicks, to later: CPUTicks) -> Double {
        guard later.busyTicks >= earlier.busyTicks,
              later.totalTicks >= earlier.totalTicks else { return 0 }
        let dBusy = later.busyTicks - earlier.busyTicks
        let dTotal = later.totalTicks - earlier.totalTicks
        guard dTotal > 0 else { return 0 }
        return 100.0 * Double(dBusy) / Double(dTotal)
    }
}

enum ThermalBand: String { case nominal, fair, serious, critical
    init(_ s: ProcessInfo.ThermalState) {
        switch s { case .nominal: self = .nominal; case .fair: self = .fair
        case .serious: self = .serious; case .critical: self = .critical
        @unknown default: self = .critical }
    }

    /// Severity order for the §9 "take the worse of pre/post" combination
    /// (larger = worse).
    var severity: Int {
        switch self { case .nominal: return 0; case .fair: return 1
        case .serious: return 2; case .critical: return 3 }
    }
}

/// 样本级净窗口判据（③ 2026-12-15 校准，owner 批准）：load1 < 2.5 ∧
/// cpuBusy < 25% ∧ thermal == .nominal ∧ memFree > 15%。
/// 校准依据（R2 初值 load1 < 2.0 的实测误拒）：wholeImage512x4 自身持续
/// 负载（~11.5s × 3 迭代 + warmup，合计 40-70s）把 1 分钟负载均值推至
/// 2.07-2.13，长测试被系统性误判 dirty；同窗对照 strata 争用带样本
/// load1 = 3.19-3.85（2026-12-14/15 事故）——2.5 在净窗（≤2.13）与争用
/// 带（≥3.19）之间分离，两侧余量均有实测证据。其余三项不变。
/// 注意：Python 侧预探测（perf_gate.py `_CLEAN_LOAD1_LIMIT`）保持 2.0——
/// 点式前置门不受测试自身足迹影响，无需跟随校准。
func isCleanWindow(_ s: MachineSample) -> Bool {
    s.load1 < 2.5 && s.cpuBusyPercent < 25.0 && s.thermal == .nominal && s.memFreePercent > 15.0
}

/// One measured iteration plus its machine-state attribution.
struct ProbedSample { let ms: Double; let probe: MachineSample; let dirty: Bool }

/// 每测量迭代前后各采一次（设计 §9）：`snapshot()` 是一次点读数
/// （load1/thermal/memFree + CPU ticks 基线），`sampleWindow(pre:post:)`
/// 把一对 pre/post 快照合成为该迭代归属的样本：
/// - `cpuBusyPercent` = pre→post 的 ticks 差分（即该迭代的测量窗口——唯一
///   无法点读、只能差分得到的量）；
/// - `load1` 取 max、`memFreePercent` 取 min、`thermal` 取 band 序较大者
///   （§9 的保守较差者合成）；
/// - `probeOK` = pre ∧ post（任一探测失败即强制 dirty，A1）。
///
/// 迭代 dirty 判据 = `!isCleanWindow(window) || !window.probeOK`。对
/// load1/memFree/thermal 而言，这与 §9 的「pre 或 post 任一不满足净窗口
/// 判据（保守）」等价——合成字段取两端较差者，较差者超阈 ⟺ 至少一端超阈；
/// cpuBusy 则直接在测量窗口上检查（点快照本身没有窗口，`snapshot()` 对
/// 孤立快照报 0，见下）。
struct MachineProbe {
    /// CPU-ticks 基线，用于点式 `cpuBusyPercent` 差分。在规约用法下
    /// （设计 §9：每迭代一个局部副本，pre/post 同属一个窗口）它始终为
    /// nil——首次快照无需差分前置：pre 快照本身记录 ticks 基线，差分在
    /// 迭代内部由 `sampleWindow` 完成；孤立 `snapshot()` 的 cpuBusyPercent
    /// 因此报 0（点读数没有窗口可差分）。字段保留使更长生命周期的
    /// `MachineProbe`（如探测 warmup 阶段）免费获得点式差分。
    private var previousCPUTicks: CPUTicks?

    mutating func snapshot() -> MachineSample {
        // CFAbsoluteTime 纪元（2001-01-01 00:00:00 UTC）= epoch 978307200s。
        let timestamp = CFAbsoluteTimeGetCurrent() + 978307200.0

        var loads = [Double](repeating: 0, count: 3)
        let loadOK = getloadavg(&loads, 3) > 0
        let load1 = loadOK ? loads[0] : 0.0

        let thermal = ThermalBand(ProcessInfo.processInfo.thermalState)

        var vmStats = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size
                                             / MemoryLayout<integer_t>.size)
        let vmResult = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount)
            }
        }
        var memFreePercent = 100.0 // 探测失败时的「无证据」中性值；verdict 由 probeOK 决定
        if vmResult == KERN_SUCCESS {
            // memFree% = (free + inactive) / total。total 取互斥分解
            // free+active+inactive+wire+compressor（2026-12-15 在 owner 机器
            // 实测：合计 ≈ hw.memsize 的 97.1%，其余为内核/GPU 预留）。
            // 注意不能把 vm_statistics64 的全部页数字段求和——purgeable/
            // speculative/file-backed/anony 与前三者重叠，全量求和 ≈ 物理
            // 内存的 153%，会把 memFree 压低到 15% 门限附近造成假 dirty。
            // R2 初值，③校准时复核。
            let total = UInt64(vmStats.free_count) + UInt64(vmStats.active_count)
                      + UInt64(vmStats.inactive_count) + UInt64(vmStats.wire_count)
                      + UInt64(vmStats.compressor_page_count)
            if total > 0 {
                memFreePercent = 100.0 * (Double(vmStats.free_count) + Double(vmStats.inactive_count))
                                 / Double(total)
            }
        }

        var loadInfo = host_cpu_load_info()
        var cpuCount = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size
                                              / MemoryLayout<integer_t>.size)
        let cpuResult = withUnsafeMutablePointer(to: &loadInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(cpuCount)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &cpuCount)
            }
        }
        var cpuBusyPercent = 0.0 // 点快照无窗口可差分（见类型注释）；有基线时按差分
        var ticks = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        if cpuResult == KERN_SUCCESS {
            ticks = CPUTicks(user: loadInfo.cpu_ticks.0, system: loadInfo.cpu_ticks.1,
                             idle: loadInfo.cpu_ticks.2, nice: loadInfo.cpu_ticks.3)
            if let previous = previousCPUTicks {
                cpuBusyPercent = CPUTicks.busyPercent(from: previous, to: ticks)
            }
            previousCPUTicks = ticks
        }

        // 任一 syscall 失败 → probeOK=false（A1：如实标脏，不伪造清洁读数）。
        return MachineSample(load1: load1, cpuBusyPercent: cpuBusyPercent, thermal: thermal,
                             memFreePercent: memFreePercent, timestamp: timestamp,
                             cpuTicks: ticks, probeOK: loadOK && vmResult == KERN_SUCCESS
                                                     && cpuResult == KERN_SUCCESS)
    }

    /// 合成该迭代的测量窗口样本（签名见类型注释；纯函数，不改探测状态）。
    /// `timestamp` 取窗口起点（pre）。
    func sampleWindow(pre: MachineSample, post: MachineSample) -> MachineSample {
        MachineSample(
            load1: max(pre.load1, post.load1),
            cpuBusyPercent: CPUTicks.busyPercent(from: pre.cpuTicks, to: post.cpuTicks),
            thermal: pre.thermal.severity >= post.thermal.severity ? pre.thermal : post.thermal,
            memFreePercent: min(pre.memFreePercent, post.memFreePercent),
            timestamp: pre.timestamp,
            cpuTicks: post.cpuTicks,
            probeOK: pre.probeOK && post.probeOK)
    }
}