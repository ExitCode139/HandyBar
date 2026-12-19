import XCTest
import HandyBarKit

/// 真实引擎 `SystemAppearanceEngine` 测试（5 例，计划钉值 §Task 1 Step 5）。
/// 写入仅触 N6 注入的 `UserDefaults(suiteName:)` 隔离域，绝不写真实域；
/// 读路径实证（2026-12-19）：suite 读取 fall-through 至 NSGlobalDomain
/// （深色机全局域有 AppleInterfaceStyle="Dark"），故「两键皆缺」无法在
/// suite 中构造 → 测试 10 以影子值钉浅色分支（任意机器确定性）。
/// 写路径不在此真实执行（System Events 真实执行 + TCC 弹框归 owner
/// GUI 验收，设计 §7），只钉纯函数面：脚本文本（N4）与错误码映射（N5）。
final class SystemAppearanceEngineTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var engine: SystemAppearanceEngine!

    override func setUp() {
        super.setUp()
        suiteName = "test.systemappearanceengine.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        engine = SystemAppearanceEngine(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // 9. N3 映射：AppleInterfaceStyle="Dark" → .dark（auto 影子 false 钉住
    //    fall-through：全局域 auto 若为 true 会漏入，显式 false 屏蔽，
    //    任意机器确定性；false 与缺省在引擎中同分支）
    func test_read_mode_dark() {
        defaults.set("Dark", forKey: "AppleInterfaceStyle")
        defaults.set(false, forKey: "AppleInterfaceStyleSwitchesAutomatically")
        XCTAssertEqual(engine.currentMode, .dark)
    }

    // 10. N3 映射：浅色语义 → .light。实证注记（2026-12-19）：suite 读取
    //     fall-through 至 NSGlobalDomain（深色机全局域 AppleInterfaceStyle
    //     ="Dark"），「suite 两键皆缺」仍会读到全局深色值 → 无法构造真缺省；
    //     以影子值（style 非 Dark + auto false）钉浅色分支——与缺省走同一
    //     引擎比较（string != "Dark" 且 !auto），任意机器确定性通过。
    func test_read_mode_light() {
        defaults.set("", forKey: "AppleInterfaceStyle")
        defaults.set(false, forKey: "AppleInterfaceStyleSwitchesAutomatically")
        XCTAssertEqual(engine.currentMode, .light)
    }

    // 11. N3 映射：auto=true → .auto（优先于基值，即使 AppleInterfaceStyle 存在）
    func test_read_mode_auto() {
        defaults.set("Dark", forKey: "AppleInterfaceStyle")
        defaults.set(true, forKey: "AppleInterfaceStyleSwitchesAutomatically")
        XCTAssertEqual(engine.currentMode, .auto)
    }

    // 12. N4 脚本文本钉值：System Events tell + dark mode true/false 两分支
    func test_dark_mode_script_text() {
        let dark = SystemAppearanceEngine.darkModeScript(true)
        let light = SystemAppearanceEngine.darkModeScript(false)
        XCTAssertTrue(dark.contains("tell application \"System Events\""))
        XCTAssertTrue(dark.contains("set dark mode to true"))
        XCTAssertTrue(light.contains("set dark mode to false"))
        // N4 钉死完整文本（设计 §6：appearance preferences 公开属性路径）
        XCTAssertEqual(dark,
            "tell application \"System Events\" to tell appearance preferences to set dark mode to true")
        XCTAssertEqual(light,
            "tell application \"System Events\" to tell appearance preferences to set dark mode to false")
    }

    // 13. N5 错误码映射（纯函数化裁决）：-1743 errAEEventNotPermitted →
    //     .tccDenied；其余码 → .appleScriptFailed(errorMessage)
    func test_tcc_error_code_mapping() {
        XCTAssertEqual(SystemAppearanceEngine.mapScriptError([
            NSAppleScript.errorNumber: -1743,
            NSAppleScript.errorMessage: "Not authorized to send Apple events to System Events.",
        ]), .tccDenied)
        XCTAssertEqual(SystemAppearanceEngine.mapScriptError([
            NSAppleScript.errorNumber: -600,
            NSAppleScript.errorMessage: "boom",
        ]), .appleScriptFailed("boom"))
    }
}