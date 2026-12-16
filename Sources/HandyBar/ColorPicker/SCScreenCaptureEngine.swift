import Foundation
import CoreGraphics
import AppKit
import ScreenCaptureKit
import HandyBarKit
import os

/// 真捕获引擎（Task 5，app target）：ScreenCaptureKit 一次性区域截图 → 行主序 RGBA。
///
/// ## SDK 核实记录（Step 1，仿 IOPMAwakeEngine 先例——头文件为准，非草图为准）
/// 类真名是 **`SCScreenshotManager`**（`ScreenCaptureKit.framework/Headers/SCScreenshotManager.h`；
/// brief 草图所称 "SCScreenshot" 并不存在此类）。核实到的真签名：
/// - `+ captureImageInRect:completionHandler:` → Swift `SCScreenshotManager.captureImage(in: CGRect,
///   completionHandler: (CGImage?, Error?) -> Void)`——**API_AVAILABLE(macos(15.2))**；
///   rect = "the rect for the region in points on the screen space … display agnostic and supports
///   multiple displays"（CG 全局 display space，y 向下，点单位）。
/// - `+ captureImageWithFilter:configuration:completionHandler:` → Swift
///   `SCScreenshotManager.captureImage(contentFilter: SCContentFilter, configuration: SCStreamConfiguration,
///   completionHandler: (CGImage?, Error?) -> Void)`——**macOS 14.0+**；SDR 返回 BGRA CGImage。
/// - `SCContentFilter(display: SCDisplay, excludingWindows: [SCWindow])`（SCStream.h，12.3+）。
/// - `SCDisplay.displayID: CGDirectDisplayID` / `.frame: CGRect`（SCShareableContent.h，CG 全局 y 向下）。
/// - `SCShareableContent.current`——Swift 导入为 **async 静态属性**（`try await SCShareableContent.current`，
///   NS_SWIFT_ASYNC_NAME(getter:current())；probe 证实非方法调用）。
/// - `SCStreamConfiguration.sourceRect: CGRect`（"points in the display's logical coordinate system"）、
///   `.width/.height`（size_t → Swift Int，像素）、`.showsCursor: Bool`（SCStream.h）。
/// - `CGPreflightScreenCaptureAccess() -> Bool`（CoreGraphics/CGWindow.h，10.15+）。
///
/// ## 与草图的偏差（如实记录）
/// 部署目标 15.0（T1），而区域截图便捷 API `captureImage(in:)` 实为 **15.2+**——故主路径加
/// `if #available(macOS 15.2, *)` 守卫；15.0/15.1 走 filter+sourceRect 回退路径（14.0+ 全版本可用）。
/// owner 机 = macOS 15.8.3（sw_vers 2026-12-16 核实）→ 主路径生效；回退路径的 sourceRect 坐标空间
/// 假设无法 headless 验证（见 captureViaFilterAPI 注释），仅对 15.0/15.1 机器生效。
///
/// ## 坐标与单位约定（单一权威——T6 覆盖窗必须一致）
/// - `captureRect(x:y:width:height:)`：**CG 全局 display 坐标，点（points），y 向下**，
///   原点 = 主显示器左上角（协议注释「屏幕坐标（CG，y 向下）」= CG 原生单位 = 点）。
/// - `screen` = `NSScreen.screens` 索引（0 起，进程内顺序）——用于 backing scale（点→像素）
///   与回退路径的 SCDisplay 匹配（displayID）。T6 覆盖窗按同一 `NSScreen.screens` 顺序逐屏建窗。
/// - 输出 `CapturedRegion`：`width/height` = **像素**（输入点 × backingScaleFactor，四舍五入）；
///   `pixels` = 行主序 RGBA，y 向下（缓冲第 0 行 = 区域顶行，CG 语义直通，无翻转）；
///   `originX/originY` = 传入的 rect 原点原样保留（Task 5 brief：「originX/originY = the rect origin」，
///   即 CG 全局点坐标）。注：Kit 类型注释写「CG 像素坐标」，但协议输入是 CG 点——引擎保留调用方
///   坐标系、像素尺寸体现在 width/height；下游 `pixel(x:y:)` 为区域局部索引，不受此解释影响。
final class SCScreenCaptureEngine: ColorCaptureEngine {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "ColorPicker")

    /// 同步桥等待上限（秒）。超时 → 如实 nil（A1：不伪造像素），不无限阻塞主线程。
    private static let timeoutSeconds = 5.0

    var isAuthorized: Bool { CGPreflightScreenCaptureAccess() }

    func captureRect(x: Int, y: Int, width: Int, height: Int, screen: Int) -> CapturedRegion? {
        guard width > 0, height > 0 else {
            Self.logger.error("captureRect: non-positive size \(width)x\(height)")
            return nil
        }
        let screens = NSScreen.screens
        guard screens.indices.contains(screen) else {
            Self.logger.error("captureRect: screen index \(screen) out of range (count \(screens.count))")
            return nil
        }
        let scale = screens[screen].backingScaleFactor
        let expectedPixelWidth = Int((Double(width) * Double(scale)).rounded())
        let expectedPixelHeight = Int((Double(height) * Double(scale)).rounded())

        if #available(macOS 15.2, *) {
            return captureViaRectAPI(x: x, y: y, width: width, height: height,
                                     expectedPixelWidth: expectedPixelWidth,
                                     expectedPixelHeight: expectedPixelHeight)
        } else {
            let displayID = Self.displayID(of: screens[screen])
            return captureViaFilterAPI(x: x, y: y, width: width, height: height,
                                       displayID: displayID,
                                       expectedPixelWidth: expectedPixelWidth,
                                       expectedPixelHeight: expectedPixelHeight)
        }
    }

    // MARK: - 主路径：macOS 15.2+ captureImage(in:)

    @available(macOS 15.2, *)
    private func captureViaRectAPI(x: Int, y: Int, width: Int, height: Int,
                                   expectedPixelWidth: Int, expectedPixelHeight: Int) -> CapturedRegion? {
        // rect 直接是 CG 全局点坐标（API 原生语义），零转换。
        let rect = CGRect(x: x, y: y, width: width, height: height)
        var image: CGImage?
        var captureError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        SCScreenshotManager.captureImage(in: rect) { cgImage, error in
            image = cgImage
            captureError = error
            semaphore.signal()
        }
        // 同步桥（协议是同步 `-> CapturedRegion?`）：completion handler 由 SCK 内部队列回调
        // （非调用方线程、不需要主线程），故调用线程 wait 信号量不死锁。
        guard semaphore.wait(timeout: .now() + Self.timeoutSeconds) == .success else {
            Self.logger.error("captureImage(in:) timed out after \(Self.timeoutSeconds)s at \(NSStringFromRect(rect))")
            return nil
        }
        guard let image else {
            Self.logger.error("captureImage(in:) failed at \(NSStringFromRect(rect)): \(captureError?.localizedDescription ?? "nil image, nil error")")
            return nil
        }
        return makeRegion(from: image, originX: x, originY: y,
                          expectedPixelWidth: expectedPixelWidth,
                          expectedPixelHeight: expectedPixelHeight)
    }

    // MARK: - 回退路径：macOS 15.0/15.1（captureImage(in:) 为 15.2+）

    /// filter + sourceRect 回退。**坐标空间假设（记录，headless 不可验证）**：
    /// sourceRect 文档为 "points in the display's logical coordinate system"——本实现按
    /// CG 全局点坐标传入（与 SCDisplay.frame 同空间）。若 15.0/15.1 机器上该假设不成立，
    /// 尺寸校验会告警/截出错误区域——owner 机 15.8.3 不走此路径。
    private func captureViaFilterAPI(x: Int, y: Int, width: Int, height: Int,
                                     displayID: CGDirectDisplayID?,
                                     expectedPixelWidth: Int, expectedPixelHeight: Int) -> CapturedRegion? {
        // 1) SCShareableContent 异步拉取 → 同步桥：Task 在非隔离上下文创建 → 运行于并发执行器
        //    （不继承主线程 actor）；SCK 回调亦不在主线程，故 wait 不死锁。信号量提供 happens-before。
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

        // 2) 整屏 filter + sourceRect 子区域；输出像素尺寸显式钉死（点 × scale）。
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: x, y: y, width: width, height: height)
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
        return makeRegion(from: image, originX: x, originY: y,
                          expectedPixelWidth: expectedPixelWidth,
                          expectedPixelHeight: expectedPixelHeight)
    }

    // MARK: - 像素提取与不变量守卫

    /// CGImage → CapturedRegion。**绑定不变量守卫（Task 2 结转，binding）**：
    /// 构造前必检 `pixels.count == width * height`——畸形缓冲绝不外泄（否则下游
    /// `pixel(x:y:)` 会 trap）。任何一环失败 → nil + 如实日志（A1：不伪造像素）。
    private func makeRegion(from image: CGImage, originX: Int, originY: Int,
                            expectedPixelWidth: Int, expectedPixelHeight: Int) -> CapturedRegion? {
        guard let pixels = Self.rgbaBuffer(from: image) else { return nil }
        guard pixels.count == image.width * image.height else {
            Self.logger.error("capture produced malformed buffer: \(pixels.count) pixels for \(image.width)x\(image.height) — refusing to leak")
            return nil
        }
        if image.width != expectedPixelWidth || image.height != expectedPixelHeight {
            // 尺寸与「点 × scale」预期不符（scale 假设偏差？）——如实告警，用实际尺寸构造
            // （不变量仍成立）；loupe/点击派生用 region 实际尺寸，不 trap。
            Self.logger.warning("captured \(image.width)x\(image.height) != expected \(expectedPixelWidth)x\(expectedPixelHeight) — using actual dims")
        }
        return CapturedRegion(pixels: pixels, width: image.width, height: image.height,
                              originX: originX, originY: originY)
    }

    /// CGImage → 行主序 RGBA（第 0 行 = 图像顶行，CG y 向下语义直通，无翻转）。
    /// 色彩管理（设计 §7.5 原始值裁决）：context 用图像自身 colorSpace（缺省 sRGB 兜底）→
    /// 绘制为直通拷贝，无色转换；SDR 截图为 BGRA，经 context 归一为 RGBA 字节序
    /// （premultipliedLast = 内存 R,G,B,A；屏幕内容不透明 alpha=255，premultiplied == 非 premultiplied）。
    private static func rgbaBuffer(from image: CGImage) -> [RGBA]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            logger.error("rgbaBuffer: zero-sized image \(width)x\(height)")
            return nil
        }
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard let colorSpace else {
            logger.error("rgbaBuffer: no usable color space")
            return nil
        }
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            logger.error("rgbaBuffer: CGContext creation failed (\(width)x\(height))")
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else {
            logger.error("rgbaBuffer: context data unavailable")
            return nil
        }
        let buffer = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        return (0 ..< width * height).map { i in
            RGBA(r: buffer[i * 4], g: buffer[i * 4 + 1],
                 b: buffer[i * 4 + 2], a: buffer[i * 4 + 3])
        }
    }

    // MARK: - NSScreen 辅助

    /// NSScreen → CGDirectDisplayID（deviceDescription["NSScreenNumber"]，回退路径 displayID 匹配用）。
    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}