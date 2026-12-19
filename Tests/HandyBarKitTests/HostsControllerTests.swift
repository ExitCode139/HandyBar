import XCTest
import HandyBarKit

/// HostsController 测试（16 例，N3/N6/N7/N8 钉值，计划 §0）。全部经
/// MockHostsEngine + 临时目录备份 store 驱动：只验证控制器行为与引擎调用
/// 记录，不触真实 /etc/hosts（真实引擎钉在 SystemHostsEngineTests 纯函数；
/// 提权写路径的授权框/所有权/刷新退出码 = owner 验收 §9 实证项，A1）。
@MainActor
final class HostsControllerTests: XCTestCase {
    private var engine: MockHostsEngine!
    private var store: HostsBackupStore!
    private var controller: HostsController!
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HostsControllerTests-\(UUID().uuidString)", isDirectory: true)
        tempDir = dir
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        engine = MockHostsEngine()
        store = HostsBackupStore(directory: tempDir)
        controller = HostsController(engine: engine, backupStore: store)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    /// 读临时目录中备份文件内容（断言辅助）。
    private func content(of backup: HostsBackup) throws -> String {
        try String(contentsOf: backup.url, encoding: .utf8)
    }

    // 5. 初值：entries 空、不脏、无错误/状态/备份
    func test_initial_state_empty_not_dirty() {
        XCTAssertEqual(controller.entries, [])
        XCTAssertFalse(controller.isDirty)
        XCTAssertNil(controller.lastError)
        XCTAssertNil(controller.lastStatus)
        XCTAssertEqual(controller.backups, [])
    }

    // 6. refresh：read → parse → entries（含注释/多域名字段）+ 清 dirty
    func test_refresh_parses_entries() {
        engine.content = "127.0.0.1\tlocalhost\n10.0.0.1 dev.local other.local # note\n"
        controller.refresh()

        XCTAssertEqual(controller.entries.count, 2)
        let e0 = controller.entries[0]
        XCTAssertEqual(e0.ip, "127.0.0.1")
        XCTAssertEqual(e0.domains, ["localhost"])
        XCTAssertNil(e0.comment)
        let e1 = controller.entries[1]
        XCTAssertEqual(e1.ip, "10.0.0.1")
        XCTAssertEqual(e1.domains, ["dev.local", "other.local"])
        XCTAssertEqual(e1.comment, "# note")
        XCTAssertFalse(controller.isDirty)
        XCTAssertNil(controller.lastError)
    }

    // 7. refresh 读失败：lastError 置、entries 空（诚实）
    func test_refresh_read_failure_honest() {
        engine.readError = .unknown("no such file")
        controller.refresh()

        XCTAssertEqual(controller.lastError, .unknown("no such file"))
        XCTAssertEqual(controller.entries, [])
    }

    // 8. 合法新增：N3 门通过 → append segment（isEdited=true, raw=""）+ dirty
    func test_add_valid_entry_gates_pass_and_sets_dirty() {
        engine.content = "127.0.0.1\tlocalhost\n"
        controller.refresh()
        controller.addEntry(ip: "10.0.0.2", domains: ["new.local"])

        XCTAssertEqual(controller.entries.count, 2)
        let added = controller.entries[1]
        XCTAssertEqual(added.ip, "10.0.0.2")
        XCTAssertEqual(added.domains, ["new.local"])
        XCTAssertNil(added.comment)
        XCTAssertEqual(added.raw, "")
        XCTAssertTrue(added.isEdited)
        XCTAssertTrue(controller.isDirty)
        XCTAssertNil(controller.lastError)
    }

    // 9. 非法 IP：lastError = .invalidIP、不进列表、不脏
    func test_add_invalid_ip_rejected_not_added() {
        engine.content = "127.0.0.1\tlocalhost\n"
        controller.refresh()
        controller.addEntry(ip: "999.1.1.1", domains: ["ok.local"])

        XCTAssertEqual(controller.lastError, .invalidIP("999.1.1.1"))
        XCTAssertEqual(controller.entries.count, 1, "非法条目不进列表")
        XCTAssertFalse(controller.isDirty)
    }

