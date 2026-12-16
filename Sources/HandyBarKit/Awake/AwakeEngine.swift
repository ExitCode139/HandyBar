import Foundation

/// awake 模块断言引擎抽象——控制器只依赖本协议。
/// 真实实现（Task 2）：IOPMAwakeEngine（IOPM 公开 API）；
/// 测试实现：MockAwakeEngine。
public protocol AwakeEngine {
    /// 当前是否持有断言。
    var isHeld: Bool { get }
    /// 建立断言集；**替换**已有持有（先释放旧的）。任一条创建失败 →
    /// 释放已创建部分、不留持有、返回 false。成功返回 true。
    @discardableResult
    func acquire(blockDisplaySleep: Bool) -> Bool
    /// 释放全部持有；未持有时调用安全（幂等）。
    func release()
}

/// awake 时长选择。`.indefinite` = 无限期；`.minutes(n)` 有效域 1...1440
/// （越界由控制器防御性钳制，语义边界 §3；UI 另有输入校验与错误提示）。
public enum AwakeDuration: Hashable, Sendable {
    case indefinite
    case minutes(Int)

    public static let minMinutes = 1
    public static let maxMinutes = 1440
}

/// 控制器状态机状态。active 的 `expiresAt` 在 `.indefinite` 时为 nil；
/// 倒计时为墙钟（语义边界 §4），系统睡眠不暂停。
public enum AwakeState: Equatable, Sendable {
    case inactive
    case active(duration: AwakeDuration, startedAt: Date, expiresAt: Date?)
}

/// 诚实错误（A1）：断言创建失败 → 控制器保持/回到 .inactive 并如实报错，
/// 绝不伪造成功。
public enum AwakeError: Error, Equatable {
    case acquireFailed
}
