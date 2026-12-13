import XCTest
import HandyBarKit

/// Input-acceptance rules for the upscaler UI (Task 9): the extension
/// whitelist mirrors the approved drop-zone contract (PNG / JPG / HEIC /
/// TIFF / WebP).
final class UpscaleInputFilterTests: XCTestCase {

    func test_supported_extensions_match_drop_zone_contract() {
        XCTAssertEqual(UpscaleInputFilter.supportedExtensions,
                       ["png", "jpg", "jpeg", "heic", "tiff", "webp"])
    }

    func test_has_supported_extension_is_case_insensitive() {
        XCTAssertTrue(UpscaleInputFilter.hasSupportedExtension(URL(fileURLWithPath: "/tmp/photo.PNG")))
        XCTAssertTrue(UpscaleInputFilter.hasSupportedExtension(URL(fileURLWithPath: "/tmp/photo.jpeg")))
        XCTAssertTrue(UpscaleInputFilter.hasSupportedExtension(URL(fileURLWithPath: "/tmp/photo.Heic")))
        XCTAssertFalse(UpscaleInputFilter.hasSupportedExtension(URL(fileURLWithPath: "/tmp/notes.txt")))
        XCTAssertFalse(UpscaleInputFilter.hasSupportedExtension(URL(fileURLWithPath: "/tmp/no-extension")))
        XCTAssertFalse(UpscaleInputFilter.hasSupportedExtension(URL(fileURLWithPath: "/tmp/photo.mp4")))
    }

    func test_supported_urls_from_preserves_order_and_filters() {
        let urls = [
            URL(fileURLWithPath: "/tmp/a.png"),
            URL(fileURLWithPath: "/tmp/notes.txt"),
            URL(fileURLWithPath: "/tmp/b.webp"),
            URL(fileURLWithPath: "/tmp/no-extension"),
            URL(fileURLWithPath: "/tmp/c.jpg"),
        ]
        let filtered = UpscaleInputFilter.supportedURLs(from: urls)
        XCTAssertEqual(filtered, [
            URL(fileURLWithPath: "/tmp/a.png"),
            URL(fileURLWithPath: "/tmp/b.webp"),
            URL(fileURLWithPath: "/tmp/c.jpg"),
        ])
        XCTAssertEqual(UpscaleInputFilter.supportedURLs(from: []), [])
    }
}