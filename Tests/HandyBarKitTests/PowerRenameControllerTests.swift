import XCTest
import HandyBarKit

/// PowerRenameController 状态机测试（T3 brief，10 条）：
/// addFiles 目录过滤（顶层常规文件/不递归/.app 忽略）/ 去重（P2）/ items 随规则
/// 重算（P11）/ find 空全部按 noChange 列出（P6 修订 B）/ applyReady 列表跟随磁盘现实（P10）+ summary
/// 计数（P13）/ skipped 计数 / undo 回退 + 槽作废（P9）/ 二次 apply 替换撤销槽 /
/// removeFiles 剔行清 summary（P14）/ 无 ready 项 no-op。
/// 全部 fixture 用临时目录（setUp 建、tearDown 删），沿 RenamePlannerTests 先例；
/// 控制器用真实 PowerRenameController + 真实 RenamePlanner（沿 OCRPickerControllerTests
/// 先例——不 mock）。
@MainActor
final class PowerRenameControllerTests: XCTestCase {
    private var tempDir: URL!
    private var controller: PowerRenameController!

    override func setUp() {
        super.setUp()
        controller = PowerRenameController(planner: RenamePlanner())
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerRenameControllerTests-\(UUID().uuidString)", isDirectory: true)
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

    /// 在（临时目录或指定子目录）建子目录
    private func makeSubDir(_ name: String, in dir: URL? = nil) -> URL {
        let url = (dir ?? tempDir).appendingPathComponent(name, isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // 1. 目录入口过滤（P4）：目录 → 仅顶层常规文件入列（不递归）；.app 包目录忽略。
    //    fixture：folder/{a.txt, b.txt, sub/c.txt, Fake.app/dummy}；addFiles 同时
    //    传入 folder 与 Fake.app → 只有 a.txt、b.txt 入列（sub 不递归、Fake.app 不入列）
    func test_addfiles_filters_directories_to_toplevel_regular_files() {
        let folder = makeSubDir("folder")
        let a = makeFile("a.txt", in: folder)
        let b = makeFile("b.txt", in: folder)
        let sub = makeSubDir("sub", in: folder)
        _ = makeFile("c.txt", in: sub)              // 若递归会入列——断言排除
        let fakeApp = makeSubDir("Fake.app", in: folder)
        _ = makeFile("dummy.txt", in: fakeApp)

        controller.addFiles([folder, fakeApp])      // fakeApp 直接传入 → 包目录忽略

        XCTAssertEqual(Set(controller.files), Set([a.standardizedFileURL, b.standardizedFileURL]))
        XCTAssertFalse(controller.files.contains(sub))
        XCTAssertFalse(controller.files.contains(fakeApp))
        XCTAssertFalse(controller.files.contains(folder))
    }

    // 2. 去重（P2）：同文件两次 → 单条；不同路径同 basename → 两条；跨调用去重
    func test_addfiles_dedupes() {
        let a = makeFile("a.txt")
        controller.addFiles([a, a])
        XCTAssertEqual(controller.files, [a.standardizedFileURL])

        let dir2 = makeSubDir("dir2")
        let a2 = makeFile("a.txt", in: dir2)       // 不同路径同 basename
        controller.addFiles([a2])
        XCTAssertEqual(controller.files.count, 2)

        controller.addFiles([a])                   // 已在列 → 不再入列
        XCTAssertEqual(controller.files.count, 2)
    }

    // 3. items 随规则重算（P11 计算属性）：加文件 + 字面规则 → ready + newName 正确；
    //    规则未设（find 空）时 items = 全部文件按 noChange 列出（P6 修订 B）
    func test_items_derive_from_rule() {
        let a = makeFile("report.txt")
        controller.addFiles([a])
        XCTAssertEqual(controller.items,
                       [RenameItem(oldURL: a.standardizedFileURL, newName: "", status: .noChange)])  // find 空 → noChange 列出（P6 修订 B）

        controller.rule = RenameRule(find: "report", replace: "draft")
        let items = controller.items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(items.first?.newName, "draft.txt")
        XCTAssertEqual(items.first?.oldURL, a.standardizedFileURL)
    }

    // 4. P6（owner 裁决 2026-12-17 修订 B）：find 为空 → items 全部文件按
    //    noChange 列出（newName 空；规则替换词变化不改变列出语义）
    func test_empty_find_lists_files_as_nochange() {
        let a = makeFile("a.txt")
        controller.addFiles([a])
        var items = controller.items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.status, .noChange)
        XCTAssertEqual(items.first?.newName, "")
        controller.rule = RenameRule(find: "", replace: "z")
        items = controller.items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.status, .noChange)
    }

    // 5. applyReady happy path（P8/P10/P13）：磁盘新名存在/旧名消失；files 换新 URL
    //    （保持顺序）；summary 计数正确；canUndo true
    func test_applyready_updates_files_and_summary() {
        let a1 = makeFile("a1.txt")
        let a2 = makeFile("a2.txt")
        let z1 = tempDir.appendingPathComponent("z1.txt")
        let z2 = tempDir.appendingPathComponent("z2.txt")
        controller.addFiles([a1, a2])
        controller.rule = RenameRule(find: "a", replace: "z")
        controller.applyReady()

        // 磁盘：新名存在、旧名消失
        XCTAssertTrue(FileManager.default.fileExists(atPath: z1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: z2.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: a1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: a2.path))
        // files 换新 URL、保持顺序（P10）
        XCTAssertEqual(controller.files, [z1.standardizedFileURL, z2.standardizedFileURL])
        // summary 计数（P13）+ 撤销槽
        XCTAssertEqual(controller.summary, RenameSummary(renamed: 2, skipped: 0, failed: 0))
        XCTAssertTrue(controller.canUndo)
    }

    // 6. applyReady skipped 计数（P13）：混入 conflict/noChange → skipped = 非 ready 项数
    //    fixture：aa.txt/ba.txt 同映射 bb.txt（先 ready 后 conflict，P7）+ c.txt noChange
    func test_applyready_counts_skipped() {
        let aa = makeFile("aa.txt")
        let ba = makeFile("ba.txt")
        let c = makeFile("c.txt")
        let bb = tempDir.appendingPathComponent("bb.txt")
        controller.addFiles([aa, ba, c])
        controller.rule = RenameRule(find: "a", replace: "b")
        XCTAssertEqual(controller.items.map(\.status), [.ready, .conflict, .noChange])
        controller.applyReady()

        XCTAssertEqual(controller.summary, RenameSummary(renamed: 1, skipped: 2, failed: 0))
        // files 跟随磁盘现实：成功项换新路径，非 ready 项留原路径
        XCTAssertEqual(controller.files, [bb.standardizedFileURL, ba.standardizedFileURL, c.standardizedFileURL])
        // 磁盘：仅 ready 项移动
        XCTAssertTrue(FileManager.default.fileExists(atPath: bb.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: aa.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ba.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: c.path))
    }

    // 7. undo（P9/P10）：files 回退旧 URL；canUndo false；再调 undoLastBatch no-op
    func test_undo_restores_files_and_consumes_slot() {
        let a1 = makeFile("a1.txt")
        let a2 = makeFile("a2.txt")
        let z1 = tempDir.appendingPathComponent("z1.txt")
        controller.addFiles([a1, a2])
        controller.rule = RenameRule(find: "a", replace: "z")
        controller.applyReady()
        XCTAssertTrue(controller.canUndo)

        controller.undoLastBatch()
        // files 回退旧 URL（P10）
        XCTAssertEqual(controller.files, [a1.standardizedFileURL, a2.standardizedFileURL])
        // 磁盘回到原名
        XCTAssertTrue(FileManager.default.fileExists(atPath: a1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: a2.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: z1.path))
        // 槽作废（P9）
        XCTAssertFalse(controller.canUndo)
        XCTAssertEqual(controller.summary, RenameSummary(renamed: 2, skipped: 0, failed: 0))

        // 再调 no-op：files/summary/磁盘均不变
        let filesBefore = controller.files
        let summaryBefore = controller.summary
        controller.undoLastBatch()
        XCTAssertEqual(controller.files, filesBefore)
        XCTAssertEqual(controller.summary, summaryBefore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: a1.path))
    }

