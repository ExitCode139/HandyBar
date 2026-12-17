import CoreGraphics
import Foundation

/// `OCREngine` 的测试替身（沿 MockColorCaptureEngine 先例）：result/error/delay
/// 三缝 + 最近一次 recognize 入参记录。防御不吞调用记录：lastImage 先记录
/// （error 抛出路径也记录——调用发生过）。
public final class MockOCREngine: OCREngine {
    /// 测试缝：成功返回的识别文本。默认空串。
    public var result: String = ""
    /// 测试缝：非 nil → recognize 抛出该错误（优先于 result）。
    public var error: Error? = nil
    /// 测试缝：模拟慢识别（识别中态/迟到丢弃测试用）。
    /// `try?` 吞取消——取消语义由控制器代令牌处理（设计 D 取消丢弃），不靠 Task 取消。
    public var delay: Duration? = nil
    /// 最近一次 recognize 调用的入参（尺寸断言；不累积，只记最新）。
    public private(set) var lastImage: CGImage?

    public init() {}

    public func recognize(_ image: CGImage) async throws -> String {
        lastImage = image
        if let delay {
            try? await Task.sleep(for: delay)
        }
        if let error {
            throw error
        }
        return result
    }
}