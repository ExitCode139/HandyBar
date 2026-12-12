import XCTest
@testable import HandyBarKit

final class HandyBarKitTests: XCTestCase {
    func testPlaceholderVersion() {
        XCTAssertEqual(HandyBarKit.version, "0.1.0")
    }
}