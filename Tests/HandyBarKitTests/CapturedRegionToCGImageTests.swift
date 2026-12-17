import XCTest
import CoreGraphics
import HandyBarKit

/// OCRImage.cgImage(from:) 测试（T2 brief Step 1）：尺寸匹配 / 字节精确往返
/// （仲裁）/ 空区域 nil / alpha 保留（a=0 RGB 不被预乘清零）/ bitmapInfo 声明。
///
/// **往返仲裁方式说明（SDK 实证裁决，Review Focus 4）**：brief 草图的
/// 「画回同布局 CGBitmapContext」在 SDK 现实下不可行——CGBitmapContextCreate
/// 拒绝 alphaLast 非预乘（实证 CREATE-FAILED），且 alphaLast 源画回任何
/// context 均有损（实证：连不透明像素通道都错乱）。故仲裁改为**直读
/// CGImage 实际引用的 dataProvider 缓冲**逐字节比对——这正是下游（Vision）
/// 消费的同一份字节，仲裁力不低于画回路径。
final class CapturedRegionToCGImageTests: XCTestCase {
    /// 像素数组构造 CapturedRegion（origin 与转换无关，钉 0）。
    private func region(width: Int, height: Int, _ pixels: [RGBA]) -> CapturedRegion {
        CapturedRegion(pixels: pixels, width: width, height: height,
                       originX: 0, originY: 0)
    }

    /// 读回 CGImage 实际引用的字节（dataProvider → CFData → 逐字节）。
    private func imageBytes(_ image: CGImage) throws -> [UInt8] {
        let data = try XCTUnwrap(image.dataProvider?.data)
        let cfData = data as CFData
        let ptr = try XCTUnwrap(CFDataGetBytePtr(cfData))
        let length = CFDataGetLength(cfData)
        return Array(UnsafeBufferPointer(start: ptr, count: length))
    }

    // 1. 尺寸匹配：2×3 区域 → width 2 height 3；8bpc/32bpp/bytesPerRow=width*4
    func test_dimensions_and_packing_match_region() throws {
        let region = region(width: 2, height: 3,
                            Array(repeating: RGBA(r: 9, g: 8, b: 7, a: 255), count: 6))
        let image = try XCTUnwrap(OCRImage.cgImage(from: region))
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.height, 3)
        XCTAssertEqual(image.bitsPerComponent, 8)
        XCTAssertEqual(image.bitsPerPixel, 32)
        XCTAssertEqual(image.bytesPerRow, 8)   // width*4 = 2*4
    }

    // 2. 字节精确往返（仲裁）：已知像素图案（含 a=0 非零 RGB、高位值、半透明）
    //    → cgImage → 直读 dataProvider 字节 → 逐字节相等。
    //    仲裁力：预乘清零/通道重排/截断/填充任何一项都会破坏逐字节相等。
    func test_known_pattern_round_trips_byte_exact() throws {
        let pattern: [RGBA] = [
            RGBA(r: 0x11, g: 0x22, b: 0x33, a: 0x00),   // 透明但 RGB 非零
            RGBA(r: 0x44, g: 0x55, b: 0x66, a: 0xFF),   // 不透明
            RGBA(r: 0x00, g: 0x00, b: 0x00, a: 0x80),   // 半透明黑
            RGBA(r: 0xFF, g: 0x7F, b: 0x01, a: 0xFE),   // 高位值近全透明
            RGBA(r: 0x80, g: 0x80, b: 0x80, a: 0x01),   // 中间值微透明
            RGBA(r: 0xAB, g: 0xCD, b: 0xEF, a: 0x00),   // 透明非零 RGB
        ]
        let image = try XCTUnwrap(OCRImage.cgImage(from: region(width: 2, height: 3, pattern)))
        let expected: [UInt8] = pattern.flatMap { [$0.r, $0.g, $0.b, $0.a] }
        XCTAssertEqual(try imageBytes(image), expected)
    }

    // 3. 空区域 → nil：width ≤ 0 / height ≤ 0；防御：pixels.count ≠ width*height → nil
    func test_empty_or_malformed_region_returns_nil() {
        XCTAssertNil(OCRImage.cgImage(from: region(width: 0, height: 3, [])))
        XCTAssertNil(OCRImage.cgImage(from: region(width: 2, height: 0, [])))
        XCTAssertNil(OCRImage.cgImage(from: region(width: -1, height: 2, [])))
        XCTAssertNil(OCRImage.cgImage(from: region(width: 2, height: 2,
                                                   [RGBA(r: 0, g: 0, b: 0, a: 255)])))
    }

    // 4. alpha 保留：a=0 像素往返后仍 a=0 且 RGB 原样（非预乘声明——不被预乘清零）
    func test_transparent_pixels_keep_alpha_and_rgb_unpremultiplied() throws {
        let pattern: [RGBA] = [
            RGBA(r: 0xDE, g: 0xAD, b: 0xBE, a: 0x00),
            RGBA(r: 0x01, g: 0x02, b: 0x03, a: 0x00),
        ]
        let image = try XCTUnwrap(OCRImage.cgImage(from: region(width: 2, height: 1, pattern)))
        XCTAssertEqual(try imageBytes(image),
                       [0xDE, 0xAD, 0xBE, 0x00, 0x01, 0x02, 0x03, 0x00])
    }

    // 5. 声明仲裁：bitmapInfo = kCGImageAlphaLast(3) | kCGImageByteOrder32Little(0x2000)
    //    = 0x2003——非预乘 RGBA、32 位小端（SDK 核实结论锚定测试，见实现注释）
    func test_bitmap_info_declares_alpha_last_non_premultiplied_32little() throws {
        let image = try XCTUnwrap(OCRImage.cgImage(from: region(
            width: 1, height: 1, [RGBA(r: 1, g: 2, b: 3, a: 255)])))
        XCTAssertEqual(image.bitmapInfo.rawValue, 0x2003)
    }
}