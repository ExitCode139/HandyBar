import XCTest
import HandyBarKit

final class UpdateControllerTests: XCTestCase {
    /// Test double that records how many times `checkForUpdates()` was called.
    /// `@unchecked Sendable` satisfies `UpdateChecking`'s Sendable requirement;
    /// the recorder is only ever touched from the single test thread.
    final class FinalChecker: UpdateChecking, @unchecked Sendable {
        private(set) var callCount = 0
        func checkForUpdates() { callCount += 1 }
    }

    /// The skeleton must not kick off an update check on its own (pins Review Focus #4).
    func test_new_controller_does_not_check_automatically() {
        let checker = FinalChecker()
        _ = UpdateController(checker: checker)
        XCTAssertEqual(checker.callCount, 0)
    }

    /// `checkNow()` forwards straight to the injected checker.
    func test_checkNow_forwards_to_checker() {
        let checker = FinalChecker()
        let controller = UpdateController(checker: checker)
        XCTAssertEqual(checker.callCount, 0)
        controller.checkNow()
        XCTAssertEqual(checker.callCount, 1)
        controller.checkNow()
        XCTAssertEqual(checker.callCount, 2)
    }
}