    // 10. 非法主机名（下划线）拒；空 domains 同拒（T1 评审转达项：表单路径拒空）
    func test_add_invalid_hostname_rejected() {
        engine.content = "127.0.0.1\tlocalhost\n"
        controller.refresh()
        // 空 domains 边（N3「至少 1 个」）：拒 + 不进列表（lastError 初值 nil →
        // NotNil 断言即「门确实置了错」）
        controller.addEntry(ip: "10.0.0.1", domains: [])
        XCTAssertNotNil(controller.lastError)
        XCTAssertEqual(controller.entries.count, 1)
        XCTAssertFalse(controller.isDirty)

        // 下划线主机名（RFC 1123 拒）
        controller.addEntry(ip: "10.0.0.1", domains: ["dev_server.local"])
        XCTAssertEqual(controller.lastError, .invalidHostname("dev_server.local"))
        XCTAssertEqual(controller.entries.count, 1)
        XCTAssertFalse(controller.isDirty)
    }

    // 11. 合法编辑：updateEntry → isEdited + dirty；原 comment 保留
    func test_edit_entry_sets_dirty() {
        engine.content = "127.0.0.1\tlocalhost # loopback\n"
        controller.refresh()
        controller.updateEntry(id: controller.entries[0].id,
                               ip: "10.0.0.5", domains: ["home.local"])

        let edited = controller.entries[0]
        XCTAssertEqual(edited.ip, "10.0.0.5")
        XCTAssertEqual(edited.domains, ["home.local"])
        XCTAssertEqual(edited.comment, "# loopback", "comment v1 不可编辑——编辑保留原值")
        XCTAssertTrue(edited.isEdited)
        XCTAssertTrue(controller.isDirty)
        XCTAssertNil(controller.lastError)
    }

    // 12. 删除：移除 segment + dirty
    func test_delete_entry_sets_dirty() {
        engine.content = "127.0.0.1\tlocalhost\n10.0.0.1 dev.local\n"
        controller.refresh()
        controller.deleteEntry(id: controller.entries[0].id)

        XCTAssertEqual(controller.entries.count, 1)
        XCTAssertEqual(controller.entries[0].ip, "10.0.0.1")
        XCTAssertTrue(controller.isDirty)
    }

    // 13. 保存成功：writtenContents[0] == 期望序列化钉值 + lastStatus .saved +
    //     dirty/error 清。序列化钉值注：文件以 `\n` 结尾 → 末尾 segment =
    //     verbatim("")（T1 钉死）；新条目按设计裁决**追加到分段末尾** →
    //     原尾随空分段移到中间（\n\n），hosts 语义位置无关。
    func test_save_success_clears_dirty() {
        engine.content = "127.0.0.1\tlocalhost\n"
        controller.refresh()
        controller.addEntry(ip: "10.0.0.1", domains: ["dev.local"])
        controller.save()

        XCTAssertEqual(engine.writtenContents,
                       ["127.0.0.1\tlocalhost\n\n10.0.0.1\tdev.local"])
        XCTAssertEqual(controller.lastStatus, .saved)
        XCTAssertFalse(controller.isDirty)
        XCTAssertNil(controller.lastError)
    }

    // 14. 调用序钉值（N8）：write 失败 → **备份文件仍存在且含原内容**
    //     （备份先于写；备份源 = ① engine.read() 的当前盘内容）
    func test_save_backs_up_before_write() throws {
        engine.content = "original\n"
        controller.refresh()
        controller.addEntry(ip: "10.0.0.1", domains: ["dev.local"])
        engine.writeError = .shellFailed("cp: /etc/hosts: Permission denied")
        controller.save()

        let backups = store.backups()
        XCTAssertEqual(backups.count, 1, "N8: 写失败备份仍已创建（备份先于写）")
        XCTAssertEqual(try content(of: backups[0]), "original\n",
                       "N8: 备份源 = 写前盘内容")
        XCTAssertTrue(controller.isDirty, "写失败 → dirty 保留")
    }

    // 15. 授权取消：.authCanceled → lastError 置、dirty 保留、无成功状态行
    func test_save_auth_canceled_keeps_dirty() {
        engine.content = "x\n"
        controller.refresh()
        controller.addEntry(ip: "10.0.0.1", domains: ["dev.local"])
        engine.writeError = .authCanceled
        controller.save()

        XCTAssertEqual(controller.lastError, .authCanceled)
        XCTAssertTrue(controller.isDirty)
        XCTAssertNil(controller.lastStatus, "无成功状态行（回读不一致 → 判失败）")
    }

