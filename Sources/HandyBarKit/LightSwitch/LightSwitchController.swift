import Combine
import Foundation

/// light-switch 模块控制器：把 `LightSwitchEngine` 包装成可观察状态
/// （@MainActor ObservableObject，先例 AwakeController）。
/// 核心不变量：**selectedMode 与 currentMode 解耦**——selectedMode 是 UI
/// 意图（初值 .dark，N2：仅默认选中，不代用户写入）；currentMode 是引擎
/// 读取回显（初值 nil = 未读，不伪造）。写失败 → lastError 如实呈现，
/// currentMode 保持不变（A1）。
@MainActor
public final class LightSwitchController: ObservableObject {
    /// 引擎读取回显的当前外观；初值 nil（未读，不伪造）。
    @Published public private(set) var currentMode: AppearanceMode?
    /// UI 选中的外观模式；初值 .dark（N2）。setMode 无论成败都更新
    /// （失败时 = UI 意图记录，测试 7 钉值）。
    @Published public private(set) var selectedMode: AppearanceMode = .dark
    /// 最近一次诚实错误（A1）；setMode 成功时清除。
    @Published public private(set) var lastError: LightSwitchError?

    private let engine: LightSwitchEngine

    public init(engine: LightSwitchEngine) {
        self.engine = engine
    }

    // MARK: - Public API

    /// 回读当前外观（窗口 onAppear + 每次 setMode 成功后调用）。
    /// 引擎读不到 → nil 如实（不伪造、不报错，A1）。
    public func refresh() {
        currentMode = engine.currentMode
    }

    /// 设置外观模式：selectedMode = mode（UI 意图）→ engine.setMode；
    /// 成功 → lastError 清空 + refresh() 回读；抛错 → lastError = 映射
    /// （A1：currentMode 不变，不伪造成功）。
    public func setMode(_ mode: AppearanceMode) {
        selectedMode = mode
        do {
            try engine.setMode(mode)
            lastError = nil
            refresh()
        } catch let error as LightSwitchError {
            lastError = error
        } catch {
            lastError = .appleScriptFailed(error.localizedDescription)
        }
    }
}