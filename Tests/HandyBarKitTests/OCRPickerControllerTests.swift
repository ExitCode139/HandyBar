import Combine
import XCTest
import HandyBarKit

/// OCRPickerController 状态机测试（T4 brief Step 1，12 条）：
/// preflight 拒绝拦截 / 授权进入 / picking 中重入 no-op / happy path 复制+入册 /
/// 复制原文未 trim / 纯空白与空串零副作用 / 捕获失败关窗 / 识别抛错 /
/// 识别中取消代令牌丢弃迟到结果 / 识别中重入拦截 / submit 非 picking no-op +
/// 空闲 cancel 安全。
/// 全部经 MockColorCaptureEngine + MockOCREngine + 记录型 copy 闭包驱动；
/// 历史用每测试唯一 suite UserDefaults（沿 ColorPickerControllerTests 先例）。
/// 异步等待确定性模式（brief 钉）：XCTestExpectation + `$isPicking` sink——
/// isPicking 落 false 时 fulfill，绝不 sleep 轮询。
@MainActor
final class OCRPickerControllerTests: XCTestCase {
    private var capture: MockColorCaptureEngine!
    private var ocr: MockOCREngine!
    private var history: TextHistoryStore!
    private var controller: OCRPickerController!
    private var copied: [String] = []
    private var suiteName = ""
    private var defaults = UserDefaults.standard   // setUp 里换真实 suite

