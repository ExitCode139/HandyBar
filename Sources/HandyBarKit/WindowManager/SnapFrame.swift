import Foundation

/// ⑯ Window Manager 自有 frame 值类型（设计 §3 / D11：Foundation-only，不赌 CGRect 再导出）。
/// 派生边界（minX/maxX/minY/maxY/midX/midY）全为 computed 纯 helper；
/// 与 AX kAXPositionAttribute/kAXSizeAttribute 读回值同构（T2 胶水直接映射）。
public struct SnapFrame: Equatable, Codable, Sendable {
    public let x: CGFloat
    public let y: CGFloat
    public let width: CGFloat
    public let height: CGFloat

    public init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// 左边界（= x）。
    public var minX: CGFloat { x }
    /// 右边界（= x + width）。
    public var maxX: CGFloat { x + width }
    /// 上边界（= y）。坐标约定：AX 全局 top-left y-down（y 最小 = 最上）；
    /// 注意 AppKit visibleFrame 是 y-up（其 minY = 最下）——**不同构**，映射须
    /// y-flip（WindowManagerSession.screenContaining，终审 Minor-1 修正）。
    public var minY: CGFloat { y }
    /// 下边界（= y + height）。
    public var maxY: CGFloat { y + height }
    /// 水平中点（= x + width / 2）。
    public var midX: CGFloat { x + width / 2 }
    /// 垂直中点（= y + height / 2）。
    public var midY: CGFloat { y + height / 2 }
}