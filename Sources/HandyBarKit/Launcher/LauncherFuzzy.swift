import Foundation

/// Launcher 模糊评分（⑭ 设计 §5/§6；纯函数、零依赖、可测）：
/// 大小写不敏感子序列匹配 + 前缀/连续 run/词边界/全等加分（权重钉值见
/// 计划 Task 1 表）。`score` 返回 nil = 无匹配；`rank` 排序截断保原元素。
public enum LauncherFuzzy {
    /// 每命中字符基础分。
    static let basePerMatch = 10
    /// 首命中位于 index 0 加分。
    static let prefixBonus = 40
    /// 每对连续命中索引加分。
    static let runBonus = 15
    /// 每词边界命中加分（空格 / `-` / `_` / camelCase 小写→大写转换）。
    static let boundaryBonus = 20
    /// trim 后大小写不敏感全等加分。
    static let exactMatchBonus = 500
    /// 结果上限（app 层传 8，设计 §5）。
    public static let defaultLimit = 8

    /// 模糊评分：nil = 无匹配（含空/纯空白查询）。算法钉死见计划 Task 1。
    public static func score(query: String, candidate: String) -> Int? {
        let q = Array(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return nil }
        let c = Array(candidate.trimmingCharacters(in: .whitespaces))
        var qi = 0
        var matched: [Int] = []
        for (i, ch) in c.enumerated() {
            guard qi < q.count else { break }
            if ch.lowercased() == q[qi].lowercased() {
                matched.append(i)
                qi += 1
            }
        }
        guard qi == q.count else { return nil }
        var total = basePerMatch * q.count
        if matched.first == 0 { total += prefixBonus }
        for j in stride(from: 1, to: matched.count, by: 1) where matched[j] == matched[j - 1] + 1 {
            total += runBonus
        }
        for m in matched where m > 0 {
            let prev = c[m - 1]
            let cur = c[m]
            if prev == " " || prev == "-" || prev == "_" || (prev.isLowercase && cur.isUppercase) {
                total += boundaryBonus
            }
        }
        let trimmedCandidate = candidate.trimmingCharacters(in: .whitespaces)
        let trimmedQuery = query.trimmingCharacters(in: .whitespaces)
        if trimmedCandidate.caseInsensitiveCompare(trimmedQuery) == .orderedSame {
            total += exactMatchBonus
        }
        return total
    }

    /// 排序 + 截断：分数降序，平票名称升序（`<`，确定性）；保原元素；limit ≤ 0 → []。
    public static func rank<Item>(query: String, items: [Item],
                                  name: (Item) -> String, limit: Int) -> [Item] {
        guard limit > 0 else { return [] }
        let scored: [(Item, Int)] = items.compactMap { item in
            guard let s = score(query: query, candidate: name(item)) else { return nil }
            return (item, s)
        }
        return scored
            .sorted { if $0.1 != $1.1 { return $0.1 > $1.1 }; return name($0.0) < name($1.0) }
            .prefix(limit)
            .map(\.0)
    }
}