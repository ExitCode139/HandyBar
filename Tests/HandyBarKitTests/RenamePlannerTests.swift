import XCTest
import HandyBarKit

/// RenamePlanner 计划层测试（T1 brief，14 条）：
/// 字面全量替换 / 无匹配 noChange / 中文空格 / 正则模板捕获（$1，Q2 裁决）/
/// 正则语法错误整表 ruleError / find 空返回空表（P6）/ 空名 invalid / 含斜杠 invalid /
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

    // 6. P6：find 为空 → 空计划（字面与正则两模式均返回 []）
    func test_empty_find_returns_empty_plan() {
        let file = makeFile("a.txt")
        XCTAssertEqual(planner.plan(files: [file], rule: RenameRule(find: "", replace: "X")), [])
        XCTAssertEqual(planner.plan(files: [file],
                                    rule: RenameRule(find: "", replace: "X", useRegex: true)), [])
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
}