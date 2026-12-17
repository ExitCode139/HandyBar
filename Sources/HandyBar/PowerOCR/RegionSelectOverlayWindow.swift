import AppKit
import CoreGraphics
import HandyBarKit
import os

// MARK: - 自捕获排除 SDK 核实记录（D2 强制第一步，Step 1）
//
// 问题（builder check Q2，正确性而非视觉调优）：覆盖窗自身的选区矩形渲染**绝不能进入
// 它触发的捕获**——naive「所见即所捕」会把边框像素喂给 Vision，OCR 输入被静默降级。
//
// **核实过程（MacOSX 26.2 SDK 头文件 + Apple 官方文档/DTS，2026-12-17）**：
// 1. NSWindow.h:520-522（AppKit 26.2 SDK）：sharingType 默认 `.readOnly`——「其他进程
//    可读窗口内容（eg. for window capture）」；`.none`——「content cannot be captured…
//    should be used with caution」。
// 2. Apple 开发者文档 NSWindow.SharingType.none：「**A legacy constant that macOS no
//    longer uses**… **Don't use this value to hide or omit content from being captured.**」
// 3. Apple DTS（developer.apple.com/forums/thread/792152，2025-07，macOS 15.4+）：
//    实证报告 sharingType=.none 的窗口**仍被 ScreenCaptureKit 捕获**；DTS 答复：
//    「At this time there are no public APIs for preventing screen capture.」
//
// **结论**：owner 机 macOS 15.8.3（正处受影响区间）上 `SCScreenshotManager` **不尊重**
// `sharingType = .none` → 主路径①不采纳（设了也无排除效果，且 Apple 明示勿用于捕获隐藏、
// 另有系统服务副作用）。采纳**回退路径③：捕前隐藏/捕后恢复**——接线在
// `RegionSelectOverlayController.submitRegion`（orderOut → 一个 runloop turn →
// submit（同步捕获，窗口隐藏 → 干净屏幕）→ 恢复）。
// 路径② `SCContentFilter.excludingWindows` **排除**：需改捕获引擎 = 违反 approach A 裁决。
//
// **如实记录的已知限制**：orderOut 后仅等一个 runloop turn，对 WindowServer 已应用
// 排序**无硬保证**（无公开 API 可等待排序事务落地；实践上截图类工具同模式可用）。
// → owner GUI 实证项（T6）：框选含文字区域，验证识别文本不含选区边框伪影。
// 若实证不达标，升级手段：加大等待/多次 runloop yield（不改捕获引擎的前提下）。

// MARK: - 覆盖窗

/// 每屏一个的透明覆盖窗：borderless、`.screenSaver` 级、**非激活面板**——
/// **全套镜像 PickerOverlayWindow**（owner 验收四轮定案形态，理由见彼处类注释）。
///
/// 与 ColorPicker 覆盖窗的差异（Task 5 brief）：
/// - `sharingType` **不设**（保持默认 `.readOnly`）——SDK 核实结论见文件头记录：
///   macOS 15.x SCScreenshotManager 不尊重 `.none`，自捕获排除走捕前隐藏/捕后恢复。
/// - 无 loupe/取色语义——视图为拖拽框选（RegionSelectOverlayView）。
final class RegionSelectOverlayWindow: NSPanel {
    /// borderless 窗默认不可成 key——放开（非激活面板收 keyDown/ESC 需要 key 态）；
    /// 但绝不做 main 窗（NSPanel 默认亦不可 main）。
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// **必须 false**：NSPanel 默认 app 失活即隐藏；本面板所属 app 恒非激活
    /// （非激活面板的存在意义），默认值会让 WindowServer 把面板丢掉/二次唤出即
    /// 消失（iTerm2 OpenQuicklyWindow 同坑注释；PickerOverlayWindow 先例）。
    override var hidesOnDeactivate: Bool {
        get { false }
        set { super.hidesOnDeactivate = newValue }
    }
}

// MARK: - 覆盖视图（拖拽框选）

