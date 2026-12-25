import Foundation

/// ⑮ KeyboardManager 映射表（设计 §4.1；纯值类型，Codable，headless 可测）。
/// 不变量：表内 sourceKeyCode 唯一——重复源在 adding/validating 即拒绝
/// （设计 §4.1「表内源唯一」，计划 Review Focus 2）。
/// Codable 合成 init 非可失败：调用方保证 rules 已验证（RemapStore 防御解码
/// 坏数据回空表兜底）。
public struct RemapTable: Codable, Equatable, Sendable {
    /// 映射规则，保序。
    public let rules: [RemapRule]

    /// 非可失败 init（Codable 合成需要）；调用方保证 rules 已验证。
    public init(rules: [RemapRule]) {
        self.rules = rules
    }

    /// 校验 init：存在重复 sourceKeyCode → nil。
    public init?(validating rules: [RemapRule]) {
        var seen = Set<Int>()
        for rule in rules {
            guard seen.insert(rule.sourceKeyCode).inserted else { return nil }
        }
        self.rules = rules
    }

    /// 命中 → targetKeyCode；未命中 → nil。线性 first(where:)（N 小，钉死语义）。
    public func lookup(keyCode: Int) -> Int? {
        rules.first(where: { $0.sourceKeyCode == keyCode })?.targetKeyCode
    }

    /// 添加一条：重复源 → nil；否则新表（追加保序）。
    public func adding(_ rule: RemapRule) -> RemapTable? {
        guard !rules.contains(where: { $0.sourceKeyCode == rule.sourceKeyCode }) else { return nil }
        return RemapTable(rules: rules + [rule])
    }

    /// 移除一条：无匹配 → self（Equatable）。
    public func removing(sourceKeyCode: Int) -> RemapTable {
        RemapTable(rules: rules.filter { $0.sourceKeyCode != sourceKeyCode })
    }

    /// 与 ReservedKeys.hotKeyKeyCodes 的交集，升序去重（D6 警告用，不阻塞）。
    public func conflictsWithReservedKeys() -> [Int] {
        Set(rules.map(\.sourceKeyCode)).intersection(Set(ReservedKeys.hotKeyKeyCodes)).sorted()
    }
}