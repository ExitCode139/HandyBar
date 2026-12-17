import CoreGraphics
import Foundation   // Data/CFData（CGDataProvider 缓冲持有）

/// PowerOCR 诚实错误（A1）：捕获/转换失败与识别失败如实上报，不伪造文本。
public enum OCRError: Error, Equatable {
    /// 捕获/CGImage 转换失败（控制器侧判定：区域空、像素读取失败、CGImage 构造失败）。
    case captureFailed
    /// 识别失败（引擎抛错/控制器映射 Vision 失败）。
    case recognitionFailed
}

/// 识别引擎抽象（沿 ColorCaptureEngine 先例的测试缝）：控制器与覆盖窗只依赖本协议。
/// 真实实现（Task 5）：VisionOCREngine（app target，Vision .accurate）；
/// 测试实现：MockOCREngine。
/// 无 Sendable 约束——控制器 MainActor Task 内调用，Vision async perform 自身
/// 不阻塞调用方；并发形态如 Swift 6 严格检查报错按错最小处理并记录偏差
/// （当前项目 SWIFT_VERSION=5.0，无严格并发检查）。
public protocol OCREngine {
    /// 识别图像中的文本；失败抛出（引擎侧 OCRError.recognitionFailed 或原样传播）。
    func recognize(_ image: CGImage) async throws -> String
}

/// CapturedRegion（行主序 RGBA，CG y 向下）→ CGImage 纯函数。
public enum OCRImage {
    /// 捕获区域 → CGImage；width/height ≤ 0 或 pixels.count ≠ width*height → nil
    /// （计数防御防越界读，沿 CapturedRegion「畸形构造引擎侧防御」不变量）。
    ///
    /// ## SDK 核实结论（2026-12-17，MacOSX26.2 SDK 头文件 + 实证探针，Review Focus 4）
    /// - **构造 API**：Swift `CGImage(width:height:bitsPerComponent:bitsPerPixel:bytesPerRow:
    ///   space:bitmapInfo:provider:decode:shouldInterpolate:intent:)`——C 头 `CGImageCreate`
    ///   （CGImage.h:106）。**不用 CGBitmapContextCreate**：实证其对 alphaLast 非预乘
    ///   CREATE-FAILED（0x2003/0x3 均拒），且 alphaLast 源画回任何 context 均有损
    ///   （连不透明像素通道都错乱）——故往返仲裁走 dataProvider 直读而非画回路径。
    /// - **bitmapInfo = 0x2003**：`CGImageAlphaInfo.last | CGImageByteOrderInfo.order32Little`
    ///   - `kCGImageAlphaLast`（CGImage.h:26，注释 "For example, non-premultiplied RGBA"，raw=3）
    ///     ——非预乘：a=0 像素 RGB 不被清零；
    ///   - `kCGImageByteOrder32Little`（CGImage.h CGImageByteOrderInfo，= 2<<12 = 0x2000；
    ///     旧全局名 kCGBitmapByteOrder32Little 已 soft-deprecated，替换名即本名）。
    /// - **打包**：8bpc RGBA / 32bpp / bytesPerRow = width*4；色彩空间 DeviceRGB
    ///   （原始值无色彩管理——沿设计 §7.5 裁决）。
    /// - **生命周期**：`CGDataProvider(data:)` 持有 CFData 副本（Data→CFData 桥接 retain），
    ///   image 引用该缓冲，无悬垂（region.pixels 后续变更亦不影响 image）。
    public static func cgImage(from region: CapturedRegion) -> CGImage? {
        guard region.width > 0, region.height > 0,
              region.pixels.count == region.width * region.height else { return nil }
        // 逐像素铺字节（r,g,b,a 行主序）——不依赖 RGBA 结构体内存布局假设
        var bytes = [UInt8](repeating: 0, count: region.width * region.height * 4)
        for (i, p) in region.pixels.enumerated() {
            bytes[i << 2] = p.r
            bytes[(i << 2) + 1] = p.g
            bytes[(i << 2) + 2] = p.b
            bytes[(i << 2) + 3] = p.a
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: region.width, height: region.height,
                       bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: region.width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue:
                           CGImageAlphaInfo.last.rawValue | CGImageByteOrderInfo.order32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }
}