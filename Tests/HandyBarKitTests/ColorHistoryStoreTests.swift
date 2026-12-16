import XCTest
import HandyBarKit

/// ColorHistoryStore 测试（设计 D3 + T3 brief Step 1 六例 + 防御解码）：
/// 上限 32 / 最新在前 / 同值去重置顶 / clear 幂等 / 重启（新实例读同一
/// suite UserDefaults）保留。全部用 suite UserDefaults（每测试唯一名字，
/// tearDown 清理），避免跨测试污染。
@MainActor
final class ColorHistoryStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults = UserDefaults.standard   // setUp 里换真实 suite

    override func setUp() {
        super.setUp()
        suiteName = "test.colorhistory.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// 不透明色值速记（a=255；hex 忽略 alpha，去重按完整 RGBA 相等）。
    private func rgba(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> RGBA {
        RGBA(r: r, g: g, b: b, a: 255)
    }

    // 1. 空态：新实例历史为空；上限钉死 32
    func test_new_store_is_empty() {
        let store = ColorHistoryStore(userDefaults: defaults)
        XCTAssertEqual(store.entries, [])
        XCTAssertEqual(ColorHistoryStore.maxEntries, 32)
    }

    // 2. add 最新在前
    func test_add_prepends_newest_first() {
        let store = ColorHistoryStore(userDefaults: defaults)
        store.add(rgba(255, 0, 0))
        store.add(rgba(0, 255, 0))
        XCTAssertEqual(store.entries, [rgba(0, 255, 0), rgba(255, 0, 0)])
    }

    // 3. 同值去重置顶：重复添加已有色不膨胀历史，只移到最前
    func test_add_same_value_dedups_and_promotes_to_front() {
        let store = ColorHistoryStore(userDefaults: defaults)
        let a = rgba(255, 0, 0)
        let b = rgba(0, 255, 0)
        let c = rgba(0, 0, 255)
        store.add(a)
        store.add(b)
        store.add(c)
        store.add(a)                        // 重复 → 置顶，不膨胀
        XCTAssertEqual(store.entries, [a, c, b])
    }

    // 4. 去重按完整 RGBA 相等（alpha 参与）：同 RGB 不同 alpha 不去重
    func test_dedup_compares_full_rgba_including_alpha() {
        let store = ColorHistoryStore(userDefaults: defaults)
        store.add(RGBA(r: 255, g: 0, b: 0, a: 255))
        store.add(RGBA(r: 255, g: 0, b: 0, a: 0))
        XCTAssertEqual(store.entries.count, 2)
    }

    // 5. 第 33 条截断最旧：上限 32、最新在前、最旧被挤掉
    func test_add_beyond_cap_truncates_oldest() {
        let store = ColorHistoryStore(userDefaults: defaults)
        for i in 0...32 {                   // 33 个互异色（r = 0...32）
            store.add(rgba(UInt8(i), 0, 0))
        }
        XCTAssertEqual(store.entries.count, 32)
        XCTAssertEqual(store.entries.first, rgba(32, 0, 0))
        XCTAssertEqual(store.entries.last, rgba(1, 0, 0))
        XCTAssertFalse(store.entries.contains(rgba(0, 0, 0)))   // 最旧被截断
    }

    // 6. clear 幂等 + 持久化（重启后仍为空）
    func test_clear_is_idempotent_and_persists() {
        let store = ColorHistoryStore(userDefaults: defaults)
        store.add(rgba(1, 2, 3))
        store.clear()
        XCTAssertEqual(store.entries, [])
        store.clear()                      // 已空再调用安全（幂等）
        store.clear()
        XCTAssertEqual(store.entries, [])
        XCTAssertEqual(ColorHistoryStore(userDefaults: defaults).entries, [])
    }

    // 7. 重启保留：新实例读同一 suite UserDefaults；
    //    持久化编码 = JSON 字符串数组 ["#RRGGBB", ...]（大写 hex，最新在前）
    func test_restart_preserves_history_via_same_suite_defaults() {
        let first = ColorHistoryStore(userDefaults: defaults)
        first.add(rgba(255, 136, 0))
        first.add(rgba(18, 52, 168))

        // 编码钉死：JSON 字符串数组、大写 #RRGGBB、最新在前
        let stored = defaults.data(forKey: "colorpicker.history")
        XCTAssertNotNil(stored)
        let hexes = (try? JSONDecoder().decode([String].self, from: stored ?? Data())) ?? []
        XCTAssertEqual(hexes, ["#1234A8", "#FF8800"])

        // 新实例（模拟重启）：保留且最新在前
        let second = ColorHistoryStore(userDefaults: defaults)
        XCTAssertEqual(second.entries, [rgba(18, 52, 168), rgba(255, 136, 0)])
    }

    // 8. 防御解码：损坏/遗留值 → 空，绝不 crash
    func test_corrupt_or_legacy_stored_value_decodes_to_empty() {
        // 8a. 非 JSON
        defaults.set(Data("not json".utf8), forKey: "colorpicker.history")
        XCTAssertEqual(ColorHistoryStore(userDefaults: defaults).entries, [])

        // 8b. 错误类型（非 Data）
        defaults.set("legacy value", forKey: "colorpicker.history")
        XCTAssertEqual(ColorHistoryStore(userDefaults: defaults).entries, [])

        // 8c. 数组内任一非法 hex 条目 → 整体为空（损坏 → 空）
        let corrupt = try! JSONEncoder().encode(["#FF8800", "not-a-color", "#12"])
        defaults.set(corrupt, forKey: "colorpicker.history")
        XCTAssertEqual(ColorHistoryStore(userDefaults: defaults).entries, [])
    }
}