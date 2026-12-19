import XCTest
import HandyBarKit

/// light-switch 控制器测试（8 例，计划钉值 §Task 1 Step 5）。全部经
/// MockLightSwitchEngine 驱动：只验证控制器行为与引擎调用记录，不依赖真实
/// 系统外观（真实引擎的键映射/脚本文本/错误码映射钉在
/// SystemAppearanceEngineTests，隔离 suite + 纯函数，不触真实域）。
@MainActor
final class LightSwitchControllerTests: XCTestCase {
    private var engine: MockLightSwitchEngine!
    private var controller: LightSwitchController!

    override func setUp() {
        super.setUp()
        engine = MockLightSwitchEngine()
        controller = LightSwitchController(engine: engine)
    }

    // 1. selectedMode 初值 .dark（N2：仅 UI 默认选中，不代用户写入）
    func test_initial_selected_mode_is_dark() {
        XCTAssertEqual(controller.selectedMode, .dark)
    }

    // 2. currentMode 初值 nil（未读不伪造；lastError 同样初值 nil）
    func test_initial_current_mode_is_nil() {
        XCTAssertNil(controller.currentMode)
        XCTAssertNil(controller.lastError)
    }

    // 3. refresh：引擎报 .dark → currentMode = .dark，不产生错误
    func test_refresh_maps_dark() {
        engine.mode = .dark
        controller.refresh()
        XCTAssertEqual(controller.currentMode, .dark)
        XCTAssertNil(controller.lastError)
    }

    // 4. refresh：引擎报 .auto → currentMode = .auto（三态读取映射保留）
    func test_refresh_maps_auto() {
        engine.mode = .auto
        controller.refresh()
        XCTAssertEqual(controller.currentMode, .auto)
    }

    // 5. refresh：引擎报 nil（读不到）→ currentMode nil 如实、lastError nil（A1）
    func test_refresh_nil_is_honest() {
        engine.mode = nil
        controller.refresh()
        XCTAssertNil(controller.currentMode)
        XCTAssertNil(controller.lastError)
    }

    // 6. setMode 成功：先注入失败置 error → 成功后 lastError 清空 +
    //    currentMode 经 refresh() 回读更新
    func test_set_mode_success_refreshes_and_clears_error() {
        engine.mode = .dark
        engine.errorToThrow = .tccDenied
        controller.refresh()                        // currentMode = .dark
        controller.setMode(.light)                  // 失败 → error
        XCTAssertEqual(controller.lastError, .tccDenied)
        XCTAssertEqual(controller.currentMode, .dark)
        engine.errorToThrow = nil
        engine.mode = .light                        // 模拟系统外观已切换
        controller.setMode(.light)                  // 成功 → error 清空 + 回读
        XCTAssertNil(controller.lastError)
        XCTAssertEqual(controller.currentMode, .light)
    }

    // 7. setMode 失败：currentMode 不变（不伪造）；selectedMode 已更新
    //    （UI 意图记录）；lastError = 映射错误
    func test_set_mode_failure_sets_error_and_keeps_mode() {
        engine.mode = .dark
        engine.errorToThrow = .appleScriptFailed("boom")
        controller.refresh()
        controller.setMode(.light)
        XCTAssertEqual(controller.lastError, .appleScriptFailed("boom"))
        XCTAssertEqual(controller.currentMode, .dark)      // 不变（A1）
        XCTAssertEqual(controller.selectedMode, .light)    // UI 意图已记录
    }

    // 8. setMode 参数原样传给引擎（钉值）+ selectedMode 同步更新
    func test_set_mode_passes_selected_mode_to_engine() {
        controller.setMode(.auto)
        XCTAssertEqual(engine.setModeCalls, [.auto])
        XCTAssertEqual(controller.selectedMode, .auto)
    }
}