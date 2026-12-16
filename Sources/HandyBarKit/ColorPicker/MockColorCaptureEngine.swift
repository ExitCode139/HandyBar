import Foundation

/// `ColorCaptureEngine` 的测试替身：可配置授权状态与返回区域，
/// 并记录最近一次 captureRect 参数供断言（沿 MockAwakeEngine 先例）。
/// 防御（T2 brief 裁决）：配置的区域若畸形（pixels.count ≠ width*height）
/// → 返回 nil，绝不外泄——下游 pixel()/UI 都假设该不变量成立。
public final class MockColorCaptureEngine: ColorCaptureEngine {
    /// 测试缝：授权状态（CGPreflightScreenCaptureAccess 语义）。默认 false。
    public var isAuthorized = false
    /// 测试缝：captureRect 返回的区域；nil → 返回 nil（捕获失败路径）。
    public var result: CapturedRegion?
    /// 最近一次 captureRect 调用的参数（逐字段断言；防御不吞调用记录）。
    public private(set) var lastCapture: (x: Int, y: Int, width: Int, height: Int, screen: Int)?

    public init() {}

    public func captureRect(x: Int, y: Int, width: Int, height: Int, screen: Int) -> CapturedRegion? {
        lastCapture = (x, y, width, height, screen)
        guard let region = result else { return nil }
        guard region.pixels.count == region.width * region.height else { return nil }
        return region
    }
}