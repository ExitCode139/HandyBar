import CoreGraphics

/// MouseUtils 涟漪覆盖层几何（T1）：纯函数，零 AppKit/SwiftUI（Global Constraints）。
public enum MouseRippleGeometry {
    /// 默认涟漪直径（P1）：120 pt（覆盖层为正方形，边长 = 直径）。
    public static let defaultRippleSize: CGFloat = 120

    /// 计算以光标为中心、并 clamp 在屏幕 frame 内的覆盖层 rect（P3 clamp 语义）。
    ///
    /// 前置条件：`size ≤ screenFrame` 宽高（真实屏幕恒满足；越界输入 = 调用方错误，
    /// 不做防御——YAGNI）。
    ///
    /// - Parameters:
    ///   - cursor: 光标位置，与 `screenFrame` 同坐标系（多屏支持非零原点）。
    ///   - screenFrame: 目标屏幕的 frame。
    ///   - size: 涟漪直径（覆盖层为 `size × size` 正方形）。
    /// - Returns: `size × size` 的 rect，origin = clamp(cursor − size/2, screenFrame.min, screenFrame.max − size)。
    public static func overlayFrame(cursor: CGPoint, screenFrame: CGRect, size: CGFloat) -> CGRect {
        let half = size / 2
        let x = min(max(cursor.x - half, screenFrame.minX), screenFrame.maxX - size)
        let y = min(max(cursor.y - half, screenFrame.minY), screenFrame.maxY - size)
        return CGRect(x: x, y: y, width: size, height: size)
    }
}