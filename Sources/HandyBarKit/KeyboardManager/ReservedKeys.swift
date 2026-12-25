import Foundation

/// ⑮ 内置 Carbon 热键源键 keyCode（设计 §4.1/D6；Events.h 钉值，2026-12-24 勘误）。
/// ⌥⇧C / ⌥⇧O / ⌥⇧M / ⌥⇧Z / ⌥⇧L——这些键若被纳入映射表，热键行为改变
/// （tap 改码先于 Carbon 匹配）；UI 显示警告行、允许保存（D6，用户自决）。
/// 实例锚点：HandyBarApp.swift HBPK/HBOC、MouseUtilsSession、ZoomItSession、
/// LauncherSession。
public enum ReservedKeys {
    /// HandyBar 内置 Carbon 热键源键：⌥⇧C / ⌥⇧O / ⌥⇧M / ⌥⇧Z / ⌥⇧L
    /// （kVK_ANSI_C=8 / O=31 / M=46 / Z=6 / L=37，Events.h 钉值）。
    public static let hotKeyKeyCodes: [Int] = [8, 31, 46, 6, 37]
}