import Foundation

/// ⑯ Window Manager 纯几何数学（设计 D3/D4；全部静态纯函数，headless 可测）。
/// 夹取语义由「screen 派生」构造保证：结果恒 ⊆ screenVisibleFrame
/// （计划 Review Focus 5 边界：windowFrame 全 off-screen 不越界）。
public enum SnapGeometry {
    /// 目标 frame。左半 = (screen.minX, screen.minY, w/2, h)；
    /// 右半 = (screen.maxX − w/2, screen.minY, w/2, h)；最大化 = 整 screen。
    /// windowFrame v1 未消费（签名钉死留 fast-follow 四象限/跨屏用——设计 §9；
    /// 参数保留仅为钉接口，不参与计算）。
    public static func targetFrame(for target: SnapTarget, windowFrame: SnapFrame,
                                   screenVisibleFrame: SnapFrame) -> SnapFrame {
        let s = screenVisibleFrame
        let half = s.width / 2
        switch target {
        case .leftHalf:
            return SnapFrame(x: s.minX, y: s.minY, width: half, height: s.height)
        case .rightHalf:
            return SnapFrame(x: s.maxX - half, y: s.minY, width: half, height: s.height)
        case .maximize:
            return s
        }
    }

    /// 含窗口 origin（minX, minY）的屏 visibleFrame；half-open [minX, maxX) × [minY, maxY)
    /// （Review Focus 2：origin == screen.maxX 不命中）；首个命中即返；
    /// 无命中 → nil（调用方 fallback 主屏——T2）。
    public static func screenContaining(windowFrame: SnapFrame,
                                        screenVisibles: [SnapFrame]) -> SnapFrame? {
        let f = windowFrame
        return screenVisibles.first(where: {
            $0.minX <= f.minX && f.minX < $0.maxX && $0.minY <= f.minY && f.minY < $0.maxY
        })
    }

    /// 读回校验（D4）：逐分量 |Δ| ≤ tolerance；默认 2pt（AX 读回容差钉值，Review Focus 3）。
    public static func isSameFrame(_ a: SnapFrame, _ b: SnapFrame, tolerance: CGFloat = 2) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}