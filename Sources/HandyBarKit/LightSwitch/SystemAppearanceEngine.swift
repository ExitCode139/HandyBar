import Foundation

/// 真实外观引擎（设计 §6）：
/// - **读**（N3）：注入域（N6，默认 `.standard`——读路径实测 fall-through 到
///   NSGlobalDomain，2026-12-19）`AppleInterfaceStyle`=="Dark" → `.dark`；
///   `AppleInterfaceStyleSwitchesAutomatically`=true 优先 → `.auto`；否则 `.light`。
/// - **写深/浅**（N4）：NSAppleScript → System Events appearance preferences
///   （唯一文档化公开写路径）；失败按 N5 映射（-1743 → .tccDenied）。
/// - **写 auto**：R1 spike 裁决（2026-12-19）= defaults 写入无即时效果 →
///   J1 回退：`setMode(.auto)` 抛错（防御，UI 不渲染自动选项）。
public final class SystemAppearanceEngine: LightSwitchEngine {
    private let defaults: UserDefaults

    /// N6 可测性注入：测试用 `UserDefaults(suiteName:)` 隔离域——写入仅触
    /// 注入域；读取 fall-through 至 NSGlobalDomain（只读，实证 2026-12-19，
    /// 测试 9/10 以影子值屏蔽全局值保确定性）。
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// N3 读取映射。defaults 读取不会失败（缺键有确定语义），故本引擎
    /// 恒返回值；nil = 协议层「读不到」缝，留给 Mock/未来实现。
    public var currentMode: AppearanceMode? {
        if defaults.bool(forKey: Self.autoSwitchKey) { return .auto }
        if defaults.string(forKey: Self.interfaceStyleKey) == "Dark" { return .dark }
        return .light
    }

    public func setMode(_ mode: AppearanceMode) throws {
        switch mode {
        case .dark:
            try runScript(Self.darkModeScript(true))
        case .light:
            try runScript(Self.darkModeScript(false))
        case .auto:
            // J1 回退（R1 spike 2026-12-19）：defaults 写 auto 键无即时效果
            // （变体 A/B 均无可观察生效，见 task-1 报告）→ v1 不提供写自动。
            // 防御分支：UI 不渲染自动选项，正常路径不会到达。
            throw LightSwitchError.appleScriptFailed("auto mode unavailable")
        }
    }

    // MARK: - 纯函数可测面

    /// N4 钉死脚本文本：System Events appearance preferences 公开属性路径
    /// （设计 §6）。`enabled` 渲染 true/false 两分支。
    public static func darkModeScript(_ enabled: Bool) -> String {
        "tell application \"System Events\" to tell appearance preferences to set dark mode to \(enabled)"
    }

    /// N5 错误映射（纯函数化裁决，测试 13 直钉）：错误字典
    /// `NSAppleScript.errorNumber` == -1743（errAEEventNotPermitted，TCC 拒）
    /// → `.tccDenied`；其余 → `.appleScriptFailed(NSAppleScript.errorMessage)`，
    /// message 缺失时兜底文案。
    public static func mapScriptError(_ errorInfo: [String: Any]) -> LightSwitchError {
        let code = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue
        if code == -1743 { return .tccDenied }
        let message = errorInfo[NSAppleScript.errorMessage] as? String
        return .appleScriptFailed(message ?? "AppleScript execution failed (no error message)")
    }

    // MARK: - Private

    /// 执行脚本：按 NSAppleScript 契约，失败 ⟹ errorInfo 非空（头文件：
    /// 失败时 nil 结果 + 错误字典；字典可不含任何键）。errorInfo 非空 →
    /// 映射抛错；为空 → 成功（无错误信息即无失败信号，A1 对称诚实）。
    private func runScript(_ source: String) throws {
        guard let script = NSAppleScript(source: source) else {
            throw LightSwitchError.appleScriptFailed("NSAppleScript(source:) returned nil")
        }
        var errorInfo: NSDictionary?
        _ = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            throw Self.mapScriptError(errorInfo as? [String: Any] ?? [:])
        }
    }

    /// N3 读取键名（UserDefaults 域；`.standard` 读路径 fall-through 至
    /// NSGlobalDomain）。测试以字面量键名钉值（改动此处 → 测试 9–11 红）。
    private static let interfaceStyleKey = "AppleInterfaceStyle"
    private static let autoSwitchKey = "AppleInterfaceStyleSwitchesAutomatically"
}