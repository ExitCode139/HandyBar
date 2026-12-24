import XCTest
import HandyBarKit

final class LauncherFuzzyTests: XCTestCase {
    // 1. 子序列命中：base 30 + prefix 40 + run 2 对 30 = 100
    func test_subsequence_hit_scores_prefix_and_runs() {
        XCTAssertEqual(LauncherFuzzy.score(query: "saf", candidate: "Safari"), 100)
    }
    // 2. 无匹配
    func test_no_match_returns_nil() {
        XCTAssertNil(LauncherFuzzy.score(query: "xyz", candidate: "Safari"))
    }
    // 3. 大小写不敏感（同结构 → 同分）
    func test_case_insensitive() {
        XCTAssertEqual(LauncherFuzzy.score(query: "SAF", candidate: "safari"), 100)
    }
    // 4. 前缀+连续 run 胜过散点：Mail = 20+40+15 = 75；Camera（m@2,a@5 散点）= 20
    func test_prefix_and_run_beat_scattered() {
        XCTAssertEqual(LauncherFuzzy.score(query: "ma", candidate: "Mail"), 75)
        XCTAssertEqual(LauncherFuzzy.score(query: "ma", candidate: "Camera"), 20)
    }
    // 5. 边界 vs 连续（精确钉值）："a c" = 20+40+20 = 80（边界）；"ab"×"abc" = 20+40+15 = 75（连续 run，无边界）
    func test_boundary_and_run_exact_values() {
        XCTAssertEqual(LauncherFuzzy.score(query: "ac", candidate: "a c"), 80)
        XCTAssertEqual(LauncherFuzzy.score(query: "ab", candidate: "abc"), 75)
    }
    // 6. camelCase 边界：DarkMode（M@4 前 k 小写）= 20+40+20 = 80；domino（m@2 前 o 小写）= 60
    func test_camelcase_boundary() {
        XCTAssertEqual(LauncherFuzzy.score(query: "dm", candidate: "DarkMode"), 80)
        XCTAssertEqual(LauncherFuzzy.score(query: "dm", candidate: "domino"), 60)
    }
    // 7. 全等加分（含 trim）：safari = 60+40+75+500 = 675
    func test_exact_match_bonus() {
        XCTAssertEqual(LauncherFuzzy.score(query: "safari", candidate: "Safari"), 675)
        XCTAssertEqual(LauncherFuzzy.score(query: "  SAFARI  ", candidate: "Safari"), 675)
    }
    // 8. 空查询（含纯空白）→ nil
    func test_empty_query_returns_nil() {
        XCTAssertNil(LauncherFuzzy.score(query: "", candidate: "Safari"))
        XCTAssertNil(LauncherFuzzy.score(query: "   ", candidate: "Safari"))
    }
    // 9. rank 排序 + 平票 tiebreak + limit 截断 + 无匹配剔除
    //    Apple = 10+40 = 50；Avocado = 10+40 = 50（A@0 贪心命中）；Banana = 10；Cherry 无 'a' 剔除
    func test_rank_sorts_tiebreaks_and_truncates() {
        let items = ["Banana", "Apple", "Avocado", "Cherry"]
        XCTAssertEqual(LauncherFuzzy.rank(query: "a", items: items, name: { $0 }, limit: 10),
                       ["Apple", "Avocado", "Banana"])
        XCTAssertEqual(LauncherFuzzy.rank(query: "a", items: items, name: { $0 }, limit: 2),
                       ["Apple", "Avocado"])
    }
    // 10. rank 保原元素（payload 身份）
    func test_rank_preserves_elements() {
        struct Ref: Equatable { let id: Int; let name: String }
        let items = [Ref(id: 1, name: "Safari"), Ref(id: 2, name: "Notes"), Ref(id: 3, name: "Spectacle")]
        let ranked = LauncherFuzzy.rank(query: "saf", items: items, name: \.name, limit: 8)
        XCTAssertEqual(ranked, [Ref(id: 1, name: "Safari")])
    }
    // 11. emoji 字素簇：🚀mail（m@1,a@2）= 20+15 = 35（emoji 非边界、非前缀）
    func test_emoji_grapheme_cluster() {
        XCTAssertEqual(LauncherFuzzy.score(query: "ma", candidate: "🚀mail"), 35)
    }
    // 12. 下划线边界：red_note（r@0,n@4 前 '_'）= 20+40+20 = 80
    func test_underscore_boundary() {
        XCTAssertEqual(LauncherFuzzy.score(query: "rn", candidate: "red_note"), 80)
    }
}