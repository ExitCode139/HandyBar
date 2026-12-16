import XCTest
import HandyBarKit

/// ColorPickerController 状态机测试（T4 brief Step 1 + 绑定语义 D1/D2）：
/// preflight 拒绝拦截（无副作用）/ 授权进入取色 / picking 中 commit 复制+入册+
/// 退出 / 非 picking commit/cancel 安全 no-op / 重入防护 / cancel 不入册。
/// 全部经 MockColorCaptureEngine + 记录型 copy 闭包驱动；历史用每测试唯一
/// suite UserDefaults（新状态，零共享可变 fixture）。
@MainActor
final class ColorPickerControllerTests: XCTestCase {
    private var engine: MockColorCaptureEngine!
    private var history: ColorHistoryStore!
    private var controller: ColorPickerController!
    private var copied: [String] = []
    private var suiteName = ""
    private var defaults = UserDefaults.standard   // setUp 里换真实 suite

    override func setUp() {
        super.setUp()
        engine = MockColorCaptureEngine()
        suiteName = "test.colorpickercontroller.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        history = ColorHistoryStore(userDefaults: defaults)
        copied = []
        controller = ColorPickerController(engine: engine, history: history,
                                           copy: { self.copied.append($0) })
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// 不透明色值速记（a=255）。
    private func rgba(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> RGBA {
        RGBA(r: r, g: g, b: b, a: 255)
    }

    // 1. preflight 拒绝：.permissionDenied、isPicking 保持 false、无复制/历史
    //    副作用（D1 拦截；A1 诚实错误——绝不伪造取色）；preflight 短路，
    //    引擎从未被要求捕获
    func test_denied_preflight_returns_permissionDenied_without_side_effects() {
        engine.isAuthorized = false
        let result = controller.requestPicking()
        XCTAssertEqual(result, .permissionDenied)
        XCTAssertFalse(controller.isPicking)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
        XCTAssertNil(engine.lastCapture)   // 短路证明：captureRect 从未被调用
    }

    // 2. 授权：.entering + isPicking = true；此刻尚无副作用（不复制、不入册）
    func test_authorized_request_enters_picking() {
        engine.isAuthorized = true
        let result = controller.requestPicking()
        XCTAssertEqual(result, .entering)
        XCTAssertTrue(controller.isPicking)
        XCTAssertTrue(controller.history === history)   // 注入存储同一性
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 3. picking 中 commit：copy 值 = "#RRGGBB"（大写、零填充）+ 历史入册 +
    //    isPicking = false
    func test_commit_while_picking_copies_hex_adds_history_and_ends_picking() {
        engine.isAuthorized = true
        controller.requestPicking()
        controller.commit(rgba(18, 52, 168))
        XCTAssertEqual(copied, ["#1234A8"])
        XCTAssertEqual(history.entries, [rgba(18, 52, 168)])
        XCTAssertFalse(controller.isPicking)
    }

    // 4. 非不透明 alpha 的 commit：hex 忽略 alpha（ColorHex 契约），
    //    历史入册保留完整 RGBA（去重按 RGBA 相等）
    func test_commit_ignores_alpha_in_hex_but_keeps_full_rgba_in_history() {
        engine.isAuthorized = true
        controller.requestPicking()
        controller.commit(RGBA(r: 255, g: 136, b: 0, a: 128))
        XCTAssertEqual(copied, ["#FF8800"])
        XCTAssertEqual(history.entries, [RGBA(r: 255, g: 136, b: 0, a: 128)])
    }

    // 5. 非 picking 中 commit：安全 no-op（不复制、不入册、状态不变）
    func test_commit_without_picking_is_safe_noop() {
        controller.commit(rgba(255, 0, 0))
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
        XCTAssertFalse(controller.isPicking)
    }

    // 6. picking 中 cancel：退出取色、无副作用（不入册、不复制）
    func test_cancel_during_picking_exits_without_registering() {
        engine.isAuthorized = true
        controller.requestPicking()
        XCTAssertTrue(controller.isPicking)
        controller.cancel()
        XCTAssertFalse(controller.isPicking)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 7. 非 picking 中 cancel：安全 no-op
    func test_cancel_without_picking_is_safe_noop() {
        controller.cancel()
        XCTAssertFalse(controller.isPicking)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 8. 重入防护：picking 中再调 requestPicking → no-op 返回 .entering、
    //    isPicking 保持 true；且 no-op 语义不复检 preflight（进入后授权
    //    被撤销也仍 .entering——不重新裁决）
    func test_reentrant_request_is_noop_and_returns_entering() {
        engine.isAuthorized = true
        XCTAssertEqual(controller.requestPicking(), .entering)
        engine.isAuthorized = false          // 进入取色后授权被撤销
        let again = controller.requestPicking()
        XCTAssertEqual(again, .entering)     // no-op，不按 preflight 重新裁决
        XCTAssertTrue(controller.isPicking)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 9. 诚实转换：拒绝 → 授权后再次请求成功进入（无陈旧拒绝缓存）
    func test_request_after_permission_granted_enters_picking() {
        engine.isAuthorized = false
        XCTAssertEqual(controller.requestPicking(), .permissionDenied)
        engine.isAuthorized = true
        XCTAssertEqual(controller.requestPicking(), .entering)
        XCTAssertTrue(controller.isPicking)
    }
}