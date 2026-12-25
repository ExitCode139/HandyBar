import Foundation

/// ⑯ D8 会话级 in-memory 撤销历史（class：session 持单实例；会话生命周期即弃，
/// 无持久化——设计 §4「持久化：无」。无锁——@MainActor session 单线程消费，T2 保证）。
public final class SnapHistory {
    private var frames: [WindowIdentityKey: SnapFrame] = [:]

    public init() {}

    /// 记住恢复 frame；同 key 覆盖 = latest 胜。
    public func remember(key: WindowIdentityKey, frame: SnapFrame) {
        frames[key] = frame
    }

    /// 读取恢复 frame；只读非破坏（peek），无记录 → nil。
    public func restoreFrame(for key: WindowIdentityKey) -> SnapFrame? {
        frames[key]
    }

    /// 是否有恢复记录。
    public func hasHistory(for key: WindowIdentityKey) -> Bool {
        frames[key] != nil
    }

    /// 遗忘 key（撤销消费——T2 写尝试后无条件调）。
    public func forget(key: WindowIdentityKey) {
        frames[key] = nil
    }

    /// 全清。
    public func clear() {
        frames.removeAll()
    }
}