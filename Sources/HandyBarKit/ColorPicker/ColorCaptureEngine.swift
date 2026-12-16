import Foundation

/// ColorPicker 模块捕获引擎抽象——控制器与覆盖窗只依赖本协议。
/// 真实实现（Task 5）：SCScreenCaptureEngine（ScreenCaptureKit，app target）；
/// 测试实现：MockColorCaptureEngine。
public protocol ColorCaptureEngine {
    /// 当前是否已获屏幕录制权限（CGPreflightScreenCaptureAccess 语义）。
    var isAuthorized: Bool { get }
    /// 捕获屏幕坐标（CG，y 向下）矩形；失败/越界 → nil。
    /// `screen` = NSScreen 索引（0 起）。
    func captureRect(x: Int, y: Int, width: Int, height: Int, screen: Int) -> CapturedRegion?
}

/// 原始像素值——不做色彩管理（设计 §7.5 原始值裁决）：r/g/b/a 为原始字节，
/// 无任何转换函数；hex 格式化忽略 alpha（见 ColorHex）。
public struct RGBA: Hashable, Sendable {
    public let r, g, b, a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }
}

/// ColorPicker 诚实错误（A1）：权限被拒与捕获失败如实上报，不伪造色值。
public enum ColorPickerError: Error, Equatable {
    /// 捕获失败（引擎返回 nil 或像素读取失败）。
    case captureFailed
    /// 屏幕录制权限被拒（preflight false）——不进覆盖层、不伪造色值。
    case permissionDenied
}

/// 捕获到的矩形区域：行主序像素，**不变量** `pixels.count == width * height`
/// （畸形构造由引擎侧防御，见 MockColorCaptureEngine）。
/// 原点为区域左上角在所在屏幕的 CG 像素坐标（y 向下）。
public struct CapturedRegion: Sendable {
    /// 行主序像素数据，index = y*width+x；CG 语义 y 向下。
    public let pixels: [RGBA]
    public let width: Int
    public let height: Int
    /// 区域左上角在所在屏幕的 CG 像素坐标。
    public let originX: Int
    public let originY: Int

    public init(pixels: [RGBA], width: Int, height: Int,
                originX: Int, originY: Int) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.originX = originX
        self.originY = originY
    }

    /// 读取 (x, y) 处像素（CG 语义，y 向下）；越界 → nil。
    public func pixel(x: Int, y: Int) -> RGBA? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return pixels[y * width + x]
    }
}

/// hex 格式化：`#RRGGBB` 大写、`#` 前缀，alpha 不参与（原始值裁决）。
public enum ColorHex {
    public static func string(from rgba: RGBA) -> String {
        String(format: "#%02X%02X%02X", rgba.r, rgba.g, rgba.b)
    }
}