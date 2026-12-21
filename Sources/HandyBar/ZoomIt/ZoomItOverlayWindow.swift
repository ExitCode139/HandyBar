import AppKit
import CoreGraphics
import HandyBarKit
import os

// MARK: - 覆盖窗

/// ZoomIt 透明覆盖窗（**单窗 = 仅光标所在屏**，P7）：borderless、`.screenSaver` 级、
/// **非激活面板**——全套镜像 RegionSelectOverlayWindow 先例（先例 6，owner 验收四轮
/// 定案形态；理由见 PickerOverlayWindow 类注释）。
///
/// 与 PowerOCR 覆盖窗的差异：`sharingType` 同样**不设**（保持默认 `.readOnly`——
/// 先例 7 SDK 核实：macOS 15.x SCScreenshotManager 不尊重 `.none`，自捕获排除走
/// 捕前隐藏/捕后恢复，接线在 ZoomItSession.startZoom，P5）；无框选语义——视图为
/// 放大 + 标注（ZoomItOverlayView）。
final class ZoomItOverlayWindow: NSPanel {
    /// borderless 窗默认不可成 key——放开（非激活面板收 keyDown/Esc 需要 key 态）；
    /// 但绝不做 main 窗（NSPanel 默认亦不可 main）。
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// **必须 false**：NSPanel 默认 app 失活即隐藏；本面板所属 app 恒非激活
    /// （非激活面板的存在意义），默认值会让 WindowServer 把面板丢掉/二次唤出即
    /// 消失（iTerm2 OpenQuicklyWindow 同坑注释；先例 6 逐字）。
    override var hidesOnDeactivate: Bool {
        get { false }
        set { super.hidesOnDeactivate = newValue }
    }
}

// MARK: - 覆盖视图（放大 + 标注 + 提示条）

/// 覆盖内容视图：冻结屏 + 缩放/平移 + 标注 + 底部提示条。只经注入闭包与外界通信——
/// - `onDismiss`：Esc → session.dismiss()（唯一退场键；⌘C 不退出——设计 §11）；
/// - `onCopy`：⌘C → 整幅渲染图 → session.copyToPasteboard。
/// T2 契约（先例 9）：注入闭包**不得强捕获 session**（session → window → view →
/// 闭包会成环；weak self 由 session 侧保证）。
final class ZoomItOverlayView: NSView {
    // MARK: 提示条时序（P9，先例 18 形态：视图 static + asyncAfter + weak self + stale 守卫）

    /// 入场提示条自动隐藏延迟。
    static let hintAutoHideDelay: TimeInterval = 4.0
    /// 切工具后提示条重现延迟。
    static let toolSwitchRevealDelay: TimeInterval = 2.0
    /// ⌘C「已复制」反馈显示时长。
    static let copiedFeedbackDelay: TimeInterval = 1.5

    /// 箭头/矩形误触阈值（P8）：对角 < 2 图像像素 → 丢弃。
    private static let minAnnotationSpan: CGFloat = 2

