import Foundation

/// ⑯ D8 启发式身份（四元组）。title 可能空/重名 → 撤销 key 错窗恢复低概率——
/// 文档化不承诺（`window-manager.help.identity` 文案，Review Focus 9）；
/// index 分量保证快照内唯一（List 行稳定性）。
public struct WindowIdentityKey: Hashable, Equatable, Sendable {
    public let pid: Int32
    public let title: String
    public let subrole: String?
    public let index: Int

    public init(pid: Int32, title: String, subrole: String?, index: Int) {
        self.pid = pid
        self.title = title
        self.subrole = subrole
        self.index = index
    }
}