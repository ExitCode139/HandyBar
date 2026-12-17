import Combine
import Foundation
import os

/// PowerOCR 模块控制器：把 `ColorCaptureEngine` + `OCREngine` 包装成可观察的
/// 状态机（沿 ColorPickerController 先例，@MainActor ObservableObject）。
///
/// 语义边界（设计 D1/D1.6/A1）：
/// 1. requestPicking() 先跑引擎 isAuthorized preflight：拒绝 → .permissionDenied，
///    isPicking 保持 false、零副作用（A1 诚实错误——绝不伪造文本）。重入
///    （picking 中或识别中）→ no-op 返回 .entering（不复检 preflight，D1.6
///    识别中态同样拦截）。
/// 2. submit(x:y:width:height:screen:) 仅 isPicking && !isRecognizing 时生效：
///    ① 同步捕获（主线程先例）→ ② CGImage 转换 → ③ isRecognizing = true +
///    代令牌递增 + 异步识别 Task（识别经引擎 async 路径挂起，不阻塞主线程）。
///    ①② 任一失败 → 关窗（isPicking = false）+ 日志，零副作用。
/// 3. apply（识别完成）：代令牌 guard——cancel() 已递增令牌时迟到结果丢弃；
///    成功且 trimmed 为空 → 不复制不入册（A1）；成功非空 → copy(**原始未 trim
///    文本**) + history.add(原文)（空白判定仅 trimmed）；抛错 → 日志 + 双 false
///    （A1 不伪造）。
/// 4. cancel()：双 false + 代令牌递增作废在途迟到结果（不取消 Task——迟到
///    结果返回后由 apply guard 丢弃）；空闲调用安全。
@MainActor
public final class OCRPickerController: ObservableObject {
    /// 进入 OCR 的结果：.entering = 进入框选覆盖层；.permissionDenied =
    /// preflight 拒绝、未进入（D1）。
    public enum PickResult: Equatable { case entering, permissionDenied }

    /// 当前是否处于框选态（覆盖层可见）；非框选时 false。
    @Published public private(set) var isPicking = false

    /// 当前是否处于识别中态（已提交、结果未回）；识别中重入同样拦截（D1.6）。
    @Published public private(set) var isRecognizing = false

    /// 文本历史存储（init 注入；公开只读——面板直接消费）。
    public let history: TextHistoryStore

    private let captureEngine: ColorCaptureEngine
    private let ocrEngine: OCREngine
    private let copy: (String) -> Void

    /// 识别代令牌：cancel() 递增以作废在途迟到结果（apply guard 比对）。
    private var recognitionGeneration = 0

    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "PowerOCR")

    public init(captureEngine: ColorCaptureEngine, ocrEngine: OCREngine,
                history: TextHistoryStore, copy: @escaping (String) -> Void) {
        self.captureEngine = captureEngine
        self.ocrEngine = ocrEngine
        self.history = history
        self.copy = copy
    }

    // MARK: - Public API

    /// 请求进入 OCR：先 preflight 屏幕录制权限（D1）。拒绝 → .permissionDenied
    /// （零副作用，A1）；授权且空闲 → isPicking = true，返回 .entering；
    /// picking/识别中重入 → no-op 返回 .entering（D1.6，不复检 preflight）。
    public func requestPicking() -> PickResult {
        guard !isPicking && !isRecognizing else { return .entering }
        guard captureEngine.isAuthorized else { return .permissionDenied }
        isPicking = true
        return .entering
    }

    /// 提交框选区域：仅 isPicking && !isRecognizing 时生效，其余安全 no-op。
    /// ① 同步捕获 → ② CGImage 转换 → ③ isRecognizing = true + 代令牌递增 +
    /// 异步识别 Task；①② 失败 → 关窗 + 日志（OCRError.captureFailed 语义），
    /// 零副作用。
    public func submit(x: Int, y: Int, width: Int, height: Int, screen: Int) {
        guard isPicking && !isRecognizing else { return }
        guard let region = captureEngine.captureRect(x: x, y: y, width: width, height: height, screen: screen) else {
            Self.logger.error("capture failed — \(width)x\(height) at (\(x), \(y)) screen \(screen) (captureFailed)")
            isPicking = false
            return
        }
        guard let image = OCRImage.cgImage(from: region) else {
            Self.logger.error("CGImage conversion failed — \(width)x\(height) (captureFailed)")
            isPicking = false
            return
        }
        isRecognizing = true
        recognitionGeneration += 1
        let generation = recognitionGeneration
        Task { @MainActor in
            do {
                let text = try await ocrEngine.recognize(image)
                apply(generation: generation, result: .success(text))
            } catch {
                apply(generation: generation, result: .failure(error))
            }
        }
    }

    /// 取消：双 false + 代令牌递增作废在途迟到结果（不取消 Task——mock/真实
    /// 引擎的慢识别会照常完成，迟到结果返回后由 apply guard 丢弃）；空闲
    /// 调用安全。
    public func cancel() {
        isPicking = false
        isRecognizing = false
        recognitionGeneration += 1
    }

    // MARK: - Private

    /// 识别完成应用：代令牌 guard——不匹配（cancel() 已递增）→ 迟到结果丢弃。
    /// 成功且 trimmed 为空 → 不复制不入册（A1）；成功非空 → copy 原始未 trim
    /// 文本 + history.add 原文（空白判定仅 trimmed）；抛错 → 日志 + 双 false
    /// （A1 不伪造）。所有路径最终双 false（关窗+识别中态复位）。
    private func apply(generation: Int, result: Result<String, Error>) {
        guard generation == recognitionGeneration else { return }
        switch result {
        case .failure(let error):
            Self.logger.error("recognition failed: \(String(describing: error), privacy: .public) (recognitionFailed)")
        case .success(let text):
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Self.logger.notice("recognition returned no text — no copy, no history (noText)")
            } else {
                copy(text)        // 原始未 trim 文本（空白判定仅 trimmed）
                history.add(text) // 原文入册（store 不做内容校验，设计 D2）
            }
        }
        isPicking = false
        isRecognizing = false
    }
}