import XCTest
import HandyBarKit

final class OutputNamingTests: XCTestCase {
    func test_output_naming() {
        let out = OutputNaming.outputURL(for: URL(fileURLWithPath: "/tmp/photo.png"), scale: 4, modelID: "x4plus", targetFormat: "png")
        XCTAssertEqual(out.lastPathComponent, "photo_handybar_4x_x4plus.png")
    }
    func test_output_naming_other_format() {
        let out = OutputNaming.outputURL(for: URL(fileURLWithPath: "/tmp/a.jpeg"), scale: 2, modelID: "x4v3", targetFormat: "webp")
        XCTAssertEqual(out.lastPathComponent, "a_handybar_2x_x4v3.webp")
    }
    func test_collision_appends_numeric_suffix() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("handybar-naming-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let input = dir.appendingPathComponent("photo.png")
        try Data().write(to: input)
        let target = dir.appendingPathComponent("photo_handybar_4x_x4plus.png")
        try Data().write(to: target) // 已存在 → 应得 -1 后缀
        let out = OutputNaming.outputURL(for: input, scale: 4, modelID: "x4plus", targetFormat: "png")
        XCTAssertEqual(out.lastPathComponent, "photo_handybar_4x_x4plus-1.png")
    }
}
