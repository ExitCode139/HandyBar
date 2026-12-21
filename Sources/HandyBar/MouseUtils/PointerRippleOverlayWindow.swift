import AppKit
import QuartzCore
import HandyBarKit

// MARK: - 涟漪覆盖窗

/// MouseUtils 涟漪覆盖窗（T2）：透明 pass-through NSPanel——涟漪高亮绘于其中，
/// ~1.4s 自动消失（P5/P7）。窗配置全套镜像 ColorPicker 覆盖窗先例（PickerOverlayWindow
/// :476–487 show() 配置），差异两处：
/// - `ignoresMouseEvents = true`（裁决① / Review Focus 2：涟漪显示期间点击穿透到下层
///   app，不吞点击——ColorPicker 先例需收点击取色，故彼处 false）；
/// - `canBecomeKey = false`（P9 显式钉死，不依赖 borderless 默认——涟漪窗无键盘交互）。
final class PointerRippleOverlayWindow: NSPanel {
    /// P2：覆盖窗 160×160 pt = 涟漪直径（P1 = 120）+ 2×20 margin（描边 2.5pt + 抗锯齿余量）。
    static let sideLength: CGFloat = 160

    /// P9：显式钉死——不可成 key 窗（涟漪窗不接收任何键盘事件）。
    override var canBecomeKey: Bool { false }

    /// **必须 false**（PickerOverlayWindow :66–72 / RegionSelectOverlayWindow :47–53
    /// 两个覆盖窗先例同坑记录）：NSPanel 默认 app 失活即隐藏；本 app 恒非激活
    /// （非激活面板的存在意义），默认值会让 WindowServer 把面板丢掉/二次唤出即消失。
    override var hidesOnDeactivate: Bool {
        get { false }
        set { super.hidesOnDeactivate = newValue }
    }

    /// 涟漪环容器视图的类型化入口（init 已装为 contentView；presenter 经此触发
    /// `startAnimation()`）。
    var rippleView: RippleRingContainerView? {
        contentView as? RippleRingContainerView
    }

    /// 便利 init：P9/P2 全套配置（先例 5）+ pass-through 裁决①。级别说明（先例类注释）：
    /// `.screenSaver` 高于 .popUpMenu/.statusBar——涟漪可盖在菜单栏上（P3：clamp 到
    /// NSScreen.frame 全区含菜单栏区，正确）。
    convenience init() {
        self.init(contentRect: NSRect(x: 0, y: 0,
                                      width: Self.sideLength, height: Self.sideLength),
                  styleMask: [.borderless, .nonactivatingPanel],
                  backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // 裁决①（Review Focus 2）：点击穿透——涟漪显示期间的点击落到下层 app。
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        // P8：close 后 presenter 置 nil 重建（close ≠ release）。
        isReleasedWhenClosed = false
        contentView = RippleRingContainerView()
    }
}

// MARK: - 涟漪环容器视图

/// 涟漪环容器视图（T2）：覆盖窗 contentView——三环共圆心（窗中心），每环 =
/// 彩虹色板描边容器（裁决② v1.1：#FF453A/#34C759/#AF52DE 按环 index）+ 白 1pt
/// 内衬子层（黑外描边已移除）；`startAnimation()` 按 P5 跑三环 staggered
/// 动画（stagger 0.2s、duration 1.0s → 总时长 1.4s）。
///
/// stagger 可见性机制：每环 layer 的**模型 opacity = 0**——beginTime 之前动画未启动，
/// layer 呈现模型值（不可见）；beginTime 起动画呈现 fromValue（opacity 1 / scale 0.3）
/// → 1.0s 内动至（opacity 0 / scale 1.0）→ 完成即移除（isRemovedOnCompletion 默认），
/// 回模型值（不可见）。三环依次涌现、各自扩散消隐——涟漪观感（P5：环基径 = P1，
/// scale 1.0 时满径）。
///
/// 缩放动画作用于环容器 layer，白子层随动、描边随 scale 视觉收窄（P6 几何钉值
/// ——inset 0.75/同 cornerRadius——不变，描边色见裁决② v1.1；涟漪观感，可接受）。
final class RippleRingContainerView: NSView {
    /// P5：3 环；每环 duration 1.0s；stagger 0.2s（beginTime = now + 0 / 0.2 / 0.4）。
    static let ringCount = 3
    static let stagger: CFTimeInterval = 0.2
    static let duration: CFTimeInterval = 1.0

