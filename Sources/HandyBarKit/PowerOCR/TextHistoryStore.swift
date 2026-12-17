import Combine
import Foundation

/// PowerOCR 文本历史存储（设计 D3 镜像 ColorHistoryStore）：最近 32 条、
/// 最新在前、精确字符串去重置顶、清空幂等；任何变更立即持久化。
///
/// 持久化编码：JSON 字符串数组 `["text", ...]`，UserDefaults key
/// `powerocr.history`。解码防御：缺失/非 JSON → 空，绝不 crash；解码时
/// 同步去重 + 截断（对外部篡改/遗留数据鲁棒）。
///
/// 差异（设计 D2）：store **不做内容校验**——文本域无 hex 式合法性；
/// 空白守卫在控制器，TextHistoryStore 原样存。
///
/// 先例：可注入 UserDefaults 的 ObservableObject（SettingsStore）；历史
/// 不进 SettingsStore（模块数据而非用户偏好——设计 D3）。
@MainActor
public final class TextHistoryStore: ObservableObject {
    /// 历史上限（设计 G2/D3 镜像：最近 32 条）。
    public static let maxEntries = 32

    /// 历史条目，最新在前；不变量：无重复（精确字符串相等）且数量 ≤ maxEntries。
    @Published public private(set) var entries: [String] = []

    private enum Keys {
        static let history = "powerocr.history"
    }

    private let userDefaults: UserDefaults

    /// 注入 UserDefaults（测试用 suite）；init 即读取既有历史（重启语义）。
    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        entries = Self.decode(from: userDefaults)
    }

    // MARK: - Public API

    /// 加入一条：精确字符串去重置顶；截断至 maxEntries；立即持久化。
    public func add(_ text: String) {
        entries.removeAll { $0 == text }
        entries.insert(text, at: 0)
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

    /// 立即持久化：JSONEncoder 编码 `[String]`（最新在前）。
    private func persist() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        userDefaults.set(data, forKey: Keys.history)
    }

    /// 防御解码：缺失/非 JSON → 空（损坏/遗留 → 空）；解码时同步去重 +
    /// 截断，保持内存不变量（对外部篡改/遗留数据鲁棒）。
    private static func decode(from userDefaults: UserDefaults) -> [String] {
        guard let data = userDefaults.data(forKey: Keys.history),
              let texts = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        var decoded: [String] = []
        for text in texts {
            if !decoded.contains(text) { decoded.append(text) }
        }
        return Array(decoded.prefix(Self.maxEntries))
    }
}