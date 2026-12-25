import Foundation

/// ⑯ Window Manager 贴靠目标（设计 §3 D1–D4：左半/右半/最大化）。
/// rawValue 钉死 "leftHalf"/"rightHalf"/"maximize"（Settings/持久化/调试直读）。
public enum SnapTarget: String, Codable, CaseIterable, Sendable {
    case leftHalf
    case rightHalf
    case maximize
}