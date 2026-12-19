import Foundation

/// 一次备份记录（N7）：url = 备份文件（id）；createdAt = 文件创建时间。
public struct HostsBackup: Hashable, Sendable, Identifiable {
    public let url: URL
    public let createdAt: Date
    public var id: URL { url }
}

/// hosts 备份存储（N7 钉值）：目录 = ~/Library/Application Support/HandyBar/
/// hosts-backups/（Kit 内自算，沿 UpscalerController.appSupportDirectory 先例；
/// 测试注入临时目录）；命名 `hosts-<yyyy-MM-dd-HHmmss>.backup`（同秒冲突 →
/// 追加 `-<n>` 后缀）；**每次备份后剪旧留最近 5 份**。排序按文件创建时间
/// 新→旧（同秒冲突时文件名字典序不保证时间序——`-<n>` 后缀会排在基名之前，
/// 故以 creationDate 为准，名字仅做同刻平手裁决）。
public final class HostsBackupStore {
    /// N7 钉值：保留最近 5 份。
    public static let keepCount = 5

    private let directory: URL

    /// directory nil → 默认目录（Kit 内自算，沿 UpscalerController 先例）。
    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory()
    }

    /// 备份列表（新→旧，按文件创建时间；同刻平手按文件名）。
    public func backups() -> [HostsBackup] {
        Self.backupURLs(in: directory).map { url in
            HostsBackup(url: url, createdAt: Self.creationDate(of: url) ?? .distantPast)
        }
        .sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.url.lastPathComponent > rhs.url.lastPathComponent
        }
    }

    /// 创建备份（content → `hosts-<ts>.backup`，目录缺失自动创建）+
    /// 剪旧留 5（N7）。失败抛错（IO）——controller 据此中止写入（备份先于写）。
    @discardableResult
    public func backup(content: String) throws -> HostsBackup {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.makeTimestampFormatter().string(from: Date())
        var url = directory.appendingPathComponent("hosts-\(stamp).backup")
        // 同秒冲突 → 追加 -<n> 后缀（N7）
        var counter = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("hosts-\(stamp)-\(counter).backup")
            counter += 1
        }
        try content.write(to: url, atomically: true, encoding: .utf8)
        let createdAt = Self.creationDate(of: url) ?? Date()
        pruneOldBackups()
        return HostsBackup(url: url, createdAt: createdAt)
    }

    // MARK: - Private

    /// 剪旧：留最近 `keepCount` 份，删最旧多余（best-effort——剪旧失败不
    /// 影响备份本身，下次备份再剪）。
    private func pruneOldBackups() {
        let all = backups()
        guard all.count > Self.keepCount else { return }
        for backup in all.dropFirst(Self.keepCount) {
            try? FileManager.default.removeItem(at: backup.url)
        }
    }

    /// 默认目录（沿 UpscalerController.appSupportDirectory 先例，Kit 内自算）。
    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("HandyBar", isDirectory: true)
            .appendingPathComponent("hosts-backups", isDirectory: true)
    }

    /// 目录内 `hosts-*.backup` 文件（未排序；目录不存在 → 空）。
    private static func backupURLs(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { $0.hasPrefix("hosts-") && $0.hasSuffix(".backup") }
            .map { directory.appendingPathComponent($0) }
    }

    private static func creationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }

    /// N7 命名时间戳格式（字典序 = 时间序的载体；en_US_POSIX 防历法漂移）。
    /// 每次调用新建（DateFormatter 非线程安全；备份低频，成本可忽略）。
    private static func makeTimestampFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }
}