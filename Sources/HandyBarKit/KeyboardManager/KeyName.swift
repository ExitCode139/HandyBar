import Foundation

/// ⑮ keyCode → 显示名（设计 §4.1；纯函数，headless 可测）。
/// 全部键码值以 Events.h 实际值为准（Carbon HIToolbox Events.h，2026-12-24
/// 勘误路径）：字母 A-Z / 数字 0-9 / 符号 / 特殊键 / 方向键 / 修饰键 / F 键
/// 共 87 项（设计「~80 项」）；未知 keyCode → nil → UI 兜底 "KeyCode N"。
public enum KeyName {
    private static let names: [Int: String] = [
        // 字母（Events.h kVK_ANSI_*；注意非连续区段：L=37/M=46/O=31/P=35/U=32/I=34/J=38/K=40/N=45）
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M",
        // 数字行（美标布局：注意 6=22 在 5=23 之前，US 物理序）
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 26: "7", 28: "8", 25: "9", 29: "0",
        // 符号键
        24: "=", 27: "-", 30: "]", 33: "[", 39: "'", 41: ";", 42: "\\", 43: ",", 44: "/",
        47: ".", 50: "`",
        // 特殊键
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Escape",
        // 方向键（Events.h 序：123 Left / 124 Right / 125 Down / 126 Up）
        123: "Left", 124: "Right", 125: "Down", 126: "Up",
        // 修饰键（v1 不可重映射——设计 §9；仅显示用）
        10: "ISO_Section", 54: "RightCommand", 55: "Command", 56: "Shift", 57: "CapsLock",
        58: "Option", 59: "Control", 60: "RightShift", 61: "RightOption", 62: "RightControl",
        63: "Function",
        // F 键（Events.h 序）
        64: "F17", 79: "F18", 80: "F19", 90: "F20", 96: "F5", 97: "F6", 98: "F7", 99: "F3",
        100: "F8", 101: "F9", 103: "F11", 105: "F13", 106: "F16", 107: "F14", 109: "F10",
        111: "F12", 113: "F15", 118: "F4", 120: "F2", 122: "F1",
    ]

    /// keyCode → 显示名；未知 → nil（UI 兜底 "KeyCode N"）。
    public static func name(for keyCode: Int) -> String? {
        names[keyCode]
    }
}