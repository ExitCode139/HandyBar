import Foundation

/// ⑯ app 胶水从 AX 构建的纯数据快照（设计 §3 字段表 + plan 增补 index/degraded——
/// D7「读超时行标灰」需要 degraded 标志、D8 key 四元组需要 index；两字段皆纯数据，
/// 不破 D11 纯度；评审项）。
public struct WindowSnapshot: Identifiable, Equatable, Sendable {
    public let pid: Int32
    public let appName: String
    /// 空字符串 = 无标题（UI 兜底「(无标题)」+ index）。
    public let title: String
    /// nil = 读失败/缺失（degraded 语境见 degraded）。
    public let subrole: String?
    public let frame: SnapFrame
    /// 目标 app 窗口数组内枚举序号（identityKey 分量；快照内唯一——List 行稳定性保证）。
    public let index: Int
    /// true = 几何属性读失败的降级行（D7/R5：UI 标灰 + 按钮禁用）。默认 false。
    public let degraded: Bool

    public init(pid: Int32, appName: String, title: String, subrole: String?,
                frame: SnapFrame, index: Int, degraded: Bool = false) {
        self.pid = pid
        self.appName = appName
        self.title = title
        self.subrole = subrole
        self.frame = frame
        self.index = index
        self.degraded = degraded
    }

    /// 启发式身份（D8）；同时作 Identifiable id（index 保证快照内唯一）。
    public var identityKey: WindowIdentityKey {
        WindowIdentityKey(pid: pid, title: title, subrole: subrole, index: index)
    }

    public var id: WindowIdentityKey { identityKey }
}

/// 纯函数：subrole == "AXStandardWindow"（kAXStandardWindowSubrole 字符串；
/// 排 dialog/panel，Amethyst shouldBeManaged 先例）。nil / "" / 其他 → false。
public func isStandardWindow(subrole: String?) -> Bool {
    subrole == "AXStandardWindow"
}