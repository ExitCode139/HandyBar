import Foundation

/// hosts 条目（N1 钉值，计划 §0）：一行 IP + 域名序列（可含内联注释）。
public struct HostsEntry: Hashable, Sendable, Identifiable {
    /// 会话级稳定标识（refresh 重新生成；内容哈希会同形碰撞，弃——N1 钉值）。
    public let id: UUID
    public var ip: String
    public var domains: [String]
    /// 内联注释，含 `#` 原样保留；v1 不可编辑（N1 钉值）。
    public var comment: String?
    /// 原行字节（未编辑 round-trip 用）；新增条目 = ""（N1 钉值）。
    public var raw: String
    /// serialize 决定 canonical vs raw（N1 钉值）。
    public var isEdited: Bool
}

/// 文档分段（N1 钉值）。segments 是写回的唯一事实源：
/// `.verbatim` = 空行/注释行/畸形行——写回字节原样（L3）。
public enum HostsSegment: Sendable {
    case verbatim(String)
    case entry(HostsEntry)
}

/// 解析后的 hosts 文档（N1 钉值）。
public struct HostsDocument: Sendable {
    public var segments: [HostsSegment]

    /// compactMap 派生（N1 钉值）：仅 `.entry` 分段；与 segments 恒一致。
    public var entries: [HostsEntry] {
        segments.compactMap { segment in
            if case .entry(let entry) = segment { return entry }
            return nil
        }
    }
}