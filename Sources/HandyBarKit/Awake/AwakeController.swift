import Combine
import Foundation

/// awake 模块控制器：把 `AwakeEngine` 包装成可观察的状态机
/// （@MainActor ObservableObject，先例 BatchQueue）。
/// 核心不变量：**断言与时长解耦**——引擎只管持有/释放断言，
/// 时长簿记（expiresAt/倒计时）全在控制器；激活中切时长不触碰引擎。
///
/// 语义边界（契约 §1–6）：
/// 1. activate() 在 .inactive 才生效；deactivate() 幂等。
/// 2. 定时模式 expiresAt = 激活时刻 + 分钟×60；激活中 selectDuration
///    改为 expiresAt = 当下 + 新分钟×60（startedAt 保持会话起始不变）。
/// 3. minutes 越界钳制到 1...1440（防御性钳制；UI 另有输入校验）。
/// 4. 倒计时为墙钟：remaining = expiresAt − date，系统睡眠不暂停。
/// 5. 窗口关闭不影响激活态（控制器是 app 生命周期 @StateObject）；
///    app 退出由 OS 回收断言，无 deinit 清理路径（D7）。
/// 6. 显示器睡眠重建失败（激活中切开关时引擎失败）→ deactivate()
///    + lastError，状态诚实（A1）。
@MainActor
public final class AwakeController: ObservableObject {
    /// 状态机当前状态；初值 .inactive。
    @Published public private(set) var state: AwakeState = .inactive
    /// 剩余秒；inactive / indefinite 为 nil。
    @Published public private(set) var remaining: TimeInterval?
    /// 是否允许显示器睡眠；初值 false（= 屏幕常亮，设计 §2）。
    @Published public private(set) var allowDisplaySleep: Bool = false
    /// 最近一次诚实错误（A1）；成功激活与 deactivate 时清除。
    @Published public private(set) var lastError: AwakeError?
    /// 用户选择的时长：未激活仅记录（下次 activate 使用）；
    /// 激活中触发簿记更新（语义边界 §2）。
    @Published public private(set) var selectedDuration: AwakeDuration = .indefinite

    private let engine: AwakeEngine
    private var timer: Timer?

    public init(engine: AwakeEngine) {
        self.engine = engine
    }

    /// 生产工厂：真实 IOPM 引擎（Task 2 引入；app 接线用）。
    public static func live() -> AwakeController { AwakeController(engine: IOPMAwakeEngine()) }

    // MARK: - Public API

    /// 未激活：仅记录（下次 activate 使用）。激活中：同步更新 expiresAt
    /// 簿记与倒计时（= now + 新时长；startedAt 不变）——**不触碰引擎**
    /// （断言与时长解耦）。
    public func selectDuration(_ duration: AwakeDuration) {
        selectedDuration = duration
        guard case .active = state else { return }
        let clamped = Self.clamped(duration)
        let now = Date()
        if case let .active(_, startedAt, _) = state {
            state = .active(duration: clamped, startedAt: startedAt,
                            expiresAt: Self.expires(for: clamped, from: now))
        }
        startCountdown()
    }

    /// 引擎 acquire(blockDisplaySleep: !allowDisplaySleep) → 成功进 .active
    /// （expiresAt = now + 时长，indefinite 为 nil；定时模式起 1s 倒计时）；
    /// 已激活时调用为 no-op；失败 → lastError = .acquireFailed，
    /// 保持 .inactive（A1，不伪造成功）。
    public func activate() {
        guard !isActive else { return }
        let duration = Self.clamped(selectedDuration)
        guard engine.acquire(blockDisplaySleep: !allowDisplaySleep) else {
            lastError = .acquireFailed
            return
        }
        lastError = nil
        let now = Date()
        state = .active(duration: duration, startedAt: now,
                        expiresAt: Self.expires(for: duration, from: now))
        startCountdown()                 // indefinite → 直接停表
    }

    /// 幂等：release + 停倒计时 + .inactive + 清 remaining/lastError。
    public func deactivate() {
        stopCountdown()
        engine.release()                // 引擎侧幂等；未持有时调用安全
        state = .inactive
        remaining = nil
        lastError = nil
    }

    /// 未激活：仅记录开关。激活中：engine.acquire(blockDisplaySleep: !value)
    /// 重建断言集；重建失败 → deactivate()（状态诚实）+ lastError
    /// （语义边界 §6，A1）。重建成功状态保持 active（startedAt/expiresAt
    /// 不变——断言与时长解耦）。
    public func setAllowDisplaySleep(_ value: Bool) {
        allowDisplaySleep = value
        guard isActive else { return }
        guard engine.acquire(blockDisplaySleep: !value) else {
            deactivate()
            lastError = .acquireFailed
            return
        }
    }

    /// 倒计时推进（定时器每秒调用；测试直接传 date）。date >= expiresAt →
    /// 自动 deactivate()；否则 remaining = max(0, expiresAt − date)
    /// （墙钟，语义边界 §4）。未激活/无限期调用为 no-op。
    public func tick(at date: Date = Date()) {
        guard case let .active(_, _, expiresAt) = state, let expiresAt else { return }
        if date >= expiresAt {
            deactivate()                // 归零自动失效
            return
        }
        remaining = max(0, expiresAt.timeIntervalSince(date))
    }

    // MARK: - Private

    /// 防御性钳制（语义边界 §3）：minutes 越界 → 1...1440。
    private static func clamped(_ duration: AwakeDuration) -> AwakeDuration {
        guard case let .minutes(minutes) = duration else { return duration }
        return .minutes(min(max(minutes, AwakeDuration.minMinutes), AwakeDuration.maxMinutes))
    }

    /// expiresAt 计算：indefinite → nil；定时 → from + 分钟×60。
    private static func expires(for duration: AwakeDuration, from date: Date) -> Date? {
        guard case let .minutes(minutes) = duration else { return nil }
        return date.addingTimeInterval(TimeInterval(minutes * 60))
    }

    /// D2：Timer.scheduledTimer（主 runloop）+ assumeIsolated；[weak self]
    /// 防循环引用。indefinite 无 expiresAt → 不起表，remaining 保持 nil。
    private func startCountdown() {
        stopCountdown()
        guard case let .active(_, _, expiresAt) = state, expiresAt != nil else {
            remaining = nil
            return
        }
        tick()                          // 立即发布一次剩余
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }   // 主 runloop 触发，安全
        }
    }

    private func stopCountdown() {
        timer?.invalidate()
        timer = nil
    }
}

// MARK: - 只读便捷访问器（契约的一部分，公开：测试与 UI 用）

extension AwakeController {
    /// 激活中的 startedAt（未激活为 nil）。
    public var startedAt: Date? {
        guard case let .active(_, startedAt, _) = state else { return nil }
        return startedAt
    }

    /// 激活中的 expiresAt（未激活/无限期为 nil）。
    public var expiresAt: Date? {
        guard case let .active(_, _, expiresAt) = state else { return nil }
        return expiresAt
    }

    /// 激活中的时长（未激活为 nil）。
    public var activeDuration: AwakeDuration? {
        guard case let .active(duration, _, _) = state else { return nil }
        return duration
    }

    /// 当前是否激活。
    public var isActive: Bool {
        if case .active = state { return true }
        return false
    }
}
