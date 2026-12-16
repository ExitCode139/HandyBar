import Foundation

/// `AwakeEngine` 的测试替身：记录调用参数并提供失败缝。
/// 替换语义在 mock 中即「最后一次 acquire 调用决定持有状态」：
/// `failAcquire = true` → acquire 返回 false 且不留持有（A1 路径）；
/// 否则 `isHeld = true`。release 幂等计数。
public final class MockAwakeEngine: AwakeEngine {
    public private(set) var isHeld = false
    /// 每次 acquire 的 blockDisplaySleep 参数（按调用顺序）。
    public private(set) var acquireCalls: [Bool] = []
    public private(set) var releaseCount = 0
    /// 测试缝：true → acquire 返回 false，不留持有。
    public var failAcquire = false

    public init() {}

    public func acquire(blockDisplaySleep: Bool) -> Bool {
        acquireCalls.append(blockDisplaySleep)
        guard !failAcquire else { return false }
        isHeld = true
        return true
    }

    public func release() {
        releaseCount += 1
        isHeld = false
    }
}