    override func setUp() {
        super.setUp()
        capture = MockColorCaptureEngine()
        ocr = MockOCREngine()
        suiteName = "test.ocrpickercontroller.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        history = TextHistoryStore(userDefaults: defaults)
        copied = []
        controller = OCRPickerController(captureEngine: capture, ocrEngine: ocr,
                                         history: history,
                                         copy: { self.copied.append($0) })
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// 1×1 不透明像素区域（控制器只关心捕获非 nil + CGImage 转换成功，
    /// 像素内容与 OCR 语义无关）。
    private func region() -> CapturedRegion {
        CapturedRegion(pixels: [RGBA(r: 10, g: 20, b: 30, a: 255)],
                       width: 1, height: 1, originX: 0, originY: 0)
    }

    /// 确定性异步等待（brief 钉）：`$isPicking` dropFirst 跳过订阅时的当前值
    /// 重放，落 false 时 fulfill。cancellable 必须在 wait 返回前保持存活
    /// （调用方 let 绑定至作用域末尾即可）。
    private func pickingEnded() -> (XCTestExpectation, AnyCancellable) {
        let done = expectation(description: "isPicking → false")
        let cancellable = controller.$isPicking
            .dropFirst()
            .sink { isPicking in
                if !isPicking { done.fulfill() }
            }
        return (done, cancellable)
    }

    // 1. preflight 拒绝：.permissionDenied、isPicking 保持 false、零复制/历史
    //    副作用（D1 拦截；A1 诚实错误）；preflight 短路，两个引擎都从未被调用
    func test_denied_preflight_returns_permissionDenied_without_side_effects() {
        capture.isAuthorized = false
        let result = controller.requestPicking()
        XCTAssertEqual(result, .permissionDenied)
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
        XCTAssertNil(ocr.lastImage)          // 引擎从未被调用
        XCTAssertNil(capture.lastCapture)
    }

    // 2. 授权：.entering + isPicking = true；此刻尚无副作用（不复制、不入册、
    //    两个引擎都未被触发）；注入存储同一性
    func test_authorized_request_enters_picking() {
        capture.isAuthorized = true
        let result = controller.requestPicking()
        XCTAssertEqual(result, .entering)
        XCTAssertTrue(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertTrue(controller.history === history)   // 注入存储同一性
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
        XCTAssertNil(capture.lastCapture)
        XCTAssertNil(ocr.lastImage)
    }

    // 3. picking 中重入：no-op 返回 .entering、isPicking 保持 true；且 no-op
    //    语义不复检 preflight（进入后授权被撤销也仍 .entering——沿 ColorPicker
    //    测试 8 先例，不重新裁决）
    func test_reentrant_request_is_noop_and_returns_entering() {
        capture.isAuthorized = true
        XCTAssertEqual(controller.requestPicking(), .entering)
        capture.isAuthorized = false          // 进入后授权被撤销
        let again = controller.requestPicking()
        XCTAssertEqual(again, .entering)      // no-op，不按 preflight 重新裁决
        XCTAssertTrue(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 4. happy path：requestPicking → mock 区域 + result "Hello 世界" → submit
    //    → 等 isPicking 落 false → copied == ["Hello 世界"] + history 入册 +
    //    isRecognizing false；识别确实执行过（lastImage 非 nil）
    func test_happy_path_copies_text_adds_history_and_ends_both_states() {
        capture.isAuthorized = true
        capture.result = region()
        ocr.result = "Hello 世界"
        XCTAssertEqual(controller.requestPicking(), .entering)
        controller.submit(x: 0, y: 0, width: 1, height: 1, screen: 0)
        XCTAssertTrue(controller.isRecognizing)   // submit 内同步置位（非异步后补）
        let (done, cancellable) = pickingEnded()
        wait(for: [done], timeout: 5.0)
        _ = cancellable
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertEqual(copied, ["Hello 世界"])
        XCTAssertEqual(history.entries, ["Hello 世界"])
        XCTAssertNotNil(ocr.lastImage)   // recognize 执行过（CGImage 转换通过）
    }

    // 5. 复制原文未 trim：result 含首尾空白/换行 → copied/history 逐字含空白
    //    （空白判定仅 trimmed；"  Hello\nWorld  " trimmed 非空 → 全路径副作用）
    func test_copy_preserves_untrimmed_text_verbatim() {
        capture.isAuthorized = true
        capture.result = region()
        ocr.result = "  Hello\nWorld  "
        controller.requestPicking()
        controller.submit(x: 0, y: 0, width: 1, height: 1, screen: 0)
        let (done, cancellable) = pickingEnded()
        wait(for: [done], timeout: 5.0)
        _ = cancellable
        XCTAssertEqual(copied, ["  Hello\nWorld  "])
        XCTAssertEqual(history.entries, ["  Hello\nWorld  "])
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
    }

    // 6. 纯空白 result（"  \n  "）：trimmed 空 → 零复制零入册 + 关窗（双 false）
    func test_whitespace_only_result_has_zero_side_effects() {
        capture.isAuthorized = true
        capture.result = region()
        ocr.result = "  \n  "
        controller.requestPicking()
        controller.submit(x: 0, y: 0, width: 1, height: 1, screen: 0)
        let (done, cancellable) = pickingEnded()
        wait(for: [done], timeout: 5.0)
        _ = cancellable
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 7. 空串 result：同上（零复制零入册 + 关窗）
    func test_empty_result_has_zero_side_effects() {
        capture.isAuthorized = true
        capture.result = region()
        ocr.result = ""
        controller.requestPicking()
        controller.submit(x: 0, y: 0, width: 1, height: 1, screen: 0)
        let (done, cancellable) = pickingEnded()
        wait(for: [done], timeout: 5.0)
        _ = cancellable
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 8. 捕获失败（mock result nil → captureRect 返回 nil）：submit 同步路径
    //    即关窗（isPicking false）+ 零副作用；识别从未被触发
    func test_capture_failure_closes_window_without_side_effects() {
        capture.isAuthorized = true
        capture.result = nil                 // captureRect → nil
        controller.requestPicking()
        controller.submit(x: 0, y: 0, width: 1, height: 1, screen: 0)
        XCTAssertFalse(controller.isPicking)     // 同步失败：submit 返回即已关窗
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertNil(ocr.lastImage)             // recognize 从未被调用
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 9. 识别抛错：双 false + 零复制零入册（A1 不伪造）
    func test_recognition_error_ends_both_states_without_side_effects() {
        capture.isAuthorized = true
        capture.result = region()
        ocr.error = OCRError.recognitionFailed
        controller.requestPicking()
        controller.submit(x: 0, y: 0, width: 1, height: 1, screen: 0)
        let (done, cancellable) = pickingEnded()
        wait(for: [done], timeout: 5.0)
        _ = cancellable
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 10. 识别中取消丢弃：mock delay 0.5s + result "late" → submit → 立即
    //     cancel()（只作废代令牌，不取消 Task——mock delay 照常睡完返回迟到
    //     结果）→ 双 false → 等过 delay → copied/history 仍空（apply guard
    //     按代令牌丢弃迟到结果）。等过 delay = 单个 timer Task + expectation
    //     （700ms > 500ms，主队列 FIFO 保证 apply 先于 fulfill 被处理）。
    func test_cancel_during_recognition_discards_late_result() {
        capture.isAuthorized = true
        capture.result = region()
        ocr.result = "late"
        ocr.delay = .milliseconds(500)
        controller.requestPicking()
        controller.submit(x: 0, y: 0, width: 1, height: 1, screen: 0)
        controller.cancel()
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        let pastDelay = expectation(description: "waited past mock delay")
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            pastDelay.fulfill()
        }
        wait(for: [pastDelay], timeout: 5.0)
        XCTAssertNotNil(ocr.lastImage)   // 证明 recognize 确实执行过（迟到结果已返回）
        XCTAssertEqual(copied, [])       // 代令牌丢弃：零复制
        XCTAssertEqual(history.entries, [])
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
    }

    // 11. 识别中重入拦截：delay mock → submit → requestPicking → no-op 返回
    //     .entering（isRecognizing 保持 true，D1.6）→ 完成后双 false（result
    //     默认空串 → noText 路径：零复制零入册）
    func test_request_picking_during_recognition_is_noop() {
        capture.isAuthorized = true
        capture.result = region()
        ocr.delay = .milliseconds(300)
        controller.requestPicking()
        controller.submit(x: 0, y: 0, width: 1, height: 1, screen: 0)
        XCTAssertTrue(controller.isPicking)
        XCTAssertTrue(controller.isRecognizing)
        // 识别中重入：no-op 返回 .entering、状态不变（D1.6 全程拦截）
        XCTAssertEqual(controller.requestPicking(), .entering)
        XCTAssertTrue(controller.isPicking)
        XCTAssertTrue(controller.isRecognizing)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
        let (done, cancellable) = pickingEnded()
        wait(for: [done], timeout: 5.0)
        _ = cancellable
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }

    // 12. submit 非 picking 态 no-op（捕获从未被触发、零副作用）；cancel
    //     空闲调用安全（无崩溃、状态不变）
    func test_submit_without_picking_is_noop_and_idle_cancel_is_safe() {
        controller.submit(x: 0, y: 0, width: 1, height: 1, screen: 0)
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertNil(capture.lastCapture)   // 捕获从未被调用
        XCTAssertNil(ocr.lastImage)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
        // cancel 空闲调用安全
        controller.cancel()
        XCTAssertFalse(controller.isPicking)
        XCTAssertFalse(controller.isRecognizing)
        XCTAssertEqual(copied, [])
        XCTAssertEqual(history.entries, [])
    }
}