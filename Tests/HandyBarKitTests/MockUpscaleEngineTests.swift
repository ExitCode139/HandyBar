import XCTest
import ImageIO
import HandyBarKit

final class MockUpscaleEngineTests: XCTestCase {
    /// Hand-rolled 1×1 opaque red PNG (synthetic, license-clean).
    private static let png1x1Base64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP4z8DwHwAFAAH/VscvDQAAAABJRU5ErkJggg=="

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("handybar-mock-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func pixelSize(of url: URL) throws -> (width: Int, height: Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (image.width, image.height)
    }

    func test_upscale_1x1_to_4x4_png() async throws {
        let dir = try makeTempDir()
        let input = dir.appendingPathComponent("in.png")
        let data = try XCTUnwrap(Data(base64Encoded: Self.png1x1Base64))
        try data.write(to: input)
        let output = dir.appendingPathComponent("out.png")

        let result = try await MockUpscaleEngine().upscale(input: input, scale: 4, modelID: "mock", output: output)

        XCTAssertEqual(result, output)
        let size = try pixelSize(of: result)
        XCTAssertEqual(size.width, 4)
        XCTAssertEqual(size.height, 4)
    }

    func test_txt_input_throws_unsupported_format() async throws {
        let dir = try makeTempDir()
        let input = dir.appendingPathComponent("notes.txt")
        try "not an image".write(to: input, atomically: true, encoding: .utf8)
        let output = dir.appendingPathComponent("out.png")

        do {
            _ = try await MockUpscaleEngine().upscale(input: input, scale: 4, modelID: "mock", output: output)
            XCTFail("expected .unsupportedFormat to be thrown")
        } catch let error as UpscaleError {
            guard case .unsupportedFormat(let url) = error else {
                return XCTFail("expected .unsupportedFormat, got \(error)")
            }
            XCTAssertEqual(url, input)
        }
    }
}
