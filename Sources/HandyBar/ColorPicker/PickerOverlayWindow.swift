import AppKit
import CoreGraphics
import HandyBarKit
import os

// MARK: - 坐标换算（单一权威——Review Focus 1：坐标翻转是头号风险，全部换算集中在此）

/// 覆盖层坐标换算的唯一出处。三套坐标系的关系：
/// 1. **视图局部**（NSView，y 向上，原点左下）——事件/绘制用。
/// 2. **AppKit 全局**（所有屏的公共坐标，y 向上，主屏左下 = (0,0)）——NSScreen.frame 所在空间。
/// 3. **CG 全局 display space**（y 向下，主屏左上 = (0,0)）——引擎 captureRect / CapturedRegion
///    原点 / SCScreenshot 的原生空间。
/// 换算只在「视图→AppKit 全局」与「AppKit 全局→CG 全局」两步发生；进入 CG 空间后（缓冲、
/// 引擎、origin）全程 y 向下，**不再有第二次翻转**。
enum OverlayCoordinates {
    /// AppKit 全局坐标顶边 = CG 全局坐标的 y=0 线。
    /// 契约（终审 C1 修正）：CG 全局原点 = **主显示器**左上角（CGDisplayBounds 契约），
    /// AppKit 全局原点 = 主显示器左下角（main.frame.minY == 0）→ 翻转常量 = **主显示器**
    /// 的 frame.maxY（即其高度），而非所有屏 maxY 的并集最大值。
    static var appKitGlobalTop: CGFloat {
        // CG 全局原点 = 主显示器左上角（CGDisplayBounds 契约）；AppKit 全局原点 = 主显示器
        // 左下角（main.frame.minY == 0）。翻转常量 = 主显示器 maxY。不能用 max(全部 maxY)：
        // 副屏高于主屏顶边时会产生 Δ 偏移（终审 C1，多屏静默错色）。
        let mainID = CGMainDisplayID()
        if let main = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == mainID
        }) {
            return main.frame.maxY
        }
        return NSScreen.main?.frame.maxY ?? NSScreen.screens.map(\.frame.maxY).max() ?? 0
    }

    /// AppKit 全局点（y 向上）→ CG 全局点（y 向下）：x 不变，y = top − y。
    static func cgPoint(fromAppKitGlobal point: NSPoint) -> NSPoint {
        NSPoint(x: point.x, y: appKitGlobalTop - point.y)
    }

    /// NSScreen.frame（AppKit 全局，y 向上）→ CG 全局 frame（y 向下）。
    static func cgFrame(of screen: NSScreen) -> CGRect {
        let top = appKitGlobalTop
        return CGRect(x: screen.frame.minX, y: top - screen.frame.maxY,
                      width: screen.frame.width, height: screen.frame.height)
    }
}

// MARK: - 覆盖窗

/// 每屏一个的透明覆盖窗：borderless、`.screenSaver` 级、**非激活面板**。
/// 级别选择（记录）：`.screenSaver`（NSWindow.Level.screenSaver）——高于 .popUpMenu/.statusBar，
/// 覆盖全部普通窗口；配合 collectionBehavior 的 .canJoinAllSpaces + .fullScreenAuxiliary
/// 覆盖所有 Space（含全屏 app 之上）。
///
/// **非激活面板（owner 验收四轮定案）**：基类必须是 `NSPanel` + `.nonactivatingPanel`
/// 样式（show() 注入）——这是「全局热键唤出、其他 app 保持前台时仍需接收键盘」的
/// 标准解法（iTerm2 OpenQuickly / Electron ask-panel / tauri overlay 同构）。原理：
/// 非激活面板可在**不激活所属 app** 的情况下成为 key window 并接收 keyDown
/// （Apple：「type into a nonactivating panel … everything you'd … with a key window」）。
/// 因此 ESC 投递**不依赖 app 激活**——彻底绕开 macOS 14+ 协作式激活对 LSUIElement
/// 的拒绝（Xcode 等强活跃 app 前台时尤甚；Apple DTS FB23508310）。
/// 附带收益：不抢焦点、不切菜单栏、无 Dock 图标——正是原设计「非激活展示」的本意。
final class PickerOverlayWindow: NSPanel {
    /// borderless 窗默认不可成 key——放开（非激活面板收 keyDown/ESC 需要 key 态）；
    /// 但绝不做 main 窗（NSPanel 默认亦不可 main）。
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// **必须 false**：NSPanel 默认 app 失活即隐藏；本面板所属 app 恒非激活
    /// （非激活面板的存在意义），默认值会让 WindowServer 把面板丢掉/二次唤出即
    /// 消失（iTerm2 OpenQuicklyWindow 同坑注释）。
    override var hidesOnDeactivate: Bool {
        get { false }
        set { super.hidesOnDeactivate = newValue }
    }
}

