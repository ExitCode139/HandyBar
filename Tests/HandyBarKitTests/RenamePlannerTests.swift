import XCTest
import HandyBarKit

/// RenamePlanner 计划层测试（T1 brief，14 条）：
/// 字面全量替换 / 无匹配 noChange / 中文空格 / 正则模板捕获（$1，Q2 裁决）/
/// 正则语法错误整表 ruleError / find 空全部按 noChange 列出（P6 修订 B）/ 空名 invalid / 含斜杠 invalid /
/// 精确相等 noChange / 磁盘冲突 / 计划内重名先 ready 后 conflict（P7）/
/// 不同目录同名双 ready（P7 反例）/ case-only 重命名 ready（P1 同 inode 自碰撞排除）/
/// 仅 basename 变化、路径不变。
/// 全部 fixture 用临时目录（setUp 建、tearDown 删），不碰真实文件系统。
final class RenamePlannerTests: XCTestCase {
    private var tempDir: URL!
    private var planner: RenamePlanner!

    override func setUp() {
        super.setUp()
        planner = RenamePlanner()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RenamePlannerTests-\(UUID().uuidString)", isDirectory: true)
        tempDir = dir
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    /// 在（临时目录或指定子目录）建空文件
    @discardableResult
    private func makeFile(_ name: String, in dir: URL? = nil) -> URL {
        let url = (dir ?? tempDir).appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data()),
                      "fixture creation failed: \(url.path)")
        return url
    }

    /// 在临时目录下建子目录
    private func makeSubDir(_ name: String) -> URL {
        let url = tempDir.appendingPathComponent(name, isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // 1. 字面模式全量替换：所有出现处都被替换（replacingOccurrences 语义）
    func test_literal_replaces_all_occurrences() {
        let file = makeFile("aa-bb-aa.txt")
        let items = planner.plan(files: [file], rule: RenameRule(find: "aa", replace: "X"))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.newName, "X-bb-X.txt")
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(items.first?.oldURL, file)
    }

    // 2. 字面模式无匹配 → noChange（newName == 源名）
    func test_literal_no_match_yields_nochange() {
        let file = makeFile("hello.txt")
        let items = planner.plan(files: [file], rule: RenameRule(find: "zzz", replace: "X"))
        XCTAssertEqual(items.first?.status, .noChange)
        XCTAssertEqual(items.first?.newName, "hello.txt")
    }

    // 3. 中文与空格：多字节名上的字面替换不破坏内容
    func test_chinese_and_spaces_in_names() {
        let file = makeFile("报告 2026 终稿.txt")
        let items = planner.plan(files: [file], rule: RenameRule(find: "报告", replace: "草稿"))
        XCTAssertEqual(items.first?.newName, "草稿 2026 终稿.txt")
        XCTAssertEqual(items.first?.status, .ready)
    }

    // 4. 正则模式模板语义：$1 捕获引用（设计 D2/Q2 裁决）
    func test_regex_capture_template() {
        let file = makeFile("IMG_1234.txt")
        let items = planner.plan(files: [file],
                                 rule: RenameRule(find: "(\\w+)\\.txt",
                                                  replace: "$1-back.txt",
                                                  useRegex: true))
        XCTAssertEqual(items.first?.newName, "IMG_1234-back.txt")
        XCTAssertEqual(items.first?.status, .ready)
    }

    // 5. 正则语法错误 → 整表 ruleError（newName = ""），oldURL 顺序保留
    func test_regex_syntax_error_marks_all_ruleerror() {
        let a = makeFile("a.txt")
        let b = makeFile("b.txt")
        let items = planner.plan(files: [a, b],
                                 rule: RenameRule(find: "(", replace: "X", useRegex: true))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map(\.oldURL), [a, b])
        XCTAssertTrue(items.allSatisfy { $0.status == .ruleError && $0.newName == "" })
    }

    // 6. P6（owner 裁决 2026-12-17 修订 B）：find 为空 → 全部文件按 noChange 列出
    //    （newName 空；字面与正则两模式同语义）
    func test_empty_find_lists_files_as_nochange() {
        let a = makeFile("a.txt")
        let b = makeFile("b.txt")
        let expected = [RenameItem(oldURL: a, newName: "", status: .noChange),
                        RenameItem(oldURL: b, newName: "", status: .noChange)]
        XCTAssertEqual(planner.plan(files: [a, b], rule: RenameRule(find: "", replace: "X")), expected)
        XCTAssertEqual(planner.plan(files: [a, b],
                                    rule: RenameRule(find: "", replace: "X", useRegex: true)), expected)
    }

    // 7. P5：find == 整个 basename 且 replace == "" → 空名 → invalid
    func test_invalid_empty_newname() {
        let file = makeFile("abc.txt")
        let items = planner.plan(files: [file], rule: RenameRule(find: "abc.txt", replace: ""))
        XCTAssertEqual(items.first?.status, .invalid)
        XCTAssertEqual(items.first?.newName, "")
    }

    // 8. P5：新名含 "/" → invalid（路径段注入守卫）
    func test_invalid_newname_with_slash() {
        let file = makeFile("a.txt")
        let items = planner.plan(files: [file], rule: RenameRule(find: "a", replace: "x/y"))
        XCTAssertEqual(items.first?.status, .invalid)
        XCTAssertEqual(items.first?.newName, "x/y.txt")
    }

    // 9. P5：新名与源名精确相等 → noChange（替换串 == 匹配串）
    func test_nochange_exact_equal() {
        let file = makeFile("same.txt")
        let items = planner.plan(files: [file], rule: RenameRule(find: "same", replace: "same"))
        XCTAssertEqual(items.first?.status, .noChange)
        XCTAssertEqual(items.first?.newName, "same.txt")
    }

    // 10. 目标在磁盘已存在且非同一文件 → conflict
    func test_conflict_target_exists_on_disk() {
        let a = makeFile("a.txt")
        _ = makeFile("b.txt")          // 目标已存在
        let items = planner.plan(files: [a], rule: RenameRule(find: "a", replace: "b"))
        XCTAssertEqual(items.first?.status, .conflict)
        XCTAssertEqual(items.first?.newName, "b.txt")
    }

    // 11. P7：同目录两文件 → 同一新名：先 ready 认领，后 conflict
    //     （plan 纯函数不写盘，第二项磁盘探测通过，靠计划内认领集合拦截）
    //     fixture：aa.txt / ba.txt，find "a" → "b" 全量替换 → 双双 bb.txt
    func test_conflict_duplicate_target_in_plan() {
        let a = makeFile("aa.txt")
        let b = makeFile("ba.txt")
        let items = planner.plan(files: [a, b], rule: RenameRule(find: "a", replace: "b"))
        XCTAssertEqual(items.map(\.newName), ["bb.txt", "bb.txt"])
        XCTAssertEqual(items.map(\.status), [.ready, .conflict])
    }

    // 12. P7 反例：同名新名但不同目录 → target 路径不同，双 ready
    func test_same_newname_different_dirs_both_ready() {
        let d1 = makeSubDir("d1")
        let d2 = makeSubDir("d2")
        let a = makeFile("aa.txt", in: d1)
        let b = makeFile("ba.txt", in: d2)
        let items = planner.plan(files: [a, b], rule: RenameRule(find: "a", replace: "b"))
        XCTAssertEqual(items.map(\.newName), ["bb.txt", "bb.txt"])
        XCTAssertEqual(items.map(\.status), [.ready, .ready])
    }

    // 13. case-only 重命名：file.txt → FILE.TXT。
    //     大小写不敏感卷：磁盘探测命中自身但 stat 同 inode → 非 conflict（P1/Q3）；
    //     大小写敏感卷：目标不存在 → 亦 ready。两种卷均绿。
    func test_case_only_rename_is_ready() {
        let file = makeFile("file.txt")
        let items = planner.plan(files: [file], rule: RenameRule(find: "file.txt", replace: "FILE.TXT"))
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(items.first?.newName, "FILE.TXT")
    }

    // 14. 仅 basename 变化、路径不变：target = 源目录 + newName。
    //     证据：源文件在 sub/，根目录存在同名 b.txt → 仍 ready（目标是 sub/b.txt，
    //     与根目录 b.txt 无关）；再在 sub/ 放 b.txt → conflict（目标确在源目录）。
    func test_basename_only_path_unchanged() {
        let sub = makeSubDir("sub")
        let file = makeFile("a.txt", in: sub)
        _ = makeFile("b.txt")                       // 根目录有同名文件（不同目录，不构成冲突）
        let ready = planner.plan(files: [file], rule: RenameRule(find: "a", replace: "b"))
        XCTAssertEqual(ready.first?.status, .ready)
        XCTAssertEqual(ready.first?.oldURL, file)

        _ = makeFile("b.txt", in: sub)              // 源目录的目标被占 → conflict
        let conflict = planner.plan(files: [file], rule: RenameRule(find: "a", replace: "b"))
        XCTAssertEqual(conflict.first?.status, .conflict)
    }

    // ===== T2：apply / undo（磁盘层）=====

    // 15. apply 全成功：磁盘新名存在/旧名消失，batch.moves 逐项正确（items 顺序）
    func test_apply_all_success_moves_batch_correct() {
        let a = makeFile("a1.txt")
        let b = makeFile("a2.txt")
        let z1 = tempDir.appendingPathComponent("z1.txt")
        let z2 = tempDir.appendingPathComponent("z2.txt")
        let items = planner.plan(files: [a, b], rule: RenameRule(find: "a", replace: "z"))
        let (results, batch) = planner.apply(items)
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy(\.succeeded))
        XCTAssertNil(results.first?.failureReason)
        // 磁盘：新名存在、旧名消失
        XCTAssertTrue(FileManager.default.fileExists(atPath: z1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: z2.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.path))
        // batch：成功项按 items 顺序记录移动两端
        XCTAssertEqual(batch.moves, [RenameMove(from: a, to: z1),
                                     RenameMove(from: b, to: z2)])
        XCTAssertFalse(batch.isEmpty)
    }

    // 16. apply 部分失败不阻塞整批：target 预建成目录 → moveItem 文件→目录失败；
    //     其余照常移动，失败项 succeeded == false 且 failureReason 非 nil（A1 诚实）
    func test_apply_partial_failure_does_not_block() {
        let a = makeFile("aa.txt")
        let b = makeFile("ab.txt")
        let items = planner.plan(files: [a, b], rule: RenameRule(find: "a", replace: "z"))
        XCTAssertEqual(items.map(\.status), [.ready, .ready])
        // plan 之后把第二项的 target 预建成目录（fileExists 对目录为 true，
        // moveItem 文件→已存在目录失败——正是制造失败的手段）
        let blocked = tempDir.appendingPathComponent("zb.txt", isDirectory: true)
        try! FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)

        let (results, batch) = planner.apply(items)
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results[0].succeeded)                       // zz.txt 成功
        XCTAssertNil(results[0].failureReason)
        XCTAssertFalse(results[1].succeeded)                      // zb.txt 失败
        XCTAssertNotNil(results[1].failureReason)
        XCTAssertEqual(results[1].sourceURL, b)                  // 意图两端仍如实记录
        XCTAssertEqual(results[1].targetURL, blocked)
        // 批次只含成功项；失败项源文件留在原处
        XCTAssertEqual(batch.moves, [RenameMove(from: a, to: tempDir.appendingPathComponent("zz.txt"))])
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
    }

    // 17. apply 只动 .ready 项：混入 noChange/invalid/ruleError/conflict → 全部忽略
    func test_apply_ignores_non_ready_items() {
        let readyFile = makeFile("a.txt")
        let noChangeFile = makeFile("c.txt")
        let invalidFile = makeFile("x.txt")
        let ruleErrorFile = makeFile("y.txt")
        let conflictFile = makeFile("p.txt")
        let conflictTarget = makeFile("q.txt")
        var mixed: [RenameItem] = []
        mixed += planner.plan(files: [readyFile, noChangeFile], rule: RenameRule(find: "a", replace: "b"))
        mixed += planner.plan(files: [invalidFile], rule: RenameRule(find: "x", replace: "p/q"))
        mixed += planner.plan(files: [ruleErrorFile], rule: RenameRule(find: "(", replace: "z", useRegex: true))
        mixed += planner.plan(files: [conflictFile, conflictTarget], rule: RenameRule(find: "p", replace: "q"))
        XCTAssertEqual(mixed.map(\.status), [.ready, .noChange, .invalid, .ruleError,
                                             .conflict, .noChange])

        let (results, batch) = planner.apply(mixed)
        XCTAssertEqual(results.count, 1)                         // 只有 ready 项有结果
        XCTAssertTrue(results.first?.succeeded == true)
        XCTAssertEqual(batch.moves, [RenameMove(from: readyFile,
                                                to: tempDir.appendingPathComponent("b.txt"))])
        // 磁盘：仅 ready 项移动，其余原封不动
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("b.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: readyFile.path))
        for f in [noChangeFile, invalidFile, ruleErrorFile, conflictFile, conflictTarget] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: f.path), "untouched: \(f.path)")
        }
    }

    // 18. undo 往返：apply 后 undo → 磁盘回到原名（逆序撤销，P9）
    func test_undo_roundtrip_restores_names() {
        let a = makeFile("a1.txt")
        let b = makeFile("a2.txt")
        let z1 = tempDir.appendingPathComponent("z1.txt")
        let z2 = tempDir.appendingPathComponent("z2.txt")
        let items = planner.plan(files: [a, b], rule: RenameRule(find: "a", replace: "z"))
        let (_, batch) = planner.apply(items)
        let outcomes = planner.undo(batch)
        XCTAssertEqual(outcomes.count, 2)
        XCTAssertTrue(outcomes.allSatisfy(\.succeeded))
        XCTAssertTrue(outcomes.allSatisfy { $0.failureReason == nil })
        // 磁盘回到原名，新名消失
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: z1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: z2.path))
    }

    // 19. undo 旧路径被占：跳过 + failed 结果（不伪造成功，A1）；其余照常回退
    func test_undo_skips_when_old_path_occupied() {
        let a = makeFile("a1.txt")
        let b = makeFile("a2.txt")
        let z1 = tempDir.appendingPathComponent("z1.txt")
        let z2 = tempDir.appendingPathComponent("z2.txt")
        let items = planner.plan(files: [a, b], rule: RenameRule(find: "a", replace: "z"))
        let (_, batch) = planner.apply(items)
        // apply 后在 a1.txt 旧路径放一个不同的文件占用它
        _ = makeFile("a1.txt")

        let outcomes = planner.undo(batch)
        XCTAssertEqual(outcomes.count, 2)
        let failed = outcomes.filter { !$0.succeeded }
        let succeeded = outcomes.filter { $0.succeeded }
        XCTAssertEqual(succeeded.count, 1)
        XCTAssertEqual(failed.count, 1)
        XCTAssertEqual(failed.first?.sourceURL, z1)              // 被占项：source = 新名端
        XCTAssertEqual(failed.first?.targetURL, a)               // target = 旧名端
        XCTAssertNotNil(failed.first?.failureReason)
        // 磁盘：被占项留在新名；占用文件仍在；成功项回到原名
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))   // 占用者
        XCTAssertTrue(FileManager.default.fileExists(atPath: z1.path))  // 被占项未动
        XCTAssertFalse(FileManager.default.fileExists(atPath: z2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))   // 成功回退
    }

    // 20. undo 空批次 → [] 幂等，零磁盘动作
    func test_undo_empty_batch_is_noop() {
        let outcomes = planner.undo(RenameBatch(moves: []))
        XCTAssertEqual(outcomes, [])
        let contents = try! FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertEqual(contents, [])                             // tempDir 仍为空
    }

    // 21. 字面模式区分大小写（授权追加：T1 parked minor ①，controller 裁决）：
    //     find "AA" 对 basename "aa.txt" 不命中 → noChange——若未来误加
    //     .caseInsensitive，此测试红（回归守卫）。
    func test_literal_is_case_sensitive() {
        let file = makeFile("aa.txt")
        let items = planner.plan(files: [file], rule: RenameRule(find: "AA", replace: "X"))
        XCTAssertEqual(items.first?.status, .noChange)
        XCTAssertEqual(items.first?.newName, "aa.txt")
    }
}