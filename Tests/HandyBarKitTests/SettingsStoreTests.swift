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

    // MARK: - Task 7: upscaler settings

    func test_upscaler_defaults() {
        let d = UserDefaults(suiteName: "test.upscaler.defaults.\(UUID().uuidString)")!
        let s = SettingsStore(userDefaults: d)
        XCTAssertNil(s.outputDirectoryPath)
        XCTAssertEqual(s.defaultModelID, "x4plus")
        XCTAssertEqual(s.defaultScale, 4)
        XCTAssertEqual(s.defaultOutputFormat, "png")
    }

    func test_upscaler_round_trip_across_instances() {
        let name = "test.upscaler.roundtrip.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        let first = SettingsStore(userDefaults: d)
        first.outputDirectoryPath = "/Users/test/Pictures/upscaled"
        first.defaultModelID = "anime-6b"
        first.defaultScale = 2
        first.defaultOutputFormat = "jpg"

        let second = SettingsStore(userDefaults: d)
        XCTAssertEqual(second.outputDirectoryPath, "/Users/test/Pictures/upscaled")
        XCTAssertEqual(second.defaultModelID, "anime-6b")
        XCTAssertEqual(second.defaultScale, 2)
        XCTAssertEqual(second.defaultOutputFormat, "jpg")
        d.removePersistentDomain(forName: name)
    }

    func test_output_directory_write_back_and_clear() {
        let name = "test.upscaler.writeback.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        let s = SettingsStore(userDefaults: d)
        s.outputDirectoryPath = "/Users/test/out"
        XCTAssertEqual(d.string(forKey: "settings.outputDirectory"), "/Users/test/out")
        // Clearing the directory (nil = write next to input) must remove the key.
        s.outputDirectoryPath = nil
        XCTAssertNil(d.string(forKey: "settings.outputDirectory"))
        d.removePersistentDomain(forName: name)
    }
}