/// 覆盖内容视图：接收鼠标/键盘事件；拖拽框选 + 识别中提示。**无 loupe/hex**——
/// 比取色覆盖窗简（Task 5 brief）。解耦（沿 PickerOverlayView 边界）：只经注入闭包
/// 与外界通信——
/// - `onSubmit`：有效拖拽抬起 → 提交区域 → controller.submitRegion（hide/capture/restore）；
/// - `requestCancel`：右键/ESC → 取消 + 销毁全部覆盖窗（controller 注入的包装：
///   onCancel + dismiss）。
/// T6 注意：注入闭包**不得强捕获 RegionSelectOverlayController**（controller→window→
/// view→闭包 会成环；沿 ColorPicker T5 契约先例）。
final class RegionSelectOverlayView: NSView {
    /// 最小拖拽阈值（钉值 8pt，设计 D1.5「视为误触」）：任一维低于 → 重置回 idle
    /// （不识别不退出）。builder 记录：按点域判定（整数化前），两维都须 >= 8pt。
    static let minSubmitPoints: CGFloat = 8
    /// 「识别中…」提示延迟（钉值 0.3s，owner 拍板 B 的延迟语义）：mouseUp 后延迟
    /// 才画，避免快识别一闪。
    static let recognizingLabelDelay: TimeInterval = 0.3

    private let screenIndex: Int
    private let onSubmit: (Int, Int, Int, Int, Int) -> Void
    private let requestCancel: () -> Void

    // 拖拽状态（idle → dragging → submitted；submitted 后鼠标事件消费/右键取消）。
    private var dragStart: NSPoint?
    private var dragEnd: NSPoint?
    /// submitted 态冻结的选区矩形（视图坐标，y 向上）——识别中保持绘制。
    private var frozenSelectionRect: NSRect?
    private var isSubmitted = false
    /// 识别中提示可见性（0.3s 延迟后置 true）。
    private var showRecognizingLabel = false

    init(screenIndex: Int,
         onSubmit: @escaping (Int, Int, Int, Int, Int) -> Void,
         requestCancel: @escaping () -> Void) {
        self.screenIndex = screenIndex
        self.onSubmit = onSubmit
        self.requestCancel = requestCancel
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used — RegionSelectOverlayView is code-constructed")
    }

    override var acceptsFirstResponder: Bool { true }

    /// 终审 I1 先例（PickerOverlayView）：后台冷启动热键 → 首次点击用于激活 app；
    /// 返回 true 使首击直接开始框选（激活点击不被吞）。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: 事件

    override func mouseDown(with event: NSEvent) {
        switch event.buttonNumber {
        case 0:  // 左键：开始拖拽框选；识别中态 → 消费（no-op，brief「鼠标事件忽略」）
            guard !isSubmitted else { return }
            let point = convert(event.locationInWindow, from: nil)
            dragStart = point
            dragEnd = point
            needsDisplay = true
        case 1:  // 右键：取消 + 销毁全部覆盖窗（识别中态同样走取消——brief「右键同走取消」）
            requestCancel()
        default:
            break  // 中键等：忽略（覆盖层全收鼠标是本模块职责——沿 ColorPicker D1）
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isSubmitted else { return }  // 识别中态：拖拽事件消费
        dragEnd = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !isSubmitted, let start = dragStart else { return }
        let end = convert(event.locationInWindow, from: nil)
        // 坐标链单点集中（静态函数）：视图两点 → CG 全局矩形 → 阈值 → 钳制起点屏 → 整数化。
        guard let region = Self.submittedRegion(startView: start, endView: end,
                                                screenIndex: screenIndex,
                                                windowFrame: window?.frame) else {
            // 低于阈值/无效 → 重置回 idle（不识别不退出——设计 D1.5「视为误触」）。
            dragStart = nil
            dragEnd = nil
            needsDisplay = true
            return
        }
        isSubmitted = true
        frozenSelectionRect = Self.normalizedViewRect(start, end)
        scheduleRecognizingLabel()
        needsDisplay = true
        // 提交 → controller.submitRegion：hide →（一个 runloop turn）→ onSubmit →
        // 同步捕获（窗口隐藏，干净屏幕）→ 恢复（识别中态：选区矩形保持绘制）。
        onSubmit(region.x, region.y, region.width, region.height, screenIndex)
    }

    override func keyDown(with event: NSEvent) {
        // kVK_Escape = 53（Carbon Events.h:270，0x35）——避免为此 import Carbon，钉字面值
        //（沿 PickerOverlayView 先例；T1 已核实 kVK_ANSI_O=0x1F 同出处）。
        guard event.keyCode == 53 else {
            super.keyDown(with: event)
            return
        }
        requestCancel()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)  // 系统准星光标（设计 D1.2）
    }

