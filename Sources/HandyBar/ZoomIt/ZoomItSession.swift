import AppKit
import Carbon
import Combine
import CoreGraphics
import os

/// ZoomIt 会话（T2，P14/P2/P5/P6）：app 生命周期持有者——⌥⇧Z 全局热键（Carbon
/// RegisterEventHotKey **第四实例**）+ 捕获/覆盖窗生命周期 + 剪贴板复制。
///
/// 无 @Published（先例 2：MouseUtilsSession/ColorPickerSession/PowerOCRSession 同形态）
/// ——纯接线/生命周期持有者；ObservableObject conformance 仅为满足 @StateObject（T3 接线）。
///
/// 热键失败降级（L2 / 先例 2 同款）：⌥⇧Z 被其他 app 占用 → install 返回 false，
/// registrar 已诚实日志（OSStatus）——session 不重复日志、不 alert；按钮路径不受
/// 影响、不 crash。
///
/// 文件落位（P14）：纯 app 层 glue 落模块目录自含（MouseUtils P11 偏差理由同款）。
@MainActor
final class ZoomItSession: ObservableObject {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "ZoomIt")

    // P2：⌥⇧Z——kVK_ANSI_Z = 0x06（MacOSX26.2 SDK Events.h:203）；signature
    // "HBZI" = 0x48425A49（H=0x48 B=0x42 Z=0x5A I=0x49，沿 "HBPK"/"HBOC"/"HBMS"
    // 构造先例）；id 4（1/2/3 已占用：ColorPicker ⌥⇧C / PowerOCR ⌥⇧O / MouseUtils ⌥⇧M）。
    private let hotKey = HotKeyRegistrar(keyCode: kVK_ANSI_Z, modifiers: optionKey | shiftKey,
                                         signature: 0x48425A49 /* "HBZI" */, id: 4)

    /// 当前展示的覆盖窗（nil = 未展示；P2 双守卫之一）。
    private var overlayWindow: ZoomItOverlayWindow?
    /// 捕获前隐藏的窗口（P5：捕获完成/失败后恢复）。
    private var hiddenWindows: [NSWindow] = []
    /// 捕获在途标志（P2 双守卫之二）。**isBusy 释放须覆盖全部路径**：捕获失败/无屏/
    /// TCC 拒绝/正常展示后——否则后续触发永久忽略（P2 钉值）。
    private var isBusy = false

    init() {
        // 先例 2 形态：weak self 防 session↔registrar 环（registrar 持 handler box 至
        // app 生命周期）+ assumeIsolated 诚实桥接（Carbon application event target 主
        // runloop 派发——主线程回调，非 Task hop）。install 返回 false 不处理——
        // registrar 已诚实日志（L2）。
        hotKey.install { [weak self] in
            MainActor.assumeIsolated {
                self?.startZoom()
            }
        }
    }

    // MARK: - 入口（按钮 + 热键同一路径——P14）

    /// 开始放大（P5 全套时序）：双守卫 → 光标屏 → TCC 预检 → 隐藏全部可见窗 →
    /// 一个 runloop turn → 捕获 → 建覆盖窗展示 → 恢复隐藏窗 → isBusy = false。
    func startZoom() {
        // P2 双守卫：覆盖层激活期间与捕获在途窗口期均不重启/不叠加（重复触发 = 忽略）。
        guard !isBusy, overlayWindow == nil else { return }
        isBusy = true

        // 光标所在屏（先例 12 first-match 链；兜底链 main → 首屏）。
        let cursor = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(cursor, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first else {
            // 无屏（运行中 Mac 必有——诚实兜底）：isBusy 释放覆盖全路径（P2）。
            Self.logger.error("startZoom: no screens available")
            isBusy = false
            return
        }

        // TCC 预检（P6）：未授权 → 日志 + isBusy 释放 + return（**覆盖层不出现**，
        // 无空白层；授权后二次触发）。
        guard Self.ensureScreenCapturePermission() else {
            isBusy = false
            return
        }

        // 隐藏全部可见窗（P5：含已开模块窗/MenuBarExtra 面板/Settings——自捕获排除
        // 唯一路径，先例 7/8：sharingType=.none 不被 SCScreenshotManager 尊重）。
        hiddenWindows = NSApp.windows.filter { $0.isVisible }
        for window in hiddenWindows {
            window.orderOut(nil)
        }

        // 一个 runloop turn（先例 8：给 WindowServer 应用排序的机会——**无硬保证**，
        // 如实记录的已知限制，owner GUI 验收项）。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let image = ZoomItCapture.captureScreen(screen)
            guard let image else {
                // 捕获失败（nil/超时）：恢复隐藏窗 + 日志 + isBusy 释放（覆盖层不出现
                // ——P6 同失败路径）。
                Self.logger.error("startZoom: capture failed — overlay not shown, restoring hidden windows")
                self.restoreHiddenWindows()
                self.isBusy = false
                return
            }
            self.showOverlay(image: image, screen: screen, cursorAppKitGlobal: cursor)
            // 恢复隐藏窗（P5：覆盖窗 .screenSaver 级盖在恢复窗口之上）。
            self.restoreHiddenWindows()
            self.isBusy = false
        }
    }

    /// TCC 预检（P6）：preflight 只检查不注册——request 触发系统登记/提示（HandyBarApp
    /// :375–381 先例）；request 返回 true（期间已授权竞态）→ 继续；false → 日志 +
    /// 调用方释放 isBusy + return（覆盖层不出现）。
    private static func ensureScreenCapturePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }
        if CGRequestScreenCaptureAccess() {
            return true
        }
        Self.logger.error("startZoom: screen-recording permission not granted — overlay not shown; grant permission then trigger again")
        return false
    }

    // MARK: - 覆盖窗生命周期

    /// 建覆盖窗并展示（P7 配置全套镜像先例 6；**单窗** = 仅光标所在屏——非目标屏
    /// 完全可交互）。展示序：orderFrontRegardless → makeKeyAndOrderFront →
    /// makeFirstResponder（先例 6/8）；**不 NSApp.activate**（非激活面板收 keyDown
    /// 不依赖 app 激活——先例 6 定案注释）。
    private func showOverlay(image: CGImage, screen: NSScreen, cursorAppKitGlobal: NSPoint) {
        let window = ZoomItOverlayWindow(contentRect: screen.frame,
                                         styleMask: [.borderless, .nonactivatingPanel],
                                         backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        // 覆盖层必须收鼠标（缩放/平移/标注交互）——视图消费全部鼠标事件。
        window.ignoresMouseEvents = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle,
                                     .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        // sharingType **不设**（保持 .readOnly——先例 7：macOS 15.x SCScreenshotManager
        // 不尊重 .none；自捕获排除走 startZoom 捕前隐藏/捕后恢复，P5）。
        // 注入闭包 weak self（先例 9 契约：session → window → view → 闭包不得成环）。
        let view = ZoomItOverlayView(
            image: image,
            screen: screen,
            cursorAppKitGlobal: cursorAppKitGlobal,
            onDismiss: { [weak self] in
                self?.dismiss()
            },
            onCopy: { [weak self] nsImage in
                self?.copyToPasteboard(nsImage)
            })
        window.contentView = view
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        overlayWindow = window
    }

    /// 退场（Esc → 视图 onDismiss）。**幂等**（先例 9）：先摘 contentView（释视图——
    /// 视图持注入闭包，防环）→ orderOut → close → 置 nil。
    func dismiss() {
        guard let window = overlayWindow else { return }
        window.contentView = nil
        window.orderOut(nil)
        window.close()
        overlayWindow = nil
    }

    /// 恢复隐藏窗（P5：orderFrontRegardless——先例 8 :414）。
    private func restoreHiddenWindows() {
        for window in hiddenWindows {
            window.orderFrontRegardless()
        }
        hiddenWindows = []
    }

    // MARK: - 剪贴板（P11 单一写入路径）

    /// 复制到剪贴板（先例 11 式单一写入路径）：clearContents + writeObjects。
    func copyToPasteboard(_ image: NSImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }
}