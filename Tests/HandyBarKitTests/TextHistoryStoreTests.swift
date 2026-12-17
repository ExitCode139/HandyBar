import XCTest
import HandyBarKit

/// TextHistoryStore 测试（T3 brief Step 1 六路径 + 防御解码）：
/// 上限 32 / 最新在前 / 同文本去重置顶 / clear 幂等 / 重启（新实例读同一
/// suite UserDefaults）保留 / 防御解码（垃圾 → 空；重复/超限解码后去重+截断）。
/// 全部用 suite UserDefaults（每测试唯一名字，tearDown 清理），避免跨测试污染。
/// 差异钉死：store 不做内容校验（空白守卫在控制器，设计 D2）。
@MainActor
final class TextHistoryStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults = UserDefaults.standard   // setUp 里换真实 suite

    override func setUp() {
        super.setUp()
        suiteName = "test.texthistory.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // 1. 空态：新实例历史为空；上限钉死 32
    func test_new_store_is_empty() {
        let store = TextHistoryStore(userDefaults: defaults)
        XCTAssertEqual(store.entries, [])
        XCTAssertEqual(TextHistoryStore.maxEntries, 32)
    }

    // 2. add 最新在前
    func test_add_prepends_newest_first() {
        let store = TextHistoryStore(userDefaults: defaults)
        store.add("hello")
        store.add("world")
        XCTAssertEqual(store.entries, ["world", "hello"])
    }

    // 3. 同文本去重置顶：重复添加已有文本不膨胀历史，只移到最前（精确字符串相等）
    func test_add_same_text_dedups_and_promotes_to_front() {
        let store = TextHistoryStore(userDefaults: defaults)
        store.add("alpha")
        store.add("beta")
        store.add("gamma")
        store.add("alpha")                     // 重复 → 置顶，不膨胀
        XCTAssertEqual(store.entries, ["alpha", "gamma", "beta"])
    }

    // 4. 差异钉死：store 不做内容校验——空串/空白串原样存入（守卫在控制器）
    func test_store_does_not_validate_content() {
        let store = TextHistoryStore(userDefaults: defaults)
        store.add("")
        store.add("   ")
        store.add("识别文本")
        XCTAssertEqual(store.entries, ["识别文本", "   ", ""])
    }

    // 5. 第 33 条截断最旧：上限 32、最新在前、最旧被挤掉
    func test_add_beyond_cap_truncates_oldest() {
        let store = TextHistoryStore(userDefaults: defaults)
        for i in 0...32 {                      // 33 条互异文本
            store.add("text-\(i)")
        }
        XCTAssertEqual(store.entries.count, 32)
        XCTAssertEqual(store.entries.first, "text-32")
        XCTAssertEqual(store.entries.last, "text-1")
        XCTAssertFalse(store.entries.contains("text-0"))   // 最旧被截断
    }

    // 6. clear 幂等 + 持久化（重启后仍为空）
    func test_clear_is_idempotent_and_persists() {
        let store = TextHistoryStore(userDefaults: defaults)
        store.add("hello")
        store.clear()
        XCTAssertEqual(store.entries, [])
        store.clear()                          // 已空再调用安全（幂等）
        store.clear()
        XCTAssertEqual(store.entries, [])
        XCTAssertEqual(TextHistoryStore(userDefaults: defaults).entries, [])
    }

    // 7. 重启保留：新实例读同一 suite UserDefaults；
    //    持久化编码 = JSON 字符串数组（最新在前）
    func test_restart_preserves_history_via_same_suite_defaults() {
        let first = TextHistoryStore(userDefaults: defaults)
        first.add("识别结果一")
        first.add("识别结果二")

        // 编码钉死：JSON 字符串数组、最新在前
        let stored = defaults.data(forKey: "powerocr.history")
        XCTAssertNotNil(stored)
        let texts = (try? JSONDecoder().decode([String].self, from: stored ?? Data())) ?? []
        XCTAssertEqual(texts, ["识别结果二", "识别结果一"])

        // 新实例（模拟重启）：保留且最新在前
        let second = TextHistoryStore(userDefaults: defaults)
        XCTAssertEqual(second.entries, ["识别结果二", "识别结果一"])
    }

    // 8. 防御解码：损坏/遗留值 → 空，绝不 crash
    func test_corrupt_or_legacy_stored_value_decodes_to_empty() {
        // 8a. 非 JSON
        defaults.set(Data("not json".utf8), forKey: "powerocr.history")
        XCTAssertEqual(TextHistoryStore(userDefaults: defaults).entries, [])

        // 8b. 错误类型（非 Data）
        defaults.set("legacy value", forKey: "powerocr.history")
        XCTAssertEqual(TextHistoryStore(userDefaults: defaults).entries, [])
    }

    // 9. 防御解码：重复/超限数据 → 解码后去重 + 截断（对外部篡改/遗留数据鲁棒）
    func test_decode_dedups_and_truncates_stored_history() {
        // 35 条互异 + 末尾 1 条重复 = 36 条（超限且含重复）
        var stored: [String] = (0..<35).map { "text-\($0)" }
        stored.append("text-0")                // 重复条目
        let data = try! JSONEncoder().encode(stored)
        defaults.set(data, forKey: "powerocr.history")

        let entries = TextHistoryStore(userDefaults: defaults).entries
        XCTAssertEqual(entries.count, 32)      // 去重后 35 → 截断至 32
        XCTAssertEqual(entries.first, "text-0")
        XCTAssertEqual(entries.last, "text-31")
        XCTAssertFalse(entries.contains("text-32"))   // 超限尾部被截断
    }
}