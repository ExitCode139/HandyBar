import Combine
import Foundation

/// ColorPicker 历史调色板存储（设计 D3）：最近 32 色、最新在前、
/// 同值去重置顶、清空幂等；任何变更立即持久化。
///
/// 持久化编码：JSON 字符串数组 `["#RRGGBB", ...]`（大写 hex、alpha 不参与
/// ——ColorHex 契约），UserDefaults key `colorpicker.history`。解码防御：
/// 缺失/非 JSON/任一非法 hex → 空，绝不 crash。
///
/// 先例：可注入 UserDefaults 的 ObservableObject（SettingsStore）；历史
/// 不进 SettingsStore（模块数据而非用户偏好——设计 D3）。
@MainActor
public final class ColorHistoryStore: ObservableObject {
    /// 历史上限（设计 G2/D3：最近 32 色块）。
    public static let maxEntries = 32

    /// 历史条目，最新在前；不变量：无重复（RGBA 相等）且数量 ≤ maxEntries。
    @Published public private(set) var entries: [RGBA] = []

    private enum Keys {
        static let history = "colorpicker.history"
    }

    private let userDefaults: UserDefaults

    /// 注入 UserDefaults（测试用 suite）；init 即读取既有历史（重启语义）。
    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        entries = Self.decode(from: userDefaults)
    }

    // MARK: - Public API

    /// 加入一色：同值去重置顶（按 RGBA 相等）；截断至 maxEntries；立即持久化。
    public func add(_ rgba: RGBA) {
        entries.removeAll { $0 == rgba }
        entries.insert(rgba, at: 0)
        if entries.count > Self.maxEntries {
            entries.removeLast()           // 只可能超出 1 条（每次 add 至多 +1）
        }
        persist()
    }

    /// 清空 + 持久化；已空时调用安全（幂等）。
    public func clear() {
        entries = []
        persist()
    }

    // MARK: - Private

    /// 立即持久化：JSONEncoder 编码 `[String]`（大写 #RRGGBB，最新在前）。
    private func persist() {
        let hexes = entries.map { ColorHex.string(from: $0) }
        guard let data = try? JSONEncoder().encode(hexes) else { return }
        userDefaults.set(data, forKey: Keys.history)
    }

    /// 防御解码：缺失/非 JSON 数组/任一非法 hex → 空（损坏/遗留 → 空）；
    /// 解码时同步去重 + 截断，保持内存不变量（对外部篡改/遗留数据鲁棒）。
    private static func decode(from userDefaults: UserDefaults) -> [RGBA] {
        guard let data = userDefaults.data(forKey: Keys.history),
              let hexes = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        var decoded: [RGBA] = []
        for hex in hexes {
            guard let rgba = Self.rgba(fromHex: hex) else { return [] }
            if !decoded.contains(rgba) { decoded.append(rgba) }
        }
        return Array(decoded.prefix(Self.maxEntries))
    }

    /// 解析 `#RRGGBB`（hex 位大小写不敏感；alpha 不参与 → a=255）；
    /// 格式不符 → nil。
    private static func rgba(fromHex hex: String) -> RGBA? {
        guard hex.hasPrefix("#"), hex.count == 7 else { return nil }
        var value: UInt32 = 0
        for character in hex.dropFirst() {
            guard let digit = character.hexDigitValue else { return nil }
            value = value << 4 | UInt32(digit)
        }
        return RGBA(r: UInt8((value >> 16) & 0xFF), g: UInt8((value >> 8) & 0xFF),
                    b: UInt8(value & 0xFF), a: 255)
    }
}