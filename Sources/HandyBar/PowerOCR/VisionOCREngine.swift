import CoreGraphics
import Foundation
import HandyBarKit
import os
import Vision

/// Vision 真识别引擎（Task 5，app target，非隔离类）：`VNRecognizeTextRequest` →
/// 逐行合并文本。实现 Kit `OCREngine` 协议（协议缝见 OCREngine.swift；测试替身
/// MockOCREngine）。
///
/// ## SDK 核实记录（Step 1 强制，MacOSX 26.2 SDK——头文件/swiftinterface 为准，不凭记忆；
/// SCScreenshot 15.2+ 教训。宿主 macOS 15.8.3，SDK 26.2，xcrun --show-sdk-path 核实）
///
/// **ObjC 头文件（Vision.framework/Headers/）**：
/// - `VNRecognizeTextRequest.h:54/64/69`：`recognitionLanguages: NSArray<NSString *>`、
///   `recognitionLevel: VNRequestTextRecognitionLevel`（`.accurate`=0 为默认）、
///   `usesLanguageCorrection: BOOL` —— 三属性真名确认。
/// - `VNRequestHandler.h:238`：`performRequests:error:` 为**同步**方法（"returns once all
///   requests have been finished"）；ObjC API **无** completion-handler 变体
///   （brief 所问 `perform(requests:handler:)` 在头文件中不存在）。
/// - `VNObservation.h:399`：`topCandidates:(NSUInteger)maxCandidateCount` →
///   `NSArray<VNRecognizedText*>`。
///
/// **Swift overlay（Vision.swiftmodule/arm64e-apple-macos.swiftinterface，SDK 26.2）**：
/// - `ImageRequestHandler`（swiftinterface:2172，`@available(macOS 15.0, ...)`——与部署
///   目标 15.0 恰好吻合，无需 `if #available` 守卫）：
///   `final public func perform<T>(_ request: T) async throws -> T.Result
///    where T : Vision.VisionRequest` —— **原生 async 变体存在**（采用路径）。
/// - `RecognizeTextRequest`（swiftinterface:2614，struct，`ImageProcessingRequest`
///   → `VisionRequest`）：`Result = [RecognizedTextObservation]`；属性
///   `recognitionLanguages: [Locale.Language]`（**注意：非 [String]**）、
///   `recognitionLevel: RecognitionLevel（.accurate/.fast）`、
///   `usesLanguageCorrection: Bool`、`customWords`、`minimumTextHeightFraction`、
///   `automaticallyDetectsLanguage`；`init(_ revision: Revision? = nil)`（默认最新 revision3）。
/// - `RecognizedTextObservation.topCandidates(_ maxCandidateCount: Int) -> [RecognizedText]`
///   （swiftinterface:1512）；`RecognizedText.string: String`（swiftinterface:1844）。
/// - `Locale.Language` 构造（Foundation.swiftinterface 26.2）：**无字符串标识符 init**
///   （仅 `init(components:)` / `init(languageCode:script:region:)`）——故
///   "zh-Hans" = `Locale.Language(languageCode: Locale.LanguageCode("zh"),
///   script: Locale.Script("Hans"))`（BCP-47 语言+脚本子标签 = 同义），
///   "en" = `Locale.Language(languageCode: Locale.LanguageCode("en"))`。
///   语言数组顺序 = 处理优先级（VNRecognizeTextRequest.h:51 注释）。
///
/// **采用结论**：新 Swift API（`ImageRequestHandler` + 原生 `perform`）——无需手动
/// continuation/队列桥接；`OCREngine` 协议注释「Vision async perform 自身不阻塞调用方」
/// 成立（识别经 async 挂起，控制器 MainActor Task 不冻结——UI 响应性列 owner GUI 实证项）。
final class VisionOCREngine: OCREngine {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "PowerOCR")

    func recognize(_ image: CGImage) async throws -> String {
        var request = RecognizeTextRequest()
        // 设计 D2 钉值：中英双语（zh-Hans 优先）+ 精确识别 + 语言校正。
        request.recognitionLanguages = [
            Locale.Language(languageCode: Locale.LanguageCode("zh"), script: Locale.Script("Hans")),
            Locale.Language(languageCode: Locale.LanguageCode("en")),
        ]
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        let handler = ImageRequestHandler(image)
        let observations: [RecognizedTextObservation]
        do {
            observations = try await handler.perform(request)
        } catch {
            // A1 诚实：原始错误如实记日志（诊断保留），对外抛规范错误类型——
            // 控制器 apply() 按失败路径处理（日志 + 双 false，不伪造文本）。
            Self.logger.error("Vision perform failed: \(String(describing: error), privacy: .public) — throwing recognitionFailed")
            throw OCRError.recognitionFailed
        }

        // 文本合并（设计 D2，合并职责在引擎）：按 Vision 返回顺序逐行
        // topCandidates(1).first?.string，行间 \n。观察无候选 → 跳过该行（防御，
        // 正常不发生）；空串原样保留（忠实合并——空白判定归控制器 trim 检查）。
        // 空结果 → 返回空串（引擎不抛错不伪造，控制器空白判定处理）。
        return observations
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}