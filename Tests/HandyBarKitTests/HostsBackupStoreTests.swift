import XCTest
import HandyBarKit

/// HostsBackupStore 测试（4 例，N7 钉值，计划 §0）：命名备份创建 / 剪旧留 5 /
/// 新→旧排序 / 目录自动创建。全部注入临时目录（setUp 建、tearDown 删），
/// 不触真实 Application Support。
final class HostsBackupStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HostsBackupStoreTests-\(UUID().uuidString)", isDirectory: true)
        tempDir = dir
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // 1. 备份创建命名文件：hosts-<yyyy-MM-dd-HHmmss>.backup 存在 + 内容一致
    func test_backup_creates_named_file() throws {
        let store = HostsBackupStore(directory: tempDir)
        let backup = try store.backup(content: "127.0.0.1\tlocalhost\n")

        let names = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertEqual(names.count, 1)
        let name = names[0]
        let pattern = #"^hosts-\d{4}-\d{2}-\d{2}-\d{6}\.backup$"#
        XCTAssertNotNil(name.range(of: pattern, options: .regularExpression),
                        "N7 命名钉值 hosts-<ts>.backup，实际: \(name)")
        XCTAssertEqual(backup.url.lastPathComponent, name)

        let written = try String(contentsOf: backup.url, encoding: .utf8)
        XCTAssertEqual(written, "127.0.0.1\tlocalhost\n")
    }

    // 2. 剪旧留 5：造 7 份 → 留最近 5，删最旧 2（N7）
    func test_prune_keeps_five_newest() throws {
        let store = HostsBackupStore(directory: tempDir)
        for index in 1...7 {
            try store.backup(content: "content-\(index)")
        }

        let names = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertEqual(names.count, 5, "N7: 剪旧后恰留 5 份")

        let remainingContents = store.backups().map { backup in
            (try? String(contentsOf: backup.url, encoding: .utf8)) ?? "<unreadable>"
        }
        XCTAssertEqual(remainingContents.sorted(),
                       ["content-3", "content-4", "content-5", "content-6", "content-7"],
                       "N7: 最旧 2 份（content-1/2）被剪")
    }

    // 3. 列表新→旧（backups() 排序钉值）
    func test_backups_newest_first() throws {
        let store = HostsBackupStore(directory: tempDir)
        let first = try store.backup(content: "first")
        let second = try store.backup(content: "second")
        let third = try store.backup(content: "third")

        XCTAssertEqual(store.backups(), [third, second, first])
    }

    // 4. 目录不存在 → backup 自动创建（含中间目录）
    func test_backup_creates_directory_if_missing() throws {
        let missing = tempDir.appendingPathComponent("nested/backups", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))

        let store = HostsBackupStore(directory: missing)
        let backup = try store.backup(content: "x")

        XCTAssertTrue(FileManager.default.fileExists(atPath: missing.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.url.path))
    }
}