import XCTest
import CoreGraphics
import HandyBarKit

/// MockOCREngine 测试缝行为（T2 brief Step 1）：默认 result 空串 / 配置 result
/// 原样返回 / 配置 error 抛出（优先于 result）/ lastImage 记录且尺寸 = 捕获区域
/// 宽高（第二次调用更新）/ delay 缝慢识别 / error 路径也记录调用。
/// 沿 MockColorCaptureEngine「防御不吞调用记录」先例。
final class OCREngineTests: XCTestCase {
    /// 1×1 黑像素 CGImage（经 OCRImage 真实构造，顺带验证协议缝可用）。
    private func dummyImage() throws -> CGImage {
        let region = CapturedRegion(pixels: [RGBA(r: 0, g: 0, b: 0, a: 255)],
                                    width: 1, height: 1, originX: 0, originY: 0)
        return try XCTUnwrap(OCRImage.cgImage(from: region))
    }

    // 1. 默认 result 空串：未配置 → recognize 返回 ""
    func test_default_result_is_empty_string() async throws {
        let engine = MockOCREngine()
        let text = try await engine.recognize(try dummyImage())
        XCTAssertEqual(text, "")
    }

    // 2. 配置 result 原样返回（中英混排/多行/空白均不改写）
    func test_configured_result_returned_verbatim() async throws {
        let engine = MockOCREngine()
        engine.result = "Hello 世界\n第二行  "
        let text = try await engine.recognize(try dummyImage())
        XCTAssertEqual(text, "Hello 世界\n第二行  ")
    }

    // 3. 配置 error 抛出；error 优先于 result（result 已配置也不返回）
    func test_configured_error_is_thrown_and_wins_over_result() async throws {
        let engine = MockOCREngine()
        engine.result = "不应出现"
        engine.error = OCRError.recognitionFailed
        do {
            _ = try await engine.recognize(try dummyImage())
            XCTFail("expected OCRError.recognitionFailed to be thrown")
        } catch let error as OCRError {
            XCTAssertEqual(error, .recognitionFailed)
        }
    }

    // 4. lastImage 记录且尺寸 = 捕获区域宽高；第二次调用更新为最新入参
    func test_lastImage_records_input_with_region_dimensions() async throws {
        let engine = MockOCREngine()
        let region = CapturedRegion(pixels: Array(repeating: RGBA(r: 1, g: 2, b: 3, a: 255),
                                                  count: 5 * 4),
                                    width: 5, height: 4, originX: 10, originY: 20)
        let image = try XCTUnwrap(OCRImage.cgImage(from: region))
        _ = try await engine.recognize(image)
        let first = try XCTUnwrap(engine.lastImage)
        XCTAssertEqual(first.width, 5)
        XCTAssertEqual(first.height, 4)

        // 第二次调用：lastImage 更新（记录最近一次，不累积）
        let region2 = CapturedRegion(pixels: Array(repeating: RGBA(r: 0, g: 0, b: 0, a: 255),
                                                   count: 3 * 2),
                                     width: 3, height: 2, originX: 0, originY: 0)
        let image2 = try XCTUnwrap(OCRImage.cgImage(from: region2))
        _ = try await engine.recognize(image2)
        let second = try XCTUnwrap(engine.lastImage)
        XCTAssertEqual(second.width, 3)
        XCTAssertEqual(second.height, 2)
    }

    // 5. delay 缝：慢识别——等待至少 delay 后才返回 result（识别中态测试用）。
    //    下界宽松（0.2s < 0.3s 配置）防 flaky；不设上界断言。
    func test_delay_defers_recognition_result() async throws {
        let engine = MockOCREngine()
        engine.result = "延迟后返回"
        engine.delay = .milliseconds(300)
        let start = ProcessInfo.processInfo.systemUptime
        let text = try await engine.recognize(try dummyImage())
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertEqual(text, "延迟后返回")
        XCTAssertGreaterThan(elapsed, 0.2)
    }

    // 6. error 路径也记录 lastImage（调用发生过；防御不吞记录，沿 Mock 先例）
    func test_lastImage_recorded_even_when_error_thrown() async throws {
        let engine = MockOCREngine()
        engine.error = OCRError.captureFailed
        do {
            _ = try await engine.recognize(try dummyImage())
            XCTFail("expected error")
        } catch {
            // 预期抛出
        }
        XCTAssertNotNil(engine.lastImage)
        XCTAssertEqual(engine.lastImage?.width, 1)
    }
}