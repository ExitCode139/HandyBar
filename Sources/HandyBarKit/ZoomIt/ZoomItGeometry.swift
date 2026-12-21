import CoreGraphics
import Darwin

/// ZoomIt 屏幕放大纯几何（T1）：纯函数，零 AppKit/SwiftUI（Global Constraints）。
///
/// 坐标系约定（钉死）：
/// - **图像坐标** = 屏捕获像素坐标，原点左上、y 向下（CoreGraphics 图像惯例）；
/// - **视图坐标** = 覆盖层视图点坐标——`viewToImage` / `imageToView` 是两坐标系
///   换算的唯一出处（y 翻转）；
/// - 所有 rect/size 均为图像像素空间（`imageSize` 参数），与 scale 无关。
public enum ZoomItGeometry {
    /// 入场初始缩放（P1）：2.0——入场即朝光标放大 2x（设计裁决 Q1）。
    public static let initialScale: CGFloat = 2.0

    /// 缩放下限：1.0（1:1，不缩小）。
    public static let minScale: CGFloat = 1.0

    /// 缩放上限：8.0。
    public static let maxScale: CGFloat = 8.0

    /// 滚轮缩放步进因子：每格 ×1.1（P2，指数幂累积）。
    public static let zoomStepFactor: CGFloat = 1.1

    /// 标注主线宽（P3）：6 图像像素——放大坐标系恒定，不随 scale 变细。
    public static let annotationLineWidth: CGFloat = 6

    /// 标注底衬（黑描边）线宽：8 图像像素（MouseUtils 双描边先例）。
    public static let annotationUnderlayLineWidth: CGFloat = 8

    /// 标注颜色：#FF453A sRGB（高可见红橙，MouseUtils v1.1 彩虹色系同源值）。
    public static let annotationColor = CGColor(red: 1.0, green: 0.271, blue: 0.227, alpha: 1.0)

    /// 标注底衬颜色：黑。
    public static let annotationUnderlayColor = CGColor(gray: 0.0, alpha: 1.0)

    /// 滚轮缩放：`current × stepFactor^delta`，结果 clamp 到 [minScale, maxScale]（P2）。
    ///
    /// - Parameters:
    ///   - current: 当前缩放倍数。
    ///   - delta: 滚轮步进（+1 放大一格 / −1 缩小一格 / 0 不变；允许任意实数）。
    /// - Returns: clamp 后的新缩放倍数。
    public static func zoomScale(current: CGFloat, delta: CGFloat) -> CGFloat {
        let stepped = current * pow(zoomStepFactor, Double(delta))
        return min(max(stepped, minScale), maxScale)
    }

    /// 以光标为中心的可见 rect：size = imageSize / scale 逐维，
    /// origin = clamp(cursor − size/2, (0,0), imageSize − size)（居中 + 四边 clamp）。
    ///
    /// 前置条件：`scale ≥ 1`（否则 size > imageSize，clamp 上界为负 = 调用方错误，
    /// 不做防御——YAGNI，MouseRippleGeometry 同款口径）。
    ///
    /// - Parameters:
    ///   - cursor: 光标位置（图像像素坐标）。
    ///   - imageSize: 屏捕获图像尺寸（像素）。
    ///   - scale: 当前缩放倍数（≥ 1）。
    /// - Returns: 图像像素空间的可见 rect。
    public static func visibleRect(cursor: CGPoint, imageSize: CGSize, scale: CGFloat) -> CGRect {
        let size = CGSize(width: imageSize.width / scale, height: imageSize.height / scale)
        let origin = clampedOrigin(desired: CGPoint(x: cursor.x - size.width / 2,
                                                    y: cursor.y - size.height / 2),
                                   imageSize: imageSize,
                                   visibleSize: size)
        return CGRect(origin: origin, size: size)
    }

    /// 缩放后的可见 rect：保光标图像点在新 rect 内的相对位置
    /// t = (cursor − current.min) / current.size，
    /// desired origin = cursor − t × newVisibleSize，再 clamp。
    ///
    /// 前置条件：`current.width/height > 0` 且 `newScale ≥ 1`（调用方错误不防御——YAGNI）。
    ///
    /// - Parameters:
    ///   - current: 当前可见 rect（图像像素空间）。
    ///   - cursor: 光标位置（图像像素坐标）。
    ///   - imageSize: 屏捕获图像尺寸（像素）。
    ///   - newScale: 新缩放倍数（≥ 1）。
    /// - Returns: 新缩放下的可见 rect（图像像素空间）。
    public static func zoomedVisibleRect(current: CGRect, cursor: CGPoint, imageSize: CGSize, newScale: CGFloat) -> CGRect {
        let t = CGPoint(x: (cursor.x - current.minX) / current.width,
                        y: (cursor.y - current.minY) / current.height)
        let newSize = CGSize(width: imageSize.width / newScale, height: imageSize.height / newScale)
        let desired = CGPoint(x: cursor.x - t.x * newSize.width,
                              y: cursor.y - t.y * newSize.height)
        let origin = clampedOrigin(desired: desired, imageSize: imageSize, visibleSize: newSize)
        return CGRect(origin: origin, size: newSize)
    }

    /// origin clamp：把期望 origin 限制在 [(0,0), imageSize − visibleSize]。
    ///
    /// - Parameters:
    ///   - desired: 期望 origin。
    ///   - imageSize: 图像尺寸（像素）。
    ///   - visibleSize: 可见 rect 尺寸（像素）。
    /// - Returns: clamp 后的 origin。
    public static func clampedOrigin(desired: CGPoint, imageSize: CGSize, visibleSize: CGSize) -> CGPoint {
        CGPoint(x: min(max(desired.x, 0), imageSize.width - visibleSize.width),
                y: min(max(desired.y, 0), imageSize.height - visibleSize.height))
    }

    /// 视图坐标 → 图像坐标（**y 翻转唯一出处**）。
    ///
    /// imageX = vis.minX + (viewPoint.x / viewSize.width) × vis.width
    /// imageY = vis.maxY − (viewPoint.y / viewSize.height) × vis.height
    ///
    /// - Parameters:
    ///   - viewPoint: 视图点坐标。
    ///   - viewSize: 视图尺寸。
    ///   - visibleRect: 当前可见 rect（图像像素空间）。
    /// - Returns: 对应图像点（像素坐标，原点左上）。
    public static func viewToImage(viewPoint: CGPoint, viewSize: CGSize, visibleRect: CGRect) -> CGPoint {
        CGPoint(x: visibleRect.minX + (viewPoint.x / viewSize.width) * visibleRect.width,
                y: visibleRect.maxY - (viewPoint.y / viewSize.height) * visibleRect.height)
    }

    /// 图像坐标 → 视图坐标（`viewToImage` 之逆）。
    ///
    /// viewX = (imagePoint.x − vis.minX) / vis.width × viewSize.width
    /// viewY = (vis.maxY − imagePoint.y) / vis.height × viewSize.height
    ///
    /// - Parameters:
    ///   - imagePoint: 图像点（像素坐标，原点左上）。
    ///   - viewSize: 视图尺寸。
    ///   - visibleRect: 当前可见 rect（图像像素空间）。
    /// - Returns: 对应视图点坐标。
    public static func imageToView(imagePoint: CGPoint, viewSize: CGSize, visibleRect: CGRect) -> CGPoint {
        CGPoint(x: (imagePoint.x - visibleRect.minX) / visibleRect.width * viewSize.width,
                y: (visibleRect.maxY - imagePoint.y) / visibleRect.height * viewSize.height)
    }
}