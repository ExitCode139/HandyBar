import Foundation

/// light-switch 模块外观抽象——控制器只依赖本协议。
/// 真实实现：SystemAppearanceEngine（UserDefaults 读 + NSAppleScript 写）；
/// 测试实现：MockLightSwitchEngine。
public protocol LightSwitchEngine {
    /// 当前外观模式；nil = 读不到（诚实，A1——不伪造）。
    var currentMode: AppearanceMode? { get }
    /// 设置外观模式；失败抛 `LightSwitchError`（A1——绝不伪造成功）。
    func setMode(_ mode: AppearanceMode) throws
}

/// 外观三态。`.auto` = 跟随系统日程（自动外观）。
/// R1 spike 裁决（2026-12-19）：defaults 写 auto 不即时生效 → v1 UI 收两态
/// （深/浅），`.auto` 保留在枚举与读取映射中（J1 回退，设计 §6/§8 L1）。
public enum AppearanceMode: Hashable, Sendable {
    case dark
    case light
    case auto
}

/// 诚实错误（A1）：写失败 → 控制器置 error 如实呈现，绝不伪造成功。
public enum LightSwitchError: Error, Equatable {
    /// AppleScript 执行失败；associated value = NSAppleScript 错误描述
    /// （NSAppleScript.errorMessage，缺失时为兜底文案）。
    case appleScriptFailed(String)
    /// System Events 自动化授权被拒（OSStatus -1743 errAEEventNotPermitted，N5）；
    /// UI 引导去 系统设置 → 隐私与安全性 → 自动化。
    case tccDenied
}