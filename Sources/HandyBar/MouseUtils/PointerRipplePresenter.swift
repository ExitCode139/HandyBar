import AppKit
import HandyBarKit

/// 涟漪展示生命周期控制器（T2）：P4 屏幕选择 → T1 几何（P3）→ P8 关旧窗 →
/// P9 创建新窗展示（orderFrontRegardless，不抢焦点）→ P5 起动画 → P7 1.4s 自动关窗
/// （stale 守卫）。
///
/// 重复触发语义（Review Focus 3 / P8）：show() 先关旧窗再建新窗——不叠窗、不泄漏；
/// 每个自动关窗闭包捕获创建时的窗实例，stale 守卫（`self.window === createdWindow`）
/// 保证重复触发时旧闭包不误关新窗。
@MainActor
final class PointerRipplePresenter {
    /// P7：自动关窗延迟 = P5 总动画时长（stagger 0.2×2 + duration 1.0 = 1.4s）。
    private static let autoDismissDelay: CFTimeInterval = 1.4

    /// 当前展示中的覆盖窗（未展示 = nil）。P8：重复 show 先关旧窗再置 nil 重建。
    private var window: PointerRippleOverlayWindow?

    func show() {
        // P4：屏幕选择——光标所在屏（first-match）；兜底链 main → 首屏（运行中 Mac
        // screens 非空；几何兜底 clamp，永不 crash）。
        let cursor = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(cursor, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first else { return }

        // T1 几何（P3）：120×120 环框以光标为中心、clamp 在屏幕 frame 内——边缘/角落
        // 触发完整可见不被裁切（Review Focus 1；多屏非零原点由 T1 测试 #6 钉）。
        let rippleFrame = MouseRippleGeometry.overlayFrame(cursor: cursor,
                                                           screenFrame: screen.frame,
                                                           size: MouseRippleGeometry.defaultRippleSize)
        // P2：窗 160×160，环框居中于窗内（每边 20pt margin）。屏幕边缘处窗可能越出
        // 屏幕——窗透明且点击穿透，仅环可见性要紧（环恒在屏内）。
        let side = PointerRippleOverlayWindow.sideLength
        let windowOrigin = CGPoint(x: rippleFrame.midX - side / 2,
                                   y: rippleFrame.midY - side / 2)

        // P8：先关旧窗（重复触发不叠窗），再置 nil 重建。
        window?.close()
        window = nil

        let createdWindow = PointerRippleOverlayWindow()
        createdWindow.setFrameOrigin(windowOrigin)
        createdWindow.orderFrontRegardless()  // P9：不抢焦点展示（非激活面板）
        window = createdWindow
        createdWindow.rippleView?.startAnimation()  // P5：三环 staggered 动画

        // P7：1.4s 后关窗 + stale 守卫——闭包捕获创建时的窗实例；期间若重复触发
        // （self.window 已被新窗替换）则本闭包 no-op，不误关新窗。
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoDismissDelay) { [weak self] in
            guard let self, self.window === createdWindow else { return }
            createdWindow.close()
            self.window = nil
        }
    }
}