    /// 裁决② v1.1（owner 2026-12-20 修订）：彩虹色板——光谱弧红橙/绿/紫，固定 sRGB 值
    /// （中深饱和度 = 深浅壁纸皆可读；禁动态色 .cgColor 解析坑，controller 裁决）。
    /// 不变量：ringPalette.count == ringCount（buildRings 按 index 取色）。
    static let ringPalette: [NSColor] = [
        NSColor(srgbRed: 1.000, green: 0.271, blue: 0.227, alpha: 1.0),  // #FF453A 红橙
        NSColor(srgbRed: 0.204, green: 0.780, blue: 0.349, alpha: 1.0),  // #34C759 绿
        NSColor(srgbRed: 0.686, green: 0.322, blue: 0.871, alpha: 1.0),  // #AF52DE 紫
    ]

    private var rings: [NSView] = []

    init() {
        // frame 零起——装为 contentView 后 AppKit 按窗 contentRect（P2 160×160）重设；
        // 环位按 P1/P2 常量计算（不依赖 bounds，见 buildRings）。
        super.init(frame: .zero)
        wantsLayer = true
        buildRings()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not used — RippleRingContainerView is code-constructed")
    }

    /// 按 P5 跑三环 staggered 动画：scale 0.3→1.0 + opacity 1→0（duration 1.0s，
    /// beginTime = CACurrentMediaTime() + 0 / 0.2 / 0.4）。presenter 在窗展示后调用。
    func startAnimation() {
        let start = CACurrentMediaTime()
        for (index, ring) in rings.enumerated() {
            guard let layer = ring.layer else { continue }
            let beginTime = start + Self.stagger * CFTimeInterval(index)

            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 1.0
            opacity.toValue = 0.0
            opacity.duration = Self.duration
            opacity.beginTime = beginTime
            layer.add(opacity, forKey: "ripple-opacity")

            let scale = CABasicAnimation(keyPath: "transform")
            scale.fromValue = NSValue(caTransform3D: CATransform3DMakeScale(0.3, 0.3, 1))
            scale.toValue = NSValue(caTransform3D: CATransform3DMakeScale(1, 1, 1))
            scale.duration = Self.duration
            scale.beginTime = beginTime
            layer.add(scale, forKey: "ripple-scale")
        }
    }

    // MARK: 私有

    /// 建三环（彩虹色板描边，裁决② v1.1 + 白 1pt 内衬，P6 内衬几何不变）：
    /// 每环 = 容器 NSView（layer 彩虹色 border 按环 index 取 + cornerRadius = 径/2）内嵌
    /// 子 NSView（inset 0.75pt，白 border 1pt，同 cornerRadius）。三环同位（窗中心：
    /// 窗 160×160、环径 120 → 每边 margin 20 = P2 − P1 之差之半）。
    private func buildRings() {
        let diameter = MouseRippleGeometry.defaultRippleSize  // P1：120
        let margin = (PointerRippleOverlayWindow.sideLength - diameter) / 2  // P2：(160−120)/2 = 20
        for index in 0..<Self.ringCount {
            let ring = NSView()
            ring.wantsLayer = true
            ring.layer?.borderColor = Self.ringPalette[index].cgColor
            ring.layer?.borderWidth = 2.5
            ring.layer?.cornerRadius = diameter / 2
            ring.layer?.opacity = 0  // 模型不可见——beginTime 起显现（stagger 机制，类注释）
            ring.frame = NSRect(x: margin, y: margin, width: diameter, height: diameter)

            let inner = NSView()
            inner.wantsLayer = true
            inner.frame = NSRect(x: 0.75, y: 0.75,
                                 width: diameter - 1.5, height: diameter - 1.5)  // P6：inset 0.75pt
            inner.layer?.borderColor = NSColor.white.cgColor
            inner.layer?.borderWidth = 1
            inner.layer?.cornerRadius = diameter / 2  // P6：同 cornerRadius
            ring.addSubview(inner)

            rings.append(ring)
            addSubview(ring)
        }
    }
}