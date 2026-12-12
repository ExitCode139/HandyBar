import XCTest
import HandyBarKit

final class SettingsStoreTests: XCTestCase {
    func test_defaults() {
        let d = UserDefaults(suiteName: "test.defaults.\(UUID().uuidString)")!
        let s = SettingsStore(userDefaults: d)
        XCTAssertFalse(s.launchAtLogin); XCTAssertTrue(s.showMenuBarIcon); XCTAssertFalse(s.autoUpdate)
    }
    func test_persistence_across_instances() {
        let name = "test.persist.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        SettingsStore(userDefaults: d).showMenuBarIcon = false
        XCTAssertFalse(SettingsStore(userDefaults: d).showMenuBarIcon)
        d.removePersistentDomain(forName: name)
    }
}