    // MARK: 提交计算

    /// 「识别中…」延迟提示：mouseUp 起 0.3s 后才画（避免快识别一闪——owner 拍板 B）。
    /// 窗口隐藏期间（捕前隐藏）触发 → 标志置位，恢复后立即可见（语义自洽）。
    /// view 随 dismiss 销毁 → weak self 天然安全，无需显式取消。
    private func scheduleRecognizingLabel() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.recognizingLabelDelay) { [weak self] in
            guard let self else { return }
            self.showRecognizingLabel = true
            self.needsDisplay = true
        }
    }

    /// mouseUp 单点计算（坐标链唯一出处，镜像 PickerOverlayView.cgGlobal 换算链）：
    /// 视图点 →（window.frame）→ AppKit 全局 → `OverlayCoordinates.cgPoint`（复用零改动）
    /// → 归一化（CG y 向下）→ 阈值判定（8pt 钉值，点域）→ 钳制**起点所在屏幕** CG frame
    /// （跨屏只取起点屏——设计 D1.7/§7.1；起点 = mouseDown 所在视图 = 本视图屏）
    /// → Int 取整（沿 ColorPicker performCapture 先例：origin .rounded()）。
    /// 返回 nil = 低于阈值/无效 → 调用方重置回 idle（不识别不退出）。
    static func submittedRegion(startView: NSPoint, endView: NSPoint,
                                screenIndex: Int, windowFrame: NSRect?)
    -> (x: Int, y: Int, width: Int, height: Int)? {
        let screens = NSScreen.screens
        guard screens.indices.contains(screenIndex), let windowFrame else { return nil }
        let frame = OverlayCoordinates.cgFrame(of: screens[screenIndex])
        // 1) 视图两点 → CG 全局点（唯一换算链；windowFrame 缺失 → 无效）。
        guard let p1 = cgGlobal(of: startView, windowFrame: windowFrame),
              let p2 = cgGlobal(of: endView, windowFrame: windowFrame) else { return nil }
        // 2) 归一化（CG y 向下）：minY = 顶边。
        let minX = min(p1.x, p2.x)
        let maxX = max(p1.x, p2.x)
        let minY = min(p1.y, p2.y)
        let maxY = max(p1.y, p2.y)
        // 3) 钳制起点屏 CG frame（拖拽可越出窗口 bounds → 全局点可出屏，钳回）。
        let clampedMinX = max(minX, frame.minX)
        let clampedMinY = max(minY, frame.minY)
        let clampedMaxX = min(maxX, frame.maxX)
        let clampedMaxY = min(maxY, frame.maxY)
        // 4) 阈值（钉值 8pt，点域；整数化前判定）：任一维低于 → 误触。
        guard clampedMaxX - clampedMinX >= minSubmitPoints,
              clampedMaxY - clampedMinY >= minSubmitPoints else { return nil }
        // 5) 整数化（沿 performCapture 先例 .rounded()；亚点精度对 OCR 无意义）。
        let x = Int(clampedMinX.rounded())
        let y = Int(clampedMinY.rounded())
        let width = Int(clampedMaxX.rounded()) - x
        let height = Int(clampedMaxY.rounded()) - y
        guard width > 0, height > 0 else { return nil }  // 防御（阈值后理论上不达）
        return (x, y, width, height)
    }

    /// 视图坐标归一化矩形（绘制用，y 向上坐标系——NSBezierPath 直接消费）。
    static func normalizedViewRect(_ a: NSPoint, _ b: NSPoint) -> NSRect {
        NSRect(x: min(a.x, b.x), y: min(a.y, b.y),
               width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// 视图局部点 → CG 全局点（唯一换算链，镜像 PickerOverlayView.cgGlobal）。
    private static func cgGlobal(of viewPoint: NSPoint, windowFrame: NSRect?) -> NSPoint? {
        guard let windowFrame else { return nil }
        let appKitGlobal = NSPoint(x: windowFrame.minX + viewPoint.x,
                                   y: windowFrame.minY + viewPoint.y)
        return OverlayCoordinates.cgPoint(fromAppKitGlobal: appKitGlobal)
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        // 背景全透明（无变暗层——镜像 ColorPicker；选区反馈 = 边框描边）。
        let rect: NSRect?
        if isSubmitted {
            rect = frozenSelectionRect
        } else if let start = dragStart, let end = dragEnd {
            rect = Self.normalizedViewRect(start, end)
        } else {
            rect = nil
        }
        guard let rect else { return }
        drawSelectionBorder(rect)
        if isSubmitted && showRecognizingLabel {
            drawRecognizingLabel(centeredOn: rect)
        }
    }

    /// 选区边框：双描边（黑 2.5pt 底 + 白 1pt 面，沿 drawTargetMarker 先例）——
    /// 深浅内容上均可见。内部透明（无填充——最小化任何进入捕获的渲染；捕前隐藏
    /// 为正确性机制，此为视觉层）。
    private func drawSelectionBorder(_ rect: NSRect) {
        let border = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        NSColor.black.setStroke()
        border.lineWidth = 2.5
        border.stroke()
        NSColor.white.setStroke()
        border.lineWidth = 1
        border.stroke()
    }

    /// 「识别中…」提示（drawLabel 模式镜像）：选区矩形中心，钳回视图 bounds。
    private func drawRecognizingLabel(centeredOn rect: NSRect) {
        // 键 powerocr.recognizing 由 T6 添加（计划裁决：中间态可接受——键缺失时
        // 运行期显示键名，沿 colorpicker.mode.hint 先例）。
        let text = NSLocalizedString(
            "powerocr.recognizing",
            comment: "Recognizing label shown over the selection while OCR runs; delayed 0.3s to avoid flicker on fast recognition."
        )
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let width = textSize.width + 24
        let height: CGFloat = 28
        var x = rect.midX - width / 2
        var y = rect.midY - height / 2
        x = min(max(x, bounds.minX + 4), bounds.maxX - width - 4)
        y = min(max(y, bounds.minY + 4), bounds.maxY - height - 4)
        drawLabel(text, in: NSRect(x: x, y: y, width: width, height: height),
                  fontSize: 13, weight: .regular)
    }

    /// 标签绘制（镜像 PickerOverlayView.drawLabel：黑 0.72 圆角底 + 白 monospaced 居中）。
    private func drawLabel(_ text: String, in rect: NSRect, fontSize: CGFloat, weight: NSFont.Weight) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.72).setFill()
        path.fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: NSColor.white,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let size = attributed.size()
        attributed.draw(at: NSPoint(x: rect.midX - size.width / 2,
                                    y: rect.midY - size.height / 2))
    }
}

