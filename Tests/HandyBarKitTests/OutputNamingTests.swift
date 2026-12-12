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
}
