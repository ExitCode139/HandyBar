import AppKit
import CoreGraphics
import ScreenCaptureKit
import os

/// ZoomIt 整屏捕获（T2，P4）：双路径逐字镜像 SCScreenCaptureEngine 先例
/// （ColorPicker/SCScreenCaptureEngine.swift:66–171），但**直接返回 CGImage**——
/// 无 CapturedRegion 中转（ZoomIt 只需图像本体，不消费像素缓冲；P4 钉值）。
///
/// **模块独立（P4 / 设计 §4）**：本文件自含双路径，不 import/复用 ColorPicker 捕获
/// 引擎（与 SCScreenCaptureEngine 的代码重复为模块独立代价，如实记录）；仅复用共享
/// util `OverlayCoordinates`（app target 共享地位，计划 §0.1-11——与 HotKeyRegistrar
/// 同等待遇，非跨模块依赖）。
///
/// ## 坐标与单位约定（与引擎先例同源）
/// - 捕获区域 = 整屏 CG frame（`OverlayCoordinates.cgFrame(of:)`，CG 全局点坐标，y 向下）；
/// - 回退路径像素尺寸 = 点 × backingScaleFactor 四舍五入；`showsCursor = false`（P4）；
/// - 同步桥 = DispatchSemaphore + **5s 超时**（先例 :48/:96）；nil/超时 →
///   Logger.error（category "ZoomIt"）如实返回 nil（A1：不伪造）。
enum ZoomItCapture {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "ZoomIt")

    /// 同步桥等待上限（秒）。超时 → 如实 nil（A1：不伪造像素），不无限阻塞调用线程。
    private static let timeoutSeconds = 5.0

    /// 捕获整屏（目标 = 光标所在屏；P4：双路径 + 整屏 CG frame + showsCursor = false）。
    static func captureScreen(_ screen: NSScreen) -> CGImage? {
        let rect = OverlayCoordinates.cgFrame(of: screen)
        if #available(macOS 15.2, *) {
            return captureViaRectAPI(rect: rect)
        } else {
            let scale = screen.backingScaleFactor
            let expectedPixelWidth = Int((Double(rect.width) * Double(scale)).rounded())
            let expectedPixelHeight = Int((Double(rect.height) * Double(scale)).rounded())
            let displayID = Self.displayID(of: screen)
            return captureViaFilterAPI(rect: rect, displayID: displayID,
                                       expectedPixelWidth: expectedPixelWidth,
                                       expectedPixelHeight: expectedPixelHeight)
        }
    }

    // MARK: - 主路径：macOS 15.2+ captureImage(in:)

    @available(macOS 15.2, *)
    private static func captureViaRectAPI(rect: CGRect) -> CGImage? {
        // rect 直接是 CG 全局点坐标（API 原生语义），零转换。
        var image: CGImage?
        var captureError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        SCScreenshotManager.captureImage(in: rect) { cgImage, error in
            image = cgImage
            captureError = error
            semaphore.signal()
        }
        // 同步桥：completion handler 由 SCK 内部队列回调（非调用方线程、不需要主线程），
        // 故调用线程 wait 信号量不死锁（引擎先例 :94–95 同款论证；调用方 = session 主线程）。
        guard semaphore.wait(timeout: .now() + Self.timeoutSeconds) == .success else {
            Self.logger.error("captureImage(in:) timed out after \(Self.timeoutSeconds)s at \(NSStringFromRect(rect))")
            return nil
        }
        guard let image else {
            Self.logger.error("captureImage(in:) failed at \(NSStringFromRect(rect)): \(captureError?.localizedDescription ?? "nil image, nil error")")
            return nil
        }
        return image
    }

    // MARK: - 回退路径：macOS 15.0/15.1（captureImage(in:) 为 15.2+）

    /// filter + sourceRect 回退（引擎先例全套）。坐标空间假设与引擎先例一致
    /// （sourceRect = CG 全局点坐标，headless 不可验证；仅对 15.0/15.1 机器生效，
    /// owner 机 15.8.3 走主路径）。
    private static func captureViaFilterAPI(rect: CGRect,
                                            displayID: CGDirectDisplayID?,
                                            expectedPixelWidth: Int,
                                            expectedPixelHeight: Int) -> CGImage? {
        // 1) SCShareableContent 异步拉取 → 同步桥：Task 在非隔离上下文创建 → 运行于
        //    并发执行器（不继承主线程 actor）；SCK 回调亦不在主线程，故 wait 不死锁。
        //    信号量提供 happens-before（引擎先例 :118–119 同款）。
        var content: SCShareableContent?
        var fetchError: Error?
        let fetchSemaphore = DispatchSemaphore(value: 0)
        Task {
            defer { fetchSemaphore.signal() }
            do { content = try await SCShareableContent.current } catch { fetchError = error }
        }
        guard fetchSemaphore.wait(timeout: .now() + Self.timeoutSeconds) == .success else {
            Self.logger.error("SCShareableContent fetch timed out after \(Self.timeoutSeconds)s")
            return nil
        }
        guard let content else {
            Self.logger.error("SCShareableContent fetch failed: \(fetchError?.localizedDescription ?? "nil")")
            return nil
        }
        guard let displayID else {
            Self.logger.error("captureViaFilterAPI: no CGDirectDisplayID for screen")
            return nil
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            Self.logger.error("captureViaFilterAPI: SCDisplay \(displayID) not found in shareable content")
            return nil
        }

        // 2) 整屏 filter + sourceRect（P4：sourceRect = 整屏 CG frame；像素 = 点 ×
        //    backingScaleFactor 四舍五入；showsCursor = false）。
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = expectedPixelWidth
        config.height = expectedPixelHeight
        config.showsCursor = false

        var image: CGImage?
        var captureError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { cgImage, error in
            image = cgImage
            captureError = error
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + Self.timeoutSeconds) == .success else {
            Self.logger.error("captureImage(contentFilter:) timed out after \(Self.timeoutSeconds)s")
            return nil
        }
        guard let image else {
            Self.logger.error("captureImage(contentFilter:) failed: \(captureError?.localizedDescription ?? "nil image, nil error")")
            return nil
        }
        return image
    }

    // MARK: - NSScreen 辅助

    /// NSScreen → CGDirectDisplayID（deviceDescription["NSScreenNumber"]，回退路径
    /// displayID 匹配用；引擎先例 :232–234 同款）。
    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}