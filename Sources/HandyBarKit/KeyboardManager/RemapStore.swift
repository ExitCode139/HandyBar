import Foundation

/// ⑮ KeyboardManager 持久化 store（设计 D4/§4.1；UserDefaults JSON，沿
/// ColorHistoryStore/TextHistoryStore 先例：可注入 defaults + 防御解码）。
/// 防御解码：缺失/坏数据（错类型/非 JSON/类型不符）→ 空表，绝不 crash
/// （计划 Review Focus 3）。静默回退不日志——沿 ColorHistoryStore/
/// TextHistoryStore 先例（两者解码失败均静默）；Kit 层 Foundation-only。
public final class RemapStore {
    /// 映射表 JSON Data 键。
    public static let tableKey = "keyboardmanager.table"
    /// 重映射总开关键（Bool，默认 false——安全默认，计划 Review Focus 6）。
    public static let enabledKey = "keyboardmanager.enabled"

    private let userDefaults: UserDefaults

    /// 注入 UserDefaults（测试用 suite，沿 ColorHistoryStore 先例）。
    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    /// 读映射表：缺失/坏数据 → 空表（防御解码，不 crash）。
    public func loadTable() -> RemapTable {
        guard let data = userDefaults.data(forKey: Self.tableKey),
              let table = try? JSONDecoder().decode(RemapTable.self, from: data) else {
            return RemapTable(rules: [])
        }
        return table
    }

    /// 持久化映射表（JSON Data）。
    public func saveTable(_ table: RemapTable) {
        guard let data = try? JSONEncoder().encode(table) else { return }
        userDefaults.set(data, forKey: Self.tableKey)
    }

    /// 重映射总开关（UserDefaults Bool；缺键 → false 天然，安全默认）。
    /// 注：类计算属性 setter 天然 nonmutating（`nonmutating` 关键字仅限值
    /// 类型，计划 Interfaces 块签名按语义落地）。
    public var isEnabled: Bool {
        get { userDefaults.bool(forKey: Self.enabledKey) }
        set { userDefaults.set(newValue, forKey: Self.enabledKey) }
    }
}