// MARK: - 覆盖层生命周期控制器

/// 每屏一个透明覆盖窗的 show/dismiss 生命周期 + **自捕获排除接线**（Task 5）。
///
/// 镜像 PickerOverlayController（owner 验收四轮定案形态）：show() 幂等 + 逐屏建窗 +
/// 光标所在面板 makeKeyAndOrderFront + firstResponder 重申 + **不 NSApp.activate** +
/// ESC 双 monitor；dismiss() 幂等 + 摘 monitor + 释放视图。无 seedInitialCapture（无 loupe）。
///
/// **与 ColorPicker 的关键差异——submitRegion（自捕获排除回退路径③）**：捕获发生在
/// OCRPickerController.submit()（同步、主线程），此刻覆盖窗仍可见——选区边框会进入
/// 捕获（D2 正确性问题）。sharingType=.none 主路径经 SDK 核实不成立（见文件头记录）
/// → 本控制器在 onSubmit 前后 hide/restore：orderOut 全部窗口 → 一个 runloop turn →
/// onSubmit（→ 同步捕获，窗口隐藏 → 干净屏幕）→ 恢复（识别中态）。
///
/// T6 接线契约（记录，沿 ColorPicker 先例）：
/// - `requestPicking() == .entering` → `show()`；
/// - `onSubmit` → `MainActor.assumeIsolated { ocrController.submit(x:y:width:height:screen:) }`
///   （AppKit 事件/主线程回调，诚实桥接——沿 ColorPickerSession onPick 先例）；
/// - `onCancel` → `ocrController.cancel()`（覆盖窗自行 dismiss，见下）；
/// - 左键提交路径的销毁由 T6 观察 isPicking 驱动（识别完即走，isRecognizing 期间
///   isPicking 保持 true → 窗口维持识别中态；识别结束双 false → dismiss）；
/// - 右键/ESC 路径：视图调 `onCancel` 后**自行 dismiss 全部窗口**；
/// - 注入闭包不得强捕获本 controller（见 RegionSelectOverlayView 注释）。
final class RegionSelectOverlayController {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "PowerOCR")

    private let onSubmit: (Int, Int, Int, Int, Int) -> Void
    private let onCancel: () -> Void
    private var windows: [RegionSelectOverlayWindow] = []
    private var isShowing = false
    // ESC 双 monitor 句柄（dismiss 必摘——系统持有至 removeMonitor）。
    private var escLocalMonitor: Any?
    private var escGlobalMonitor: Any?

    init(onSubmit: @escaping (Int, Int, Int, Int, Int) -> Void,
         onCancel: @escaping () -> Void) {
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

    /// 全部屏幕展示覆盖窗。**非激活面板（owner 验收四轮定案）**：NSPanel +
    /// `.nonactivatingPanel`——展示后把光标所在面板 makeKeyAndOrderFront（置 key 但
    /// **不激活 app**）。ESC 由面板 key 态下的视图 keyDown 处理，不依赖 app 激活。
    func show() {
        guard !isShowing else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            Self.logger.error("show: no screens available")
            return
        }
        // 窗口按 NSScreen.screens 顺序逐屏建——与引擎 captureRect 的 screen 索引约定一致
        // （SCScreenCaptureEngine 坐标约定节；视图 screenIndex 同源）。
        windows = screens.indices.map { index in
            let screen = screens[index]
            let window = RegionSelectOverlayWindow(contentRect: screen.frame,
                                                   styleMask: [.borderless, .nonactivatingPanel],
                                                   backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            // 覆盖层必须收鼠标（框选交互）——视图消费全部鼠标事件。
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle,
                                         .fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            // sharingType **不设**（保持 .readOnly）——SDK 核实：macOS 15.x
            // SCScreenshotManager 不尊重 .none（文件头记录）；自捕获排除走 submitRegion
            // 捕前隐藏/捕后恢复。设 .none 无排除效果且有系统服务副作用（Apple 文档明示）。
            // acceptsMouseMovedEvents 不设（loupe 专属需求，本视图无 mouseMoved 处理）。
            let view = RegionSelectOverlayView(
                screenIndex: index,
                onSubmit: { [weak self] x, y, width, height, screen in
                    self?.submitRegion(x: x, y: y, width: width, height: height, screen: screen)
                },
                requestCancel: { [weak self] in
                    self?.onCancel()
                    self?.dismiss()
                })
            window.contentView = view
            window.makeFirstResponder(view)
            window.orderFrontRegardless()
            return window
        }
        isShowing = true
        // ESC 投递（owner 验收四轮定案）：**非激活面板，不激活 app**——makeKeyAndOrderFront
        // 把光标所在屏的面板置 key（置 key 但不激活 app）；其余屏面板保持展示。
        let cursor = NSEvent.mouseLocation  // AppKit 全局（与 window.frame 同空间）
        let target = windows.first { $0.frame.contains(cursor) } ?? windows.last
        target?.makeKeyAndOrderFront(nil)
        // firstResponder 重申（iTerm2 OpenQuickly 同序：makeKeyAndOrderFront →
        // makeFirstResponder）：确保 keyDown 落到视图（视图持 keyDown ESC 处理）。
        if let target, let view = target.contentView {
            target.makeFirstResponder(view)
        }
        installEscMonitors()
    }

    /// 提交区域（自捕获排除回退路径③接线——文件头 SDK 核实记录）：
    /// ① orderOut 全部窗口（选区边框不再上屏）→ ② 一个 runloop turn（给 WindowServer
    /// 应用排序的机会——无硬保证，owner GUI 实证项）→ ③ onSubmit（→ OCRPickerController
    /// .submit → 同步捕获，窗口隐藏 → 干净屏幕）→ ④ 恢复（识别中态：选区矩形保持绘制；
    /// 会话已结束则 windows 已清 → no-op）。
    /// 隐藏期间 ESC/取消（dismiss 已清 windows + isShowing=false）→ ② 的 guard 拦截，
    /// 本次提交放弃（不捕获——取消语义诚实）。
    private func submitRegion(x: Int, y: Int, width: Int, height: Int, screen: Int) {
        guard isShowing else { return }
        for window in windows {
            window.orderOut(nil)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isShowing else { return }
            self.onSubmit(x, y, width, height, screen)
            // 提交期间会话已结束（捕获失败 → isPicking=false → T6 观察 → dismiss）→
            // 不恢复（windows 已清，恢复无意义且会复现应关闭的窗口）。
            guard self.isShowing else { return }
            for window in self.windows {
                window.orderFrontRegardless()
            }
            // 光标所在面板重申 key + firstResponder（镜像 show()——恢复视图 keyDown
            // 双保险路径；非激活面板，置 key 不激活 app）。
            let cursor = NSEvent.mouseLocation
            let target = self.windows.first { $0.frame.contains(cursor) } ?? self.windows.last
            target?.makeKeyAndOrderFront(nil)
            if let target, let view = target.contentView {
                target.makeFirstResponder(view)
            }
        }
    }

    /// ESC 双 monitor（镜像 PickerOverlayController）——不依赖窗口 key 态：
    /// - **本地**：app 激活期间拦截派发给本 app 的 keyDown，`return nil` 消费。
    /// - **全局**：app 非激活期间仍收到 ESC（系统限制：全局 monitor 不可消费——
    ///   前台 app 同时收到该次 ESC；ESC 在两种语境下都是取消键，语义诚实）。
    /// 回调恒主线程（NSEvent tap 契约，与注入闭包线程模型一致）。
    /// 视图自身的 keyDown ESC 路径保留（monitor 之外的双保险）。
    private func installEscMonitors() {
        escLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard event.keyCode == 53 else { return event }
            self.cancelPicking()
            return nil
        }
        escGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53 else { return }
            self.cancelPicking()
        }
    }

    /// 取消 = onCancel + 销毁全部覆盖窗（与视图 requestCancel 同路径；dismiss 幂等，
    /// 与 T6 isPicking 观察驱动的销毁互为 no-op 安全）。识别中取消 → 控制器代令牌
    /// 作废在途迟到结果（OCRPickerController.cancel 语义）。
    private func cancelPicking() {
        onCancel()
        dismiss()
    }

    /// 销毁全部覆盖窗（**幂等**，镜像 PickerOverlayController.dismiss）：先摘 contentView
    /// （释视图，视图持注入闭包），再关窗清数组——跨屏无泄漏。ESC monitor 同步摘除
    /// （系统持有至 removeMonitor——不摘则会话结束后全局 monitor 泄漏且误触 ESC 取消下次会话）。
    func dismiss() {
        guard isShowing else { return }
        if let monitor = escLocalMonitor {
            NSEvent.removeMonitor(monitor)
            escLocalMonitor = nil
        }
        if let monitor = escGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            escGlobalMonitor = nil
        }
        for window in windows {
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
        windows = []
        isShowing = false
    }
}