    // 8. 二次 apply 替换撤销槽（P9）：apply A → apply B → 只能撤销 B，A 不可撤销
    func test_second_apply_replaces_undo_slot() {
        let a1 = makeFile("a1.txt")
        let a2 = makeFile("a2.txt")
        let z1 = tempDir.appendingPathComponent("z1.txt")
        let z2 = tempDir.appendingPathComponent("z2.txt")
        let y1 = tempDir.appendingPathComponent("y1.txt")
        controller.addFiles([a1, a2])
        controller.rule = RenameRule(find: "a", replace: "z")
        controller.applyReady()                    // 批次 A：a1→z1, a2→z2
        XCTAssertTrue(controller.canUndo)

        controller.rule = RenameRule(find: "z", replace: "y")
        controller.applyReady()                    // 批次 B：z1→y1, z2→y2（替换槽）
        XCTAssertTrue(controller.canUndo)

        controller.undoLastBatch()                 // 只撤销 B
        XCTAssertEqual(controller.files, [z1.standardizedFileURL, z2.standardizedFileURL])
        XCTAssertFalse(controller.canUndo)
        // 磁盘：B 已回退（z 名存在）；A 不可撤销（a 名永不回来）
        XCTAssertTrue(FileManager.default.fileExists(atPath: z1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: z2.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: y1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: a1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: a2.path))
    }

    // 9. removeFiles（P14）：按索引剔行；summary 置 nil（陈旧）；items 自动重算
    func test_removefiles_drops_row_and_clears_summary() {
        let a1 = makeFile("a1.txt")
        let a2 = makeFile("a2.txt")
        controller.addFiles([a1, a2])
        controller.rule = RenameRule(find: "a", replace: "z")
        controller.applyReady()
        XCTAssertNotNil(controller.summary)

        controller.removeFiles(at: IndexSet(integer: 0))
        let z2 = tempDir.appendingPathComponent("z2.txt")
        XCTAssertEqual(controller.files, [z2.standardizedFileURL])   // 剔的是第 0 行
        XCTAssertNil(controller.summary)                            // 陈旧 summary 清除
        XCTAssertEqual(controller.items.count, 1)                   // items 自动重算
    }

    // 10. 无 ready 项 no-op（防御性）：全 noChange → summary 保持 nil、磁盘零变化
    func test_applyready_without_ready_is_noop() {
        let c = makeFile("c.txt")
        controller.addFiles([c])
        controller.rule = RenameRule(find: "zzz", replace: "x")
        XCTAssertEqual(controller.items.map(\.status), [.noChange])
        controller.applyReady()

        XCTAssertNil(controller.summary)             // no-op 不写 summary
        XCTAssertFalse(controller.canUndo)
        XCTAssertEqual(controller.files, [c.standardizedFileURL])
        XCTAssertTrue(FileManager.default.fileExists(atPath: c.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("x.txt").path))
    }
}