// MARK: - 覆盖视图（loupe + 交互）

/// 覆盖内容视图：接收鼠标/键盘事件；loupe 放大像素 + hex 实时文本 + 模式提示。
/// 解耦（Task 5 边界）：只经注入闭包与外界通信——
/// - `onPick`：左键取到中心像素 → T6 接 controller.commit；
/// - `requestCancel`：右键/ESC → 取消 + 销毁全部覆盖窗（controller 注入的包装：onCancel + dismiss）。
/// T6 注意：注入闭包**不得强捕获 PickerOverlayController**（controller→window→view→闭包 会成环）。
final class PickerOverlayView: NSView {
    // 区域尺寸（builder 裁决）：21×21 pt（草图值），引擎按屏幕 backing scale 换算像素。
    static let regionPoints = 21
    /// loupe 显示尺寸（pt）：21pt 区域 → ~7.6× 放大。
    static let loupePoints: CGFloat = 160
    /// 截屏节流下限（秒）：mouseMoved 高频（60-120Hz），同步截屏会阻塞主线程——16ms 上限。
    static let minCaptureInterval: TimeInterval = 0.016

    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "ColorPicker")

    private let engine: ColorCaptureEngine
    private let screenIndex: Int
    private let onPick: (RGBA) -> Void
    private let requestCancel: () -> Void

    // 最近一次捕获（loupe 与点击取色**共用同一份缓冲**——设计 D2，纯派生无二次截屏）。
    private var lastRegion: CapturedRegion?
    private var loupeImage: NSImage?
    private var lastCGGlobal: NSPoint = .zero
    private var lastScale: CGFloat = 1
    private var lastViewPoint: NSPoint = .zero
    private var lastCaptureTime: TimeInterval?
    private var didLogCaptureFailure = false

    init(engine: ColorCaptureEngine, screenIndex: Int,
         onPick: @escaping (RGBA) -> Void, requestCancel: @escaping () -> Void) {
        self.engine = engine
        self.screenIndex = screenIndex
        self.onPick = onPick
        self.requestCancel = requestCancel
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used — PickerOverlayView is code-constructed")
    }

    override var acceptsFirstResponder: Bool { true }

    /// 终审 I1：后台冷启动热键 → 首次点击用于激活 app；默认 `acceptsFirstMouse == false`
    /// 会让 AppKit 吞掉这次激活点击（不下发 mouseDown），首次取色静默失败。
    /// 返回 true 使首击直接完成取色，与已记录的 NSApp.activate 回退方案互补。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: 事件

    override func mouseMoved(with event: NSEvent) {
        refresh(toViewPoint: convert(event.locationInWindow, from: nil), timestamp: event.timestamp)
    }

    /// 视图局部点 → 捕获 + 置脏（mouseMoved 与初始种子共用单一出处）。
    private func refresh(toViewPoint viewPoint: NSPoint, timestamp: TimeInterval) {
        lastViewPoint = viewPoint
        let cgGlobal = Self.cgGlobal(of: viewPoint, windowFrame: window?.frame)
        lastCGGlobal = cgGlobal ?? lastCGGlobal
        captureIfDue(cgGlobal: lastCGGlobal, timestamp: timestamp)
        needsDisplay = true
    }

    /// 初始种子（owner 验收 2026-12-17：按热键后不动鼠标，loupe/hex 不出现，
    /// 移动一下鼠标才出现）。根因：展示路径原以首次 mouseMoved 为唯一捕获触发——
    /// 光标静止即无 mouseMoved，draw 无缓冲早退。此处按当前光标位置同步补一次
    /// 捕获；调用方（show()）只对光标所在面板调用，其余屏面板仍待鼠标进入。
    /// timestamp 用 systemUptime——与 event.timestamp 同时钟源（节流基准不漂移）。
    func seedInitialCapture() {
        guard let window else { return }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        refresh(toViewPoint: convert(windowPoint, from: nil),
                timestamp: ProcessInfo.processInfo.systemUptime)
    }

    override func mouseDown(with event: NSEvent) {
        switch event.buttonNumber {
        case 0:  // 左键：中心像素 → onPick（T6 → controller.commit）
            pickCenterPixel(at: event)
        case 1:  // 右键：取消 + 销毁全部覆盖窗
            requestCancel()
        default:
            break  // 中键等：忽略（覆盖层全收鼠标是本模块职责——设计 D1）
        }
    }

    override func keyDown(with event: NSEvent) {
        // kVK_Escape = 53（Carbon Events.h:270，0x35）——避免为此 import Carbon，钉字面值。
        guard event.keyCode == 53 else {
            super.keyDown(with: event)
            return
        }
        requestCancel()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)  // 系统准星光标（设计 D1）
    }

    // MARK: 取色派生

    private func pickCenterPixel(at event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard let cgGlobal = Self.cgGlobal(of: viewPoint, windowFrame: window?.frame) else { return }
        // 无区域（如窗口刚出现、光标未动过 → 尚无 mouseMoved）→ 点击处同步补一次捕获
        // （真实捕获，非伪造；设计 D2 的「共用捕获」仅指正常路径不重复截屏）。
        if lastRegion == nil {
            performCapture(cgGlobal: cgGlobal)
        }
        guard var region = lastRegion else {
            Self.logger.error("left click: capture still unavailable — NOT fabricating a color (A1)")
            return
        }
        // 光标在区域外（owner 验收二轮实证：屏幕边缘 region 钳制 / 捕获节流滞后）→
        // 以点击点同步补一次新鲜捕获再派生（真实捕获，非伪造；正常路径不触发，
        // D2 保持）。钳制版派生兜住补捕获后仍可能的边缘 ±1。
        let raw = Self.rawPixelIndex(region: region, cgGlobal: cgGlobal, scale: lastScale)
        if raw.x < 0 || raw.y < 0 || raw.x >= region.width || raw.y >= region.height {
            performCapture(cgGlobal: cgGlobal)
            guard let fresh = lastRegion else {
                Self.logger.error("left click: recapture failed — NOT fabricating (A1)")
                return
            }
            region = fresh
        }
        guard let rgba = Self.pixelUnderCursor(region: region, cgGlobal: cgGlobal, scale: lastScale) else {
            Self.logger.error("left click: cursor pixel derivation out of bounds — NOT fabricating (A1)")
            return
        }
        onPick(rgba)
    }

    /// 未钳制像素索引（原始派生，Review Focus 1 单点）：CG 全局点 → 缓冲索引。
    /// region.originX/Y = 引擎收到的 rect 原点（CG 全局点）；缓冲 y 向下与 cgGlobal.y 向下
    /// 同向——**无翻转**。floor 取像素格；偶数尺寸无正中格时取中右/中下格（index = ⌊n/2⌋ 侧）。
    /// 可能越界：光标在屏幕边缘（region 被钳）或捕获节流滞后几像素——调用方决定
    /// 处理（显示路径用钳制版，点击路径先补捕获）。
    static func rawPixelIndex(region: CapturedRegion, cgGlobal: NSPoint, scale: CGFloat) -> (x: Int, y: Int) {
        (Int(floor((cgGlobal.x - Double(region.originX)) * scale)),
         Int(floor((cgGlobal.y - Double(region.originY)) * scale)))
    }

    /// 钳制索引（hex/标记显示单一出处）：越界 → 取区域内最近真实像素。
    /// owner 验收二轮实证：屏幕边缘 ±1 与节流滞后下，hex/标记不消失、不弃取
    /// （仍是真实屏幕内容，非伪造——A1 语义保持）。
    static func pixelIndex(region: CapturedRegion, cgGlobal: NSPoint, scale: CGFloat) -> (x: Int, y: Int) {
        let raw = rawPixelIndex(region: region, cgGlobal: cgGlobal, scale: scale)
        return (min(max(raw.x, 0), max(region.width - 1, 0)),
                min(max(raw.y, 0), max(region.height - 1, 0)))
    }

    static func pixelUnderCursor(region: CapturedRegion, cgGlobal: NSPoint, scale: CGFloat) -> RGBA? {
        let (px, py) = pixelIndex(region: region, cgGlobal: cgGlobal, scale: scale)
        return region.pixel(x: px, y: py)  // 钳制后恒在界内（bounds 检查留作防御）
    }

    // MARK: 捕获

    private func captureIfDue(cgGlobal: NSPoint, timestamp: TimeInterval) {
        if let last = lastCaptureTime, timestamp - last < Self.minCaptureInterval { return }
        lastCaptureTime = timestamp
        performCapture(cgGlobal: cgGlobal)
    }

    private func performCapture(cgGlobal: NSPoint) {
        guard let screen = Self.currentScreen(screenIndex) else {
            logOnceFailure("screen index \(screenIndex) unavailable")
            lastRegion = nil
            loupeImage = nil
            return
        }
        let frame = OverlayCoordinates.cgFrame(of: screen)
        guard frame.width >= CGFloat(Self.regionPoints),
              frame.height >= CGFloat(Self.regionPoints) else {
            logOnceFailure("screen smaller than \(Self.regionPoints)pt region")
            return
        }
        // 光标为中心 21×21pt，钳到屏幕 CG frame（整数域；边缘处中心像素随之偏移，
        // 派生按实际 origin 计算，不 trap）。
        var originX = Int((cgGlobal.x - CGFloat(Self.regionPoints) / 2).rounded())
        var originY = Int((cgGlobal.y - CGFloat(Self.regionPoints) / 2).rounded())
        originX = min(max(originX, Int(frame.minX.rounded(.down))),
                      Int(frame.maxX.rounded(.up)) - Self.regionPoints)
        originY = min(max(originY, Int(frame.minY.rounded(.down))),
                      Int(frame.maxY.rounded(.up)) - Self.regionPoints)
        lastScale = screen.backingScaleFactor
        lastCGGlobal = cgGlobal
        guard let region = engine.captureRect(x: originX, y: originY,
                                              width: Self.regionPoints, height: Self.regionPoints,
                                              screen: screenIndex) else {
            logOnceFailure("engine returned nil (capture failed — A1: no fabrication)")
            lastRegion = nil
            loupeImage = nil
            return
        }
        lastRegion = region
        loupeImage = Self.makeLoupeImage(from: region)
    }

    private func logOnceFailure(_ message: String) {
        guard !didLogCaptureFailure else { return }
        didLogCaptureFailure = true
        Self.logger.error("overlay capture: \(message)")
    }

    /// 视图局部点 → CG 全局点（唯一换算链：view →（window.frame）→ AppKit 全局 → CG 全局）。
    private static func cgGlobal(of viewPoint: NSPoint, windowFrame: NSRect?) -> NSPoint? {
        guard let windowFrame else { return nil }
        let appKitGlobal = NSPoint(x: windowFrame.minX + viewPoint.x,
                                   y: windowFrame.minY + viewPoint.y)
        return OverlayCoordinates.cgPoint(fromAppKitGlobal: appKitGlobal)
    }

    private static func currentScreen(_ index: Int) -> NSScreen? {
        let screens = NSScreen.screens
        guard screens.indices.contains(index) else { return nil }
        return screens[index]
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        // 背景全透明（设计：透明覆盖窗，无变暗层）——不绘制即透明。
        drawHint()
        guard let region = lastRegion, let loupe = loupeImage else { return }

        let loupeRect = Self.loupeRect(forCursor: lastViewPoint, in: bounds)
        // 最近邻放大（像素感）。像素来自同一 CapturedRegion 缓冲（纯派生——Review Focus 1）。
        loupe.draw(in: loupeRect, from: NSRect(origin: .zero, size: loupe.size),
                   operation: .sourceOver, fraction: 1.0, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.none])
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: loupeRect.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()

        // hex 实时文本：光标下像素——与点击提交同一派生函数（单一出处）。
        if let rgba = Self.pixelUnderCursor(region: region, cgGlobal: lastCGGlobal, scale: lastScale) {
            // 目标像素格高亮（owner 验收请求 2）：高倍率下「取哪个点」不明——把提交
            // 色值对应的精确格描出来，与 hex 同源（pixelIndex 单点）。
            Self.drawTargetMarker(index: Self.pixelIndex(region: region,
                                                         cgGlobal: lastCGGlobal, scale: lastScale),
                                  region: region, in: loupeRect)
            let labelRect = Self.hexLabelRect(around: loupeRect, in: bounds)
            drawLabel(ColorHex.string(from: rgba), in: labelRect,
                      fontSize: 14, weight: .semibold)
        }
    }

    /// 目标像素格描边（owner 验收请求 2）：双描边（黑 2.5pt 底 + 白 1pt 面）保证
    /// 深浅内容上均可见。缓冲行主序 y 向下、视图 y 向上 → 行 0 在 loupe 顶部
    /// （与 loupe 图像绘制方向一致——screenshot 实证文本正立）。
    private static func drawTargetMarker(index: (x: Int, y: Int),
                                         region: CapturedRegion, in loupeRect: NSRect) {
        guard index.x >= 0, index.y >= 0,
              index.x < region.width, index.y < region.height else { return }
        let cellW = loupeRect.width / CGFloat(region.width)
        let cellH = loupeRect.height / CGFloat(region.height)
        // inset 1.25 = 黑描边半宽——描边完整落在格内，不遮邻格。
        let cell = NSRect(x: loupeRect.minX + CGFloat(index.x) * cellW,
                          y: loupeRect.maxY - CGFloat(index.y + 1) * cellH,
                          width: cellW, height: cellH).insetBy(dx: 1.25, dy: 1.25)
        let path = NSBezierPath(rect: cell)
        NSColor.black.setStroke()
        path.lineWidth = 2.5
        path.stroke()
        NSColor.white.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func drawHint() {
        // 键 colorpicker.mode.hint 由 T6 添加（计划裁决：中间态可接受——键缺失时运行期显示键名）。
        let text = NSLocalizedString(
            "colorpicker.mode.hint",
            comment: "Overlay hint line: click copies the color under the cursor, Esc cancels."
        )
        let width: CGFloat = 320
        let height: CGFloat = 28
        let rect = NSRect(x: bounds.midX - width / 2, y: bounds.minY + 16,
                          width: width, height: height)
        drawLabel(text, in: rect, fontSize: 13, weight: .regular)
    }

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

    /// loupe 框位置：光标右上 24pt 偏移；越界翻转到另一侧并钳回屏内。
    static func loupeRect(forCursor cursor: NSPoint, in bounds: NSRect) -> NSRect {
        let size = loupePoints
        let offset: CGFloat = 24
        var x = cursor.x + offset
        var y = cursor.y + offset  // 视图坐标 y 向上 → 右上
        if x + size > bounds.maxX - 4 { x = cursor.x - offset - size }
        if y + size > bounds.maxY - 4 { y = cursor.y - offset - size }
        x = min(max(x, bounds.minX + 4), bounds.maxX - size - 4)
        y = min(max(y, bounds.minY + 4), bounds.maxY - size - 4)
        return NSRect(x: x, y: y, width: size, height: size)
    }

    /// hex 标签框：loupe 下方（空间不足则上方），钳回屏内。
    static func hexLabelRect(around loupeRect: NSRect, in bounds: NSRect) -> NSRect {
        let width: CGFloat = 120
        let height: CGFloat = 26
        var y = loupeRect.minY - height - 6
        if y < bounds.minY + 4 { y = loupeRect.maxY + 6 }
        var x = loupeRect.midX - width / 2
        x = min(max(x, bounds.minX + 4), bounds.maxX - width - 4)
        y = min(max(y, bounds.minY + 4), bounds.maxY - height - 4)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    /// CapturedRegion → loupe NSImage：行主序 RGBA → 字节缓冲 → CGImage（sRGB 显示用）。
    /// 注：逐字节显式拼装（不依赖 RGBA struct 内存布局——Swift 不保证字段内存序）。
    /// loupe 图像仅显示用（sRGB）；提交色值走 region.pixel() 原始字节（设计 §7.5 原始值裁决）。
    private static func makeLoupeImage(from region: CapturedRegion) -> NSImage? {
        guard region.width > 0, region.height > 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(region.pixels.count * 4)
        for p in region.pixels {
            bytes.append(p.r)
            bytes.append(p.g)
            bytes.append(p.b)
            bytes.append(p.a)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgImage = CGImage(width: region.width, height: region.height,
                                    bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: region.width * 4,
                                    space: colorSpace,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil,
                                    shouldInterpolate: false, intent: .defaultIntent) else {
            logger.error("loupe image creation failed (\(region.width)x\(region.height))")
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: region.width, height: region.height))
    }
}

// MARK: - 覆盖层生命周期控制器

/// 每屏一个透明覆盖窗的 show/dismiss 生命周期（Task 5 独立件）。
///
/// T6 接线契约（记录）：
/// - `requestPicking() == .entering` → `show()`；
/// - `onPick` → `colorPicker.commit(_:)`（commit 后 isPicking=false → T6 观察 → `dismiss()`）；
/// - `onCancel` → `colorPicker.cancel()`（覆盖窗自行 dismiss，见下）；
/// - 右键/ESC 路径：视图调 `onCancel` 后**自行 dismiss 全部窗口**（brief：退出即销毁）；
///   左键提交路径的销毁由 T6 观察 isPicking 驱动（取色即走，设计 D1）。
/// - 注入闭包不得强捕获本 controller（见 PickerOverlayView 注释）。
final class PickerOverlayController {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "ColorPicker")

    private let engine: ColorCaptureEngine
    private let onPick: (RGBA) -> Void
    private let onCancel: () -> Void
    private var windows: [PickerOverlayWindow] = []
    private var isShowing = false
    // ESC 双 monitor 句柄（dismiss 必摘——系统持有至 removeMonitor）。
    private var escLocalMonitor: Any?
    private var escGlobalMonitor: Any?

    init(engine: ColorCaptureEngine, onPick: @escaping (RGBA) -> Void,
         onCancel: @escaping () -> Void) {
        self.engine = engine
        self.onPick = onPick
        self.onCancel = onCancel
    }

    /// 全部屏幕展示覆盖窗。**非激活面板（owner 验收四轮定案）**：覆盖窗为 NSPanel +
    /// `.nonactivatingPanel`——展示后把光标所在面板 makeKeyAndOrderFront（置 key 但
    /// **不激活 app**）。ESC 由面板 key 态下的视图 keyDown 处理，不依赖 app 激活，
    /// 故任何 app（含 Xcode）前台时都可用；且不抢焦点、不切菜单栏（设计本意）。
    func show() {
        guard !isShowing else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            Self.logger.error("show: no screens available")
            return
        }
        // 窗口按 NSScreen.screens 顺序逐屏建——与引擎 captureRect 的 screen 索引约定一致
        // （SCScreenCaptureEngine 坐标约定节）。
        windows = screens.indices.map { index in
            let screen = screens[index]
            let window = PickerOverlayWindow(contentRect: screen.frame,
                                             styleMask: [.borderless, .nonactivatingPanel],
                                             backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            // 覆盖层必须收鼠标（设计 D1：全屏取色）——"只处理它处理的"由视图实现：
            // 视图消费全部鼠标事件，其余穿透无意义（覆盖即拦截）。
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle,
                                         .fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true  // 显式请求鼠标移动事件（NSWindow(NSEvent)）
            let view = PickerOverlayView(engine: engine, screenIndex: index,
                                         onPick: onPick,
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
        // ESC 投递（owner 验收四轮定案）：**非激活面板，不激活 app**。
        // 覆盖窗是 NSPanel + .nonactivatingPanel（见类注释）——能在 app 不激活时
        // 成 key window 并收 keyDown，ESC 由视图 keyDown 直接处理（主路径）。
        // 故此处**不再 NSApp.activate**：激活既非必需（面板自带 key 态），又会
        // 抢焦点/切菜单栏（与「非激活展示」设计本意相悖），且 macOS 14+ 协作式
        // 激活对 LSUIElement 本就可能被拒（Xcode 前台实证，Apple DTS FB23508310）。
        // makeKeyAndOrderFront：把光标所在屏的面板置 key（非激活面板——置 key 但
        // 不激活 app）；其余屏面板保持展示（orderFrontRegardless 已 show）。
        let cursor = NSEvent.mouseLocation  // AppKit 全局（与 window.frame 同空间）
        let target = windows.first { $0.frame.contains(cursor) } ?? windows.last
        target?.makeKeyAndOrderFront(nil)
        // firstResponder 重申（iTerm2 OpenQuickly 同序：makeKeyAndOrderFront →
        // makeFirstResponder）：确保 keyDown 落到视图（视图持 keyDown ESC 处理）。
        // 创建循环内的赋值在面板成 key 时可能被 AppKit 重置——这里钉死。
        // 初始种子：光标所在面板按当前光标位置同步补一次捕获——loupe/hex 热键
        // 后即出现，无需先动鼠标（owner 验收 2026-12-17：不动鼠标则小窗不出现）。
        if let target, let view = target.contentView {
            target.makeFirstResponder(view)
            (view as? PickerOverlayView)?.seedInitialCapture()
        }
        NSLog("[ColorPicker] overlay shown (nonactivating panel); target key=\(target?.isKeyWindow ?? false), appActive=\(NSApp.isActive)")
        installEscMonitors()
    }

    /// ESC 双 monitor（owner 验收二轮：焦点被抢后 ESC 失效）——不依赖窗口 key 态：
    /// - **本地**：app 激活期间拦截派发给本 app 的 keyDown（无论哪个窗是 key），
    ///   `return nil` 消费——前台 app 不会同时收到这次 ESC。
    /// - **全局**：app 非激活期间仍收到 ESC（系统限制：全局 monitor 不可消费——
    ///   前台 app 同时收到该次 ESC；ESC 在两种语境下都是取消键，语义诚实）。
    /// 回调恒主线程（NSEvent tap 契约，与注入闭包线程模型一致——T5 记录）。
    /// 视图自身的 keyDown ESC 路径保留（monitor 之外的双保险）。
    private func installEscMonitors() {
        escLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard event.keyCode == 53 else { return event }
            NSLog("[ColorPicker] ESC caught via LOCAL monitor (app active)")
            self.cancelPicking()
            return nil
        }
        escGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53 else { return }
            NSLog("[ColorPicker] ESC caught via GLOBAL monitor (app inactive; needs Input Monitoring TCC)")
            self.cancelPicking()
        }
        NSLog("[ColorPicker] ESC monitors installed (local + global)")
    }

    /// 取消取色 = controller.cancel() + 销毁全部覆盖窗（与视图 requestCancel 同路径；
    /// dismiss 幂等，与 T6 isPicking 观察驱动的销毁互为 no-op 安全）。
    private func cancelPicking() {
        onCancel()
        dismiss()
    }

    /// 销毁全部覆盖窗（**幂等**）：先摘 contentView（释视图，视图持注入闭包），再关窗清数组——
    /// 跨屏无泄漏（Review Focus 6）。ESC monitor 同步摘除（系统持有至 removeMonitor——
    /// 不摘则会话结束后全局 monitor 泄漏且误触 ESC 取消下次会话）。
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