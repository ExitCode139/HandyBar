import Foundation

/// ⑮ KeyboardManager 映射规则（设计 §4.1；纯值类型，Codable，headless 可测）。
/// key→key 纯键码映射（设计 D2 方案 A）：源 keyCode → 目标 keyCode，无修饰条件。
/// 校验钉死：自映射拒绝；keyCode 合法域 0...127（CGEventTypes 虚拟键码域）
/// 越界拒绝——计划 Review Focus 1/4。
public struct RemapRule: Codable, Equatable, Sendable {
    /// 源键虚拟键码（Events.h kVK_* 域）。
    public let sourceKeyCode: Int
    /// 目标键虚拟键码（tap 命中 → 原位改码，设计 D2）。
    public let targetKeyCode: Int

    /// 可失败 init：自映射（source == target）或任一 keyCode 越出 0...127 → nil。
    public init?(sourceKeyCode: Int, targetKeyCode: Int) {
        guard sourceKeyCode != targetKeyCode,
              (0...127).contains(sourceKeyCode),
              (0...127).contains(targetKeyCode) else { return nil }
        self.sourceKeyCode = sourceKeyCode
        self.targetKeyCode = targetKeyCode
    }
}