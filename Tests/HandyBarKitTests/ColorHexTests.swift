import XCTest
import HandyBarKit

/// ColorHex 格式化测试（T2 brief）：`#RRGGBB` 大写 + `#` 前缀，alpha 不参与
/// （设计 §7.5 原始值裁决——hex 只反映 RGB 原始字节）。
final class ColorHexTests: XCTestCase {
    // 1. 常规值：#FF8800（r=255 g=136 b=0 → FF 88 00）
    func test_string_formats_rgb_bytes_as_hex() {
        XCTAssertEqual(ColorHex.string(from: RGBA(r: 255, g: 136, b: 0, a: 255)), "#FF8800")
    }

    // 2. 边界值：黑 / 白（含逐字节补零）
    func test_string_black_and_white() {
        XCTAssertEqual(ColorHex.string(from: RGBA(r: 0, g: 0, b: 0, a: 255)), "#000000")
        XCTAssertEqual(ColorHex.string(from: RGBA(r: 255, g: 255, b: 255, a: 255)), "#FFFFFF")
    }

    // 3. alpha 不参与：a=0 与 a=255 同值；a 不影响输出
    func test_string_ignores_alpha() {
        XCTAssertEqual(ColorHex.string(from: RGBA(r: 255, g: 136, b: 0, a: 0)), "#FF8800")
        XCTAssertEqual(
            ColorHex.string(from: RGBA(r: 18, g: 52, b: 168, a: 0)),
            ColorHex.string(from: RGBA(r: 18, g: 52, b: 168, a: 255))
        )
    }

    // 4. 大写：十六进制位必须是大写 A-F（0xAB/0xCD/0xEF → ABCDEF 而非 abcdef）
    func test_string_uses_uppercase_hex_digits() {
        let hex = ColorHex.string(from: RGBA(r: 0xAB, g: 0xCD, b: 0xEF, a: 255))
        XCTAssertEqual(hex, "#ABCDEF")
        XCTAssertNotEqual(hex, "#abcdef")
    }
}