    // 16. N6 回读裁决：write 抛错（apply=false → 回读不一致）→ 判失败
    func test_save_readback_mismatch_is_failure() {
        engine.content = "old\n"
        controller.refresh()
        controller.addEntry(ip: "10.0.0.1", domains: ["dev.local"])
        engine.writeError = .shellFailed("boom")
        controller.save()

        XCTAssertEqual(controller.lastError, .shellFailed("boom"), "lastError = 原抛错")
        XCTAssertTrue(controller.isDirty, "判失败 → dirty 保留")
        XCTAssertNil(controller.lastStatus)
    }

    // 17. N6 钉值：write 抛错但回读一致（applyContentOnWriteError=true）→
    //     判成功降级警告：lastStatus .flushWarning、dirty 清、lastError 清
    func test_save_write_error_readback_match_success_with_flush_warning() {
        engine.content = "old\n"
        controller.refresh()
        controller.addEntry(ip: "10.0.0.1", domains: ["dev.local"])
        let expected = "old\n\n10.0.0.1\tdev.local"
        engine.writeError = .shellFailed("dscacheutil: flush failed")
        engine.applyContentOnWriteError = true
        controller.save()

        XCTAssertEqual(engine.writtenContents, [expected])
        XCTAssertEqual(controller.lastStatus, .flushWarning)
        XCTAssertFalse(controller.isDirty)
        XCTAssertNil(controller.lastError)
    }

    // 18. owner 裁决钉值：保存不重验全表——存量不规整主机名（下划线）原样
    //     通过，永不阻塞保存；serialize 原样输出不规直行
    func test_existing_irregular_hostname_does_not_block_save() {
        engine.content = "10.0.0.1 dev_server.local\n127.0.0.1\tlocalhost\n"
        controller.refresh()
        XCTAssertEqual(controller.entries.count, 2, "不规直行（首 token 合法 IP）入列")

        controller.updateEntry(id: controller.entries[1].id,
                               ip: "127.0.0.1", domains: ["localhost", "loopback.local"])
        controller.save()

        XCTAssertEqual(controller.lastStatus, .saved, "owner 裁决：不规整存量不阻塞保存")
        XCTAssertEqual(engine.writtenContents,
                       ["10.0.0.1 dev_server.local\n127.0.0.1\tlocalhost loopback.local\n"],
                       "不规直行 serialize 原样；编辑行走 canonical")
        XCTAssertFalse(controller.isDirty)
    }

    // 19. restore 同管线（N7/N8）：先备份当前（回滚也留痕）→ 写备份内容
    func test_restore_uses_same_pipeline() throws {
        engine.content = "current\n"
        controller.refresh()
        let old = try store.backup(content: "1.2.3.4 old.example\n")

        controller.restore(old)

        XCTAssertEqual(engine.writtenContents, ["1.2.3.4 old.example\n"],
                       "restore 写入的 = 备份内容")
        let backups = store.backups()
        XCTAssertEqual(backups.count, 2, "restore 先备份当前（回滚也留痕）")
        XCTAssertEqual(try content(of: backups[0]), "current\n", "新→旧：最新 = restore 时的当前盘内容")
        XCTAssertEqual(try content(of: backups[1]), "1.2.3.4 old.example\n")
    }

    // 20. restore 成功：dirty 清 + lastStatus .restored + 文档与盘一致
    func test_restore_success_sets_restored_status() throws {
        engine.content = "current\n"
        controller.refresh()
        controller.addEntry(ip: "10.0.0.9", domains: ["dirty.local"])
        XCTAssertTrue(controller.isDirty)
        let old = try store.backup(content: "1.2.3.4 restored.example\n")

        controller.restore(old)

        XCTAssertEqual(controller.lastStatus, .restored)
        XCTAssertFalse(controller.isDirty)
        XCTAssertNil(controller.lastError)
        XCTAssertEqual(controller.entries.count, 1, "restore 成功后文档 = 恢复内容")
        XCTAssertEqual(controller.entries[0].ip, "1.2.3.4")
    }
}