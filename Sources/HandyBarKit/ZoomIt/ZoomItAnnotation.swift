import CoreGraphics

/// ZoomIt 标注工具（T1）：画笔 / 箭头 / 矩形。
/// rawValue = 1/2/3，对应提示条按键「1/2/3 切工具」（T3 消费）。
public enum ZoomItAnnotationTool: Int, CaseIterable {
    case pen = 1
    case arrow = 2
    case rectangle = 3
}

/// ZoomIt 单条标注（纯值存储，无行为 → 无专属测试，A1 如实）。
///
/// `points` 语义由 `tool` 决定（画笔 = 折线采样点列；箭头 = 起终点；矩形 = 对角两点），
/// 坐标为图像像素空间（冻结捕获帧），由 T2 渲染层经 `ZoomItGeometry.imageToView` 换算消费。
public struct ZoomItAnnotation {
    public let tool: ZoomItAnnotationTool
    public let points: [CGPoint]

    public init(tool: ZoomItAnnotationTool, points: [CGPoint]) {
        self.tool = tool
        self.points = points
    }
}