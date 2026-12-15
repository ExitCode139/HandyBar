import XCTest

/// 样本级净窗口判据 `isCleanWindow` 的边界钉死（③ 2026-12-15 校准）。
/// `MachineSample`/`CPUTicks`/`isCleanWindow` 均定义于同测试目标的
/// PerfMachineProbe.swift——无需 import 应用模块。
/// Mach 层本身不可单测（Task 1 设计），但判定逻辑是纯函数——校准值
/// 必须有回归钉，否则下次「调阈值」无从审查。边界证据见
/// PerfMachineProbe.swift 校准注释（净窗 ≤2.13 vs 争用带 ≥3.19）。
final class PerfMachineProbeTests: XCTestCase {

    /// 构造一个除指定字段外全部净的样本（校准边界专用）。
    private func sample(load1: Double, cpuBusy: Double = 10.0,
                        memFree: Double = 60.0) -> MachineSample {
        MachineSample(load1: load1,
                      cpuBusyPercent: cpuBusy,
                      thermal: .nominal,
                      memFreePercent: memFree,
                      timestamp: 0,
                      cpuTicks: CPUTicks(user: 0, system: 0, idle: 0, nice: 0),
                      probeOK: true)
    }

    /// 校准上界之下（2.49 < 2.5）且其余项净 → clean。
    func testCleanWindowJustBelowLoad1Limit() {
        XCTAssertTrue(isCleanWindow(sample(load1: 2.49)))
    }

    /// 校准上界之上（2.51 ≥ 2.5）→ dirty——③ 校准值 2.5 的回归钉。
    func testCleanWindowJustAboveLoad1Limit() {
        XCTAssertFalse(isCleanWindow(sample(load1: 2.51)))
    }

    /// R2 初值 2.0 时代会被拒、③ 校准后放行的实测净窗值（2.13，
    /// wholeImage512x4 自身足迹）→ 必须 clean（校准的目的所在）。
    func testCleanWindowAcceptsCalibratedSelfFootprint() {
        XCTAssertTrue(isCleanWindow(sample(load1: 2.13)))
    }

    /// 争用带实测值（3.19，strata 事故样本）→ 必须仍拒（校准不放松
    /// 真争用的检出——A1：宁严勿松的边界）。
    func testCleanWindowRejectsContentionBand() {
        XCTAssertFalse(isCleanWindow(sample(load1: 3.19)))
    }

    /// load1 净但 cpuBusy 超阈（25.1%）→ 仍拒（其余三项不随校准变动）。
    func testCleanWindowRejectsCpuBusyOverLimit() {
        XCTAssertFalse(isCleanWindow(sample(load1: 1.0, cpuBusy: 25.1)))
    }

    /// load1 净但 memFree 不达标（15.0%，须 > 15）→ 仍拒。
    func testCleanWindowRejectsMemFreeAtLimit() {
        XCTAssertFalse(isCleanWindow(sample(load1: 1.0, memFree: 15.0)))
    }
}