    /// 日志（M2：⌘C rep context 创建失败 → 标注静默丢失，如实记录，A1 不伪造）。
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "ZoomIt")

    private let image: CGImage
    private let onDismiss: () -> Void
    private let onCopy: (NSImage) -> Void

    /// 图像像素尺寸（冻结帧 = 整屏像素；图像坐标系原点在左上、y 向下）。
    private let imageSize: CGSize

    // 缩放/平移状态（图像像素坐标系——ZoomItGeometry 是两坐标系换算的唯一出处）。
    // 命名注记：NSView.visibleRect 为继承属性（不可 override 成存储属性）→ 本属性
    // 更名 visibleImageRect（build error 实证，2026-12-21）。
    private var scale: CGFloat
    private var visibleImageRect: CGRect

    // 标注状态（P10）。
    /// 当前工具（默认 pen——CaseIterable 首项、设计全文列举首项；builder 裁决，非钉值）。
    private var tool: ZoomItAnnotationTool = .pen
    private var annotations: [ZoomItAnnotation] = []
    /// 进行中的笔画：pen = 采样点列；arrow/rect = [起点, 终点]。
    private var strokePoints: [CGPoint] = []

    // 平移状态（空格按住 = isPanning；mouseDown 记起点 + pan 起始 origin）。
    private var isPanning = false
    private var panStart: NSPoint?
    private var panOrigin: CGPoint?

    // 提示条状态（P9）。
    private var showHint = false
    private var hintText = ""
    /// 提示任务 token（P9 stale 守卫：旧任务的自动隐藏不得关掉新提示）。
    private var hintTaskToken = 0

    init(image: CGImage,
         screen: NSScreen,
         cursorAppKitGlobal: NSPoint,
         onDismiss: @escaping () -> Void,
         onCopy: @escaping (NSImage) -> Void) {
        self.image = image
        self.onDismiss = onDismiss
        self.onCopy = onCopy
        let size = CGSize(width: image.width, height: image.height)
        self.imageSize = size

        // 初始状态（P1）：入场即朝光标放大 2x。光标图像点 = AppKit 全局 → 屏内 →
        // 像素（app 层换算，图像像素 y 向下）：
        // x = (cursor.x − screen.frame.minX) × backingScaleFactor
        // y = (screen.frame.maxY − cursor.y) × backingScaleFactor
        // （两阶段 init：存储属性须在 super.init 前就绪 → 计算先行。）
        let cursorScale = screen.backingScaleFactor
        let cursorImage = CGPoint(x: (cursorAppKitGlobal.x - screen.frame.minX) * cursorScale,
                                  y: (screen.frame.maxY - cursorAppKitGlobal.y) * cursorScale)
        let initialScale = ZoomItGeometry.initialScale
        scale = initialScale
        visibleImageRect = ZoomItGeometry.visibleRect(cursor: cursorImage,
                                                      imageSize: size,
                                                      scale: initialScale)
        super.init(frame: .zero)
        // 入场提示条（P9：4.0s 自动隐藏）。
        scheduleHint(autoHideDelay: Self.hintAutoHideDelay)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used — ZoomItOverlayView is code-constructed")
    }

    override var acceptsFirstResponder: Bool { true }

    /// 先例 I1（PickerOverlayView / RegionSelectOverlayView :102–104）：后台冷启动
    /// 热键 → 首次点击用于激活 app；返回 true 使首击直接开始标注（激活点击不被吞）。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: 事件（P8 逐字）

    override func mouseDown(with event: NSEvent) {
        guard event.buttonNumber == 0 else { return }  // 仅左键（覆盖层全收鼠标 = 本模块职责）
        let viewPoint = convert(event.locationInWindow, from: nil)
        if isPanning {
            // 空格按住：开始平移（记起点 + pan 起始 origin；P8）。
            panStart = viewPoint
            panOrigin = visibleImageRect.origin
            return
        }
        // 否则：开始标注（pen 追加首点 / arrow·rect 记起点）。
        let imagePoint = ZoomItGeometry.viewToImage(viewPoint: viewPoint,
                                                    viewSize: bounds.size,
                                                    visibleRect: visibleImageRect)
        strokePoints = [imagePoint]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        if isPanning {
            guard let panStart, let panOrigin else { return }
            // 平移公式（P8）：imageDx = dx / bounds.width × visibleImageRect.width；
            // imageDy_down = −dy / bounds.height × visibleImageRect.height（视图 y 向上 →
            // 图像 y 向下翻转）；内容跟手 = origin −= (imageDx, imageDy_down) 后
            // clampedOrigin 钳制（相对 pan 起始 origin——拖拽中 rect 已变，公式的
            // 视图位移→图像位移换算与 rect 位置无关，绝对式与逐次式等价）。
            let dx = viewPoint.x - panStart.x
            let dy = viewPoint.y - panStart.y
            let imageDx = dx / bounds.width * visibleImageRect.width
            let imageDyDown = -dy / bounds.height * visibleImageRect.height
            let desired = CGPoint(x: panOrigin.x - imageDx,
                                  y: panOrigin.y - imageDyDown)
            visibleImageRect = CGRect(origin: ZoomItGeometry.clampedOrigin(desired: desired,
                                                                     imageSize: imageSize,
                                                                     visibleSize: visibleImageRect.size),
                                 size: visibleImageRect.size)
            needsDisplay = true
            return
        }
        guard !strokePoints.isEmpty else { return }  // 无进行中笔画（如空格中途解除）→ 消费
        let imagePoint = ZoomItGeometry.viewToImage(viewPoint: viewPoint,
                                                    viewSize: bounds.size,
                                                    visibleRect: visibleImageRect)
        if tool == .pen {
            strokePoints.append(imagePoint)  // pen = 折线采样点列
        } else if strokePoints.count == 1 {
            strokePoints.append(imagePoint)  // arrow/rect：补终点
        } else {
            strokePoints[1] = imagePoint     // arrow/rect：更新终点
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard event.buttonNumber == 0 else { return }
        if isPanning {
            // 平移手势结束（空格仍按住：isPanning 保持；keyUp 0x31 才解除——P8）。
            panStart = nil
            panOrigin = nil
            return
        }
        defer {
            strokePoints = []
            needsDisplay = true
        }
        switch tool {
        case .pen:
            // 单点 = 圆点（P8）：照单定稿（绘制层渲染双描边圆点）。
            guard !strokePoints.isEmpty else { return }
            annotations.append(ZoomItAnnotation(tool: .pen, points: strokePoints))
        case .arrow, .rectangle:
            // 无拖拽 = 单点，对角 0 < 阈值 → 误触丢弃（P8）。
            guard strokePoints.count >= 2 else { return }
            let span = hypot(strokePoints[1].x - strokePoints[0].x,
                             strokePoints[1].y - strokePoints[0].y)
            guard span >= Self.minAnnotationSpan else { return }  // 对角 < 2 图像像素 = 误触丢弃
            annotations.append(ZoomItAnnotation(tool: tool,
                                                points: [strokePoints[0], strokePoints[1]]))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // P1：每 scrollWheel 事件一步；direction = sign(scrollingDeltaY)（> 0 = 放大）；
        // 朝光标缩放——光标处图像点保持在新可见 rect 内的相对位置（zoomedVisibleRect）。
        let scrollingDeltaY = event.scrollingDeltaY
        let delta: CGFloat = scrollingDeltaY > 0 ? 1 : (scrollingDeltaY < 0 ? -1 : 0)
        guard delta != 0 else { return }
        let newScale = ZoomItGeometry.zoomScale(current: scale, delta: delta)
        guard newScale != scale else { return }  // 已到 clamp 边界 → no-op
        let cursorImage = ZoomItGeometry.viewToImage(viewPoint: convert(event.locationInWindow, from: nil),
                                                     viewSize: bounds.size,
                                                     visibleRect: visibleImageRect)
        visibleImageRect = ZoomItGeometry.zoomedVisibleRect(current: visibleImageRect,
                                                       cursor: cursorImage,
                                                       imageSize: imageSize,
                                                       newScale: newScale)
        scale = newScale
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        // 键码钉字面值（计划 §0.1-4：视图层避免 import Carbon；RegionSelectOverlayView
        // :152–158 先例）：Esc = 53 / C = 8 / 1 = 0x12 / 2 = 0x13 / 3 = 0x14 / 空格 = 0x31。
        switch event.keyCode {
        case 53:  // Esc → 退出（唯一退场键；⌘C 不退出——设计 §11）
            onDismiss()
        case 8:  // C
            if event.modifierFlags.contains(.command) {
                // ⌘C → 整幅分辨率复制（P11）+ 提示条「已复制」1.5s；停留不退出。
                let rendered = renderFullImage()
                onCopy(rendered)
                scheduleHint(autoHideDelay: Self.copiedFeedbackDelay,
                             text: NSLocalizedString(
                                 "zoomit.copied",
                                 comment: "Feedback shown after copying the annotated screen to the clipboard."))
            } else {
                // C（无 command）→ 清除全部标注（P10：无撤销/无橡皮）。
                annotations.removeAll()
                strokePoints = []
                needsDisplay = true
            }
        case 0x12:  // 1 → pen
            setTool(.pen)
        case 0x13:  // 2 → arrow
            setTool(.arrow)
        case 0x14:  // 3 → rectangle
            setTool(.rectangle)
        case 0x31:  // 空格 → 平移模式置位（repeat 幂等置位无副作用——P8）
            isPanning = true
            // M1：切平移即丢弃进行中笔画——否则笔画中途按空格，mouseUp 平移分支在
            // defer{strokePoints=[]} 之前早退，残笔滞留成幽灵预览。守卫非空 → repeat
            // 幂等（清过后为空，不再触发重绘）。
            if !strokePoints.isEmpty {
                strokePoints = []
                needsDisplay = true
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 0x31 {
            isPanning = false
            panStart = nil
            panOrigin = nil
        } else {
            super.keyUp(with: event)
        }
    }

    /// 切工具（P8：0x12/13/14）+ 提示条重现 2.0s（P9）。进行中笔画丢弃（跨工具
    /// 几何不成立——builder 自裁，非钉值）。
    private func setTool(_ newTool: ZoomItAnnotationTool) {
        tool = newTool
        strokePoints = []
        scheduleHint(autoHideDelay: Self.toolSwitchRevealDelay)
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)  // 系统准星光标（先例 :161–163）
    }

    // MARK: 提示条（P9）

    /// 排程提示条：立即可见 + asyncAfter 自动隐藏；weak self + token stale 守卫
    /// （P9：防旧任务的自动隐藏关掉新提示）。
    private func scheduleHint(autoHideDelay: TimeInterval, text: String? = nil) {
        hintTaskToken += 1
        let token = hintTaskToken
        showHint = true
        hintText = text ?? hintText(for: tool)
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + autoHideDelay) { [weak self] in
            guard let self, self.hintTaskToken == token else { return }
            self.showHint = false
            self.needsDisplay = true
        }
    }

    /// 提示条文本（P9）："<工具名> · <hint.bar>"。键由 T3 添加（键缺失时运行期显示
    /// 键名——colorpicker.mode.hint / powerocr.recognizing 先例，计划裁决可接受）。
    private func hintText(for tool: ZoomItAnnotationTool) -> String {
        let toolName: String
        switch tool {
        case .pen:
            toolName = NSLocalizedString("zoomit.tool.pen",
                                         comment: "Name of the pen annotation tool.")
        case .arrow:
            toolName = NSLocalizedString("zoomit.tool.arrow",
                                         comment: "Name of the arrow annotation tool.")
        case .rectangle:
            toolName = NSLocalizedString("zoomit.tool.rect",
                                         comment: "Name of the rectangle annotation tool.")
        }
        let bar = NSLocalizedString("zoomit.hint.bar",
                                    comment: "Hint bar text listing the available controls.")
        return "\(toolName) · \(bar)"
    }

    // MARK: ⌘C 整幅渲染（P11）

    /// ⌘C 整幅渲染（P11 + 裁决 R5）：剪贴板 rep 像素 = 冻结 CGImage 原生像素（**1:1**，
    /// 目标短语「整幅图像分辨率」= 原生像素分辨率）。确定性路径（scale 无关；取代旧
    /// lockFocus 路径——Retina rep = 2x 上采样，R5 裁决弃用）：NSBitmapImageRep(cgImage:)
    /// 基 rep（含冻结图，像素 = 原生——probe 2026-12-21 4×4/2880×1800 实证）+ 标注经
    /// NSGraphicsContext(bitmapImageRep:) 绘入 rep 像素空间。线宽 = 6/8 图像像素原值
    /// （恒等像素空间，不乘任何因子——P11）；标注重置 = imageToView（visibleRect = 整幅）
    /// ——probe 实证此 context y-up（内存 row 0 = 图像顶），imageToView 原样正确。
    private func renderFullImage() -> NSImage {
        let size = NSSize(width: imageSize.width, height: imageSize.height)
        let nsImage = NSImage(size: size)
        // 基 rep：冻结图原生像素（NSBitmapImageRep(cgImage:) 尺寸保持——probe 实证）。
        let baseRep = NSBitmapImageRep(cgImage: image)
        baseRep.size = size  // 逻辑尺寸 = 像素尺寸（P11 字面；1 pt = 1 px）
        nsImage.addRepresentation(baseRep)
        // 标注：imageToView（整幅）→ rep 像素坐标；线宽 = 图像像素原值（R5/P11）。
        let fullRect = CGRect(origin: .zero, size: size)
        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: baseRep) {
            NSGraphicsContext.current = context
            for annotation in annotations {
                drawAnnotation(annotation,
                               transform: { ZoomItGeometry.imageToView(imagePoint: $0,
                                                                       viewSize: size,
                                                                       visibleRect: fullRect) },
                               lineWidth: ZoomItGeometry.annotationLineWidth,
                               underlayWidth: ZoomItGeometry.annotationUnderlayLineWidth)
            }
            context.flushGraphics()
        } else {
            // M2：rep context 创建失败 → 标注未绘入（基图仍在，但标注丢失）——如实记录，
            // 不伪造（A1）。
            Self.logger.error("renderFullImage: NSGraphicsContext(bitmapImageRep:) 返回 nil，标注未绘入剪贴板图")
        }
        NSGraphicsContext.restoreGraphicsState()
        return nsImage
    }

    // MARK: 绘制（Step 3 钉死顺序：① 冻结图 → ② 标注 → ③ 提示条）

    override func draw(_ dirtyRect: NSRect) {
        drawFrozenImage()
        drawAnnotations()
        if showHint {
            drawHintBar()
        }
    }

    /// ① 冻结图——CTM 把可见图像区域映射到视图 bounds 并**正立**渲染（图像顶 = 视顶）。
    /// 朝向经离屏渲染 probe 实证（C1 修复 2026-12-21）：CGContextDrawImage 将图像 row 0
    /// 置于目标 rect 的用户坐标 y 大端（视顶侧），而视图 y 向上、图像 y 向下——故
    /// scaleBy 取**正** sy、translateBy y = vis.maxY − imageSize.height 一并完成图像
    /// y-down → 视图 y-up 翻转与可见区对齐；净效果 ≡ ZoomItGeometry.imageToView（与标注层
    /// 同朝向语义）。⚠️ 勿改回负 sy / −vis.maxY：那会令冻结图上下颠倒（C1 根因，point-
    /// mapping probe 测不出、渲染 probe 才能抓到——修复即靠后者钉死）。
    private func drawFrozenImage() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.scaleBy(x: bounds.width / visibleImageRect.width,
                        y: bounds.height / visibleImageRect.height)
        context.translateBy(x: -visibleImageRect.minX,
                            y: visibleImageRect.maxY - imageSize.height)
        context.draw(image, in: CGRect(origin: .zero, size: imageSize))
        context.restoreGState()
    }

    /// ② 标注 + 进行中笔画——逐点 imageToView → NSBezierPath，双描边（P3）。
    private func drawAnnotations() {
        // factor = bounds.width / vis.width（图像像素 → 视图点）。P3：线宽 6 图像像素
        // 在放大坐标系恒定（标注随 zoom 同比缩放）→ 目标线宽 = 图像像素 × factor。
        let factor = bounds.width / visibleImageRect.width
        // 值捕获进局部（NSView @MainActor 隔离下闭包隐式 self 捕获 = error；值类型
        // 局部捕获零歧义）。
        let viewSize = bounds.size
        let currentVisibleRect = visibleImageRect
        let toView: (CGPoint) -> CGPoint = {
            ZoomItGeometry.imageToView(imagePoint: $0,
                                       viewSize: viewSize,
                                       visibleRect: currentVisibleRect)
        }
        let lineWidth = ZoomItGeometry.annotationLineWidth * factor
        let underlayWidth = ZoomItGeometry.annotationUnderlayLineWidth * factor
        for annotation in annotations {
            drawAnnotation(annotation, transform: toView,
                           lineWidth: lineWidth, underlayWidth: underlayWidth)
        }
        if !strokePoints.isEmpty {
            // 进行中笔画预览（与定稿同渲染）。
            let inProgress = ZoomItAnnotation(tool: tool, points: strokePoints)
            drawAnnotation(inProgress, transform: toView,
                           lineWidth: lineWidth, underlayWidth: underlayWidth)
        }
    }

    /// 绘制单条标注——逐点 transform（图像像素 → 目标空间），双描边（P3：黑底衬先、
    /// #FF453A 面后——黑底压面、深浅底均可读）。
    /// - Parameters:
    ///   - transform: 图像点 → 目标空间点（覆盖层 = 当前 visibleImageRect 的 imageToView；
    ///     ⌘C 整幅 = 整幅 imageToView，即 (x, H − y)）。
    ///   - lineWidth / underlayWidth: 目标空间线宽（覆盖层 = 图像像素 × factor；
    ///     ⌘C = 图像像素原值，P11）。
    private func drawAnnotation(_ annotation: ZoomItAnnotation,
                                transform: (CGPoint) -> CGPoint,
                                lineWidth: CGFloat,
                                underlayWidth: CGFloat) {
        let faceColor = NSColor(cgColor: ZoomItGeometry.annotationColor) ?? NSColor.systemRed
        let underlayColor = NSColor(cgColor: ZoomItGeometry.annotationUnderlayColor) ?? NSColor.black
        switch annotation.tool {
        case .pen:
            let points = annotation.points.map(transform)
            guard let first = points.first else { return }
            if points.count == 1 {
                // 单点 = 圆点（P8）：双描边同笔迹 → 黑底衬圆 + 面色圆同心填充
                // （CG 不 stroke 零长度线——round cap 圆点以填充圆等价实现）。
                fillDot(center: first, diameter: underlayWidth, color: underlayColor)
                fillDot(center: first, diameter: lineWidth, color: faceColor)
                return
            }
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: points[0])
            for point in points.dropFirst() {
                path.line(to: point)
            }
            stroke(path, color: underlayColor, width: underlayWidth)
            stroke(path, color: faceColor, width: lineWidth)
        case .arrow:
            guard annotation.points.count >= 2 else { return }
            let start = annotation.points[0]
            let end = annotation.points[1]
            // 头部两短线（P10：自终点沿反方向 ±25°，长 3×线宽——图像像素，图像空间
            // 计算后逐点 transform；±25° 对称，y 翻转不影响头部几何）。
            let shaftAngle = atan2(end.y - start.y, end.x - start.x)
            let headAngle = shaftAngle + .pi
            let spread = CGFloat.pi * 25 / 180
            let headLength = ZoomItGeometry.annotationLineWidth * 3
            let head1 = CGPoint(x: end.x + headLength * cos(headAngle + spread),
                                y: end.y + headLength * sin(headAngle + spread))
            let head2 = CGPoint(x: end.x + headLength * cos(headAngle - spread),
                                y: end.y + headLength * sin(headAngle - spread))
            // 单路径三子路径（杆 + 两头部）一次双描边——避免头部底衬压面接口伪影。
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.move(to: transform(start))
            path.line(to: transform(end))
            path.move(to: transform(end))
            path.line(to: transform(head1))
            path.move(to: transform(end))
            path.line(to: transform(head2))
            stroke(path, color: underlayColor, width: underlayWidth)
            stroke(path, color: faceColor, width: lineWidth)
        case .rectangle:
            guard annotation.points.count >= 2 else { return }
            // 两角归一化（P10）：轴对齐变换 rect → rect——transform 两对角点后归一化。
            let a = transform(annotation.points[0])
            let b = transform(annotation.points[1])
            let rect = NSRect(x: min(a.x, b.x), y: min(a.y, b.y),
                              width: abs(a.x - b.x), height: abs(a.y - b.y))
            let path = NSBezierPath(rect: rect)
            stroke(path, color: underlayColor, width: underlayWidth)
            stroke(path, color: faceColor, width: lineWidth)
        }
    }

    private func stroke(_ path: NSBezierPath, color: NSColor, width: CGFloat) {
        color.setStroke()
        path.lineWidth = width
        path.stroke()
    }

    private func fillDot(center: CGPoint, diameter: CGFloat, color: NSColor) {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - diameter / 2,
                                    y: center.y - diameter / 2,
                                    width: diameter,
                                    height: diameter)).fill()
    }

    /// ③ 提示条（P9）：底部居中，drawLabel 先例 18 形态（黑 0.72 圆角底 radius 6 +
    /// 白 monospacedSystemFont(13) 居中）。
    private func drawHintBar() {
        guard !hintText.isEmpty else { return }
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let textSize = (hintText as NSString).size(withAttributes: [.font: font])
        let width = textSize.width + 24
        let height: CGFloat = 28
        var x = bounds.midX - width / 2
        let y = bounds.minY + 16
        x = min(max(x, bounds.minX + 4), bounds.maxX - width - 4)
        drawLabel(hintText, in: NSRect(x: x, y: y, width: width, height: height))
    }

    /// 标签绘制（镜像 RegionSelectOverlayView.drawLabel 先例：黑 0.72 圆角底 + 白
    /// monospaced 居中）。
    private func drawLabel(_ text: String, in rect: NSRect) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.72).setFill()
        path.fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.white,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let size = attributed.size()
        attributed.draw(at: NSPoint(x: rect.midX - size.width / 2,
                                    y: rect.midY - size.height / 2))
    }
}