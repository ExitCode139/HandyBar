import XCTest
import HandyBarKit

/// ⑮ KeyboardManager Kit 映射引擎测试（计划 Task 1 Step 1，15 测，全部精确断言）。
/// UserDefaults 用每测试唯一 suite 名 + tearDown 清理（沿 repo 惯例：
/// ColorHistoryStoreTests/TextHistoryStoreTests 形态）；RemapStore 可注入 defaults。
final class KeyboardManagerRemapTests: XCTestCase {
    private var suiteName = ""
    private var defaults = UserDefaults.standard   // setUp 里换真实 suite

    override func setUp() {
        super.setUp()
        suiteName = "test.keyboardmanager.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // 1. 合法规则：非 nil 且字段回读相等
    func test_valid_rule_accepted() {
        let rule = RemapRule(sourceKeyCode: 0, targetKeyCode: 26)
        XCTAssertNotNil(rule)
        XCTAssertEqual(rule?.sourceKeyCode, 0)
        XCTAssertEqual(rule?.targetKeyCode, 26)
    }
    // 2. 自映射拒绝（source == target）
    func test_self_mapping_rejected() {
        XCTAssertNil(RemapRule(sourceKeyCode: 8, targetKeyCode: 8))
    }
    // 3. keyCode 越界域拒绝（负数 / >127 / Int.max）；边界 0 与 127 合法
    func test_out_of_range_rejected() {
        XCTAssertNil(RemapRule(sourceKeyCode: -1, targetKeyCode: 0))
        XCTAssertNil(RemapRule(sourceKeyCode: 0, targetKeyCode: -1))
        XCTAssertNil(RemapRule(sourceKeyCode: 128, targetKeyCode: 0))
        XCTAssertNil(RemapRule(sourceKeyCode: 0, targetKeyCode: 128))
        XCTAssertNil(RemapRule(sourceKeyCode: Int.max, targetKeyCode: 0))
        // 边界：(0, 0) 因自映射 nil；(0, 127) 与 (127, 0) 合法
        XCTAssertNil(RemapRule(sourceKeyCode: 0, targetKeyCode: 0))
        XCTAssertNotNil(RemapRule(sourceKeyCode: 0, targetKeyCode: 127))
        XCTAssertNotNil(RemapRule(sourceKeyCode: 127, targetKeyCode: 0))
    }
    // 4. 查表命中/未命中：8→26 表 lookup(8)==26、lookup(9)==nil；空表 lookup(0)==nil
    func test_lookup_hit_and_miss() {
        let table = RemapTable(rules: [RemapRule(sourceKeyCode: 8, targetKeyCode: 26)!])
        XCTAssertEqual(table.lookup(keyCode: 8), 26)
        XCTAssertNil(table.lookup(keyCode: 9))
        XCTAssertNil(RemapTable(rules: []).lookup(keyCode: 0))
    }
    // 5. 重复源拒绝：已含源 8 的表 adding 源 8 → nil；不同源成功且 rules.count +1
    func test_adding_duplicate_source_rejected() {
        let table = RemapTable(rules: [RemapRule(sourceKeyCode: 8, targetKeyCode: 26)!])
        XCTAssertNil(table.adding(RemapRule(sourceKeyCode: 8, targetKeyCode: 26)!))
        let added = table.adding(RemapRule(sourceKeyCode: 9, targetKeyCode: 26)!)
        XCTAssertNotNil(added)
        XCTAssertEqual(added?.rules.count, 2)
    }
    // 6. validating init 拒绝重复源；无重复 → 非 nil 且 rules 保序
    func test_validating_init_rejects_duplicate_sources() {
        XCTAssertNil(RemapTable(validating: [RemapRule(sourceKeyCode: 8, targetKeyCode: 26)!,
                                             RemapRule(sourceKeyCode: 8, targetKeyCode: 27)!]))
        let table = RemapTable(validating: [RemapRule(sourceKeyCode: 9, targetKeyCode: 26)!,
                                            RemapRule(sourceKeyCode: 8, targetKeyCode: 27)!])
        XCTAssertNotNil(table)
        XCTAssertEqual(table?.rules, [RemapRule(sourceKeyCode: 9, targetKeyCode: 26)!,
                                      RemapRule(sourceKeyCode: 8, targetKeyCode: 27)!])
    }
    // 7. 删除规则：lookup(8)==nil 且其余保留；无匹配（99）→ Equatable-self
    func test_removing_rule() {
        let table = RemapTable(rules: [RemapRule(sourceKeyCode: 8, targetKeyCode: 26)!,
                                       RemapRule(sourceKeyCode: 9, targetKeyCode: 27)!])
        let removed = table.removing(sourceKeyCode: 8)
        XCTAssertNil(removed.lookup(keyCode: 8))
        XCTAssertEqual(removed.lookup(keyCode: 9), 27)
        XCTAssertEqual(removed.rules.count, 1)
        XCTAssertEqual(table.removing(sourceKeyCode: 99), table)
    }
    // 8. 保留键冲突：源 8+6 → [6, 8]（升序去重）；含 8 → [8]；空表/非保留（0）→ []
    func test_conflicts_with_reserved_keys() {
        let both = RemapTable(rules: [RemapRule(sourceKeyCode: 8, targetKeyCode: 26)!,
                                      RemapRule(sourceKeyCode: 6, targetKeyCode: 27)!])
        XCTAssertEqual(both.conflictsWithReservedKeys(), [6, 8])
        let onlyEight = RemapTable(rules: [RemapRule(sourceKeyCode: 8, targetKeyCode: 26)!])
        XCTAssertEqual(onlyEight.conflictsWithReservedKeys(), [8])
        XCTAssertEqual(RemapTable(rules: []).conflictsWithReservedKeys(), [])
        let zero = RemapTable(rules: [RemapRule(sourceKeyCode: 0, targetKeyCode: 26)!])
        XCTAssertEqual(zero.conflictsWithReservedKeys(), [])
    }
    // 9. ReservedKeys 钉值：⌥⇧C/O/M/Z/L 源键（Events.h kVK_ANSI_C=8/O=31/M=46/Z=6/L=37）
    func test_reserved_keys_pinned_values() {
        XCTAssertEqual(ReservedKeys.hotKeyKeyCodes, [8, 31, 46, 6, 37])
    }
    // 10. KeyName 字母/数字（Events.h 钉值；勘误 2026-12-24：24="=" / 26="7"）
    func test_key_name_letters_and_digits() {
        XCTAssertEqual(KeyName.name(for: 0), "A")
        XCTAssertEqual(KeyName.name(for: 6), "Z")
        XCTAssertEqual(KeyName.name(for: 25), "9")
        XCTAssertEqual(KeyName.name(for: 24), "=")
        XCTAssertEqual(KeyName.name(for: 26), "7")
        XCTAssertEqual(KeyName.name(for: 29), "0")
    }
    // 11. KeyName 特殊键
    func test_key_name_specials() {
        XCTAssertEqual(KeyName.name(for: 36), "Return")
        XCTAssertEqual(KeyName.name(for: 49), "Space")
        XCTAssertEqual(KeyName.name(for: 51), "Delete")
        XCTAssertEqual(KeyName.name(for: 53), "Escape")
        XCTAssertEqual(KeyName.name(for: 48), "Tab")
    }
    // 12. KeyName 未知 → nil（255 域外 / -1 负数 / 127 不在表内——Events.h 最大 126）
    func test_key_name_unknown_nil() {
        XCTAssertNil(KeyName.name(for: 255))
        XCTAssertNil(KeyName.name(for: -1))
        XCTAssertNil(KeyName.name(for: 127))
    }
    // 13. 存储 JSON 往返：save 后同 defaults 新 store loadTable() Equatable 原表
    func test_store_json_round_trip() {
        let table = RemapTable(rules: [RemapRule(sourceKeyCode: 8, targetKeyCode: 26)!,
                                       RemapRule(sourceKeyCode: 0, targetKeyCode: 26)!])
        let store = RemapStore(userDefaults: defaults)
        store.saveTable(table)
        XCTAssertEqual(RemapStore(userDefaults: defaults).loadTable(), table)
    }
    // 14. 坏数据防御：错类型（String）/ 错类型 JSON（rules 应为数组）→ 空表不 crash
    func test_store_corrupt_data_yields_empty_table() {
        defaults.set("not json", forKey: RemapStore.tableKey)
        XCTAssertEqual(RemapStore(userDefaults: defaults).loadTable(), RemapTable(rules: []))
        let wrongTypeJSON = Data("{\"rules\": \"x\"}".utf8)
        defaults.set(wrongTypeJSON, forKey: RemapStore.tableKey)
        XCTAssertEqual(RemapStore(userDefaults: defaults).loadTable(), RemapTable(rules: []))
    }
    // 15. 启用状态：新 suite 默认 false（安全默认，Review Focus 6）；false→true→false 持久
    func test_enabled_defaults_false_and_persists() {
        let store = RemapStore(userDefaults: defaults)
        XCTAssertFalse(store.isEnabled)
        store.isEnabled = true
        XCTAssertTrue(RemapStore(userDefaults: defaults).isEnabled)
        store.isEnabled = false
        XCTAssertFalse(RemapStore(userDefaults: defaults).isEnabled)
    }
}