import Combine
import Foundation

/// hosts 模块控制器（N8，@MainActor ObservableObject，沿 LightSwitchController 形态）。
/// 核心不变量：
/// - **save 调用序钉值（N8）**：① `engine.read()` 取当前盘内容（备份源；
///   失败 → 如实报错，**不备份不写**）→ ② `backupStore.backup`（含剪旧）→
///   ③ `engine.write(serialize(document))` → ④ 回读裁决（N6）→ 成功清
///   dirty/error + `lastStatus`。
/// - **restore 同管线（N7）**：写备份内容；先备份当前——回滚也留痕；成功
///   `.restored` + 文档同步为恢复内容（内存态与盘一致）。
/// - **校验门在编辑边界（N3 + owner 裁决）**：add/update 过门才进列表；
///   **保存不重验全表**——存量不规整主机名（下划线等）serialize 原样通过，
///   永不阻塞保存（测试 18 钉值）。
@MainActor
public final class HostsController: ObservableObject {
    @Published public private(set) var entries: [HostsEntry] = []
    /// 上次 refresh/save 后有增/改/删（N8）。
    @Published public private(set) var isDirty: Bool = false
    /// 最近一次诚实错误（A1）；写入成功时清除（编辑 add/update 成功不清——终审 T3-③）。
    @Published public private(set) var lastError: HostsError?
    /// 最近一次写入结果状态（N6/N8）。
    @Published public private(set) var lastStatus: HostsStatus?
    /// 备份列表（新→旧）；refresh 与每次成功备份后更新。
    @Published public private(set) var backups: [HostsBackup] = []

    private let engine: HostsEngine
    private let backupStore: HostsBackupStore
    private var document = HostsDocument(segments: [])

    public init(engine: HostsEngine, backupStore: HostsBackupStore) {
        self.engine = engine
        self.backupStore = backupStore
    }

    // MARK: - Public API

    /// N8：read → parse → entries + backups 列表，清 dirty/error/status；
    /// 读失败 → lastError、entries 空（诚实）。
    public func refresh() {
        do {
            let content = try engine.read()
            document = HostsFileParser.parse(content)
            entries = document.entries
            backups = backupStore.backups()
            isDirty = false
            lastError = nil
            lastStatus = nil
        } catch {
            lastError = Self.mapError(error)
            document = HostsDocument(segments: [])
            entries = []
        }
    }

    /// N3 门：ip 合法 + domains ≥1 且全合法 → 追加 segment（isEdited=true,
    /// raw=""；设计裁决：追加位置 = 文件末尾，hosts 语义位置无关）+ dirty；
    /// 非法 → lastError、不进列表。
    public func addEntry(ip: String, domains: [String]) {
        if let error = Self.validateEdit(ip: ip, domains: domains) {
            lastError = error
            return
        }
        let entry = HostsEntry(id: UUID(), ip: ip, domains: domains,
                               comment: nil, raw: "", isEdited: true)
        document.segments.append(.entry(entry))
        entries = document.entries
        isDirty = true
    }

    /// 同 addEntry 的 N3 门；按 id 命中更新（comment 保留——v1 不可编辑；
    /// isEdited=true → serialize 走 canonical）。id 未命中 → 无操作。
    public func updateEntry(id: UUID, ip: String, domains: [String]) {
        if let error = Self.validateEdit(ip: ip, domains: domains) {
            lastError = error
            return
        }
        guard let index = document.segments.firstIndex(where: {
            if case .entry(let entry) = $0 { return entry.id == id }
            return false
        }), case .entry(let existing) = document.segments[index] else { return }
        document.segments[index] = .entry(HostsEntry(
            id: existing.id, ip: ip, domains: domains,
            comment: existing.comment, raw: existing.raw, isEdited: true))
        entries = document.entries
        isDirty = true
    }

    /// 移除 segment + dirty（id 未命中 → 无操作、不置 dirty）。
    public func deleteEntry(id: UUID) {
        let countBefore = document.segments.count
        document.segments.removeAll {
            if case .entry(let entry) = $0 { return entry.id == id }
            return false
        }
        guard document.segments.count != countBefore else { return }
        entries = document.entries
        isDirty = true
    }

    /// N8 调用序钉值：serialize(document) 走公共写管线；成功 `.saved`。
    public func save() {
        performWrite(contentToWrite: HostsFileParser.serialize(document),
                     statusOnSuccess: .saved, reparseOnSuccess: false)
    }

    /// N7：restore = 读备份内容 → 与保存完全相同的管线（含先备份当前——
    /// 回滚也留痕）；成功 `.restored` + 文档重解析为恢复内容（状态与盘一致，
    /// 后续保存不会把恢复静默顶回旧文档）。
    public func restore(_ backup: HostsBackup) {
        let content: String
        do {
            content = try String(contentsOf: backup.url, encoding: .utf8)
        } catch {
            lastError = .unknown(error.localizedDescription)
            return
        }
        performWrite(contentToWrite: content,
                     statusOnSuccess: .restored, reparseOnSuccess: true)
    }

    // MARK: - Private

    /// 公共写管线（N8/N6）：① 读当前盘内容（备份源；失败 → 如实报错，不备份
    /// 不写）→ ② 备份当前（含剪旧；**备份先于写** = 调用序钉值）→ ③ 写 →
    /// ④ 回读裁决（N6）。`reparseOnSuccess`：restore 成功后用所写内容重解析
    /// 文档（save 无需——serialize(document) 即所写，重解析只会无谓换 id）。
    private func performWrite(contentToWrite: String, statusOnSuccess: HostsStatus,
                              reparseOnSuccess: Bool) {
        // ① 当前盘内容（备份源）
        let current: String
        do {
            current = try engine.read()
        } catch {
            lastError = Self.mapError(error)
            return
        }
        // ② 备份当前内容（含剪旧）
        do {
            _ = try backupStore.backup(content: current)
            backups = backupStore.backups()
        } catch {
            lastError = .unknown(error.localizedDescription)
            return
        }
        // ③ 写
        do {
            try engine.write(contentToWrite)
            finishSuccess(status: statusOnSuccess, writtenContent: contentToWrite,
                          reparse: reparseOnSuccess)
        } catch {
            // ④ 回读裁决（N6）：一致 → 写实际已落盘（刷新失败降级）→ 警告成功；
            // 不一致 → 判失败（lastError = 原抛错，dirty 保留）。
            if let readBack = try? engine.read(), readBack == contentToWrite {
                finishSuccess(status: .flushWarning, writtenContent: contentToWrite,
                              reparse: reparseOnSuccess)
            } else {
                lastError = Self.mapError(error)
            }
        }
    }

    private func finishSuccess(status: HostsStatus, writtenContent: String, reparse: Bool) {
        lastStatus = status
        lastError = nil
        isDirty = false
        if reparse {
            document = HostsFileParser.parse(writtenContent)
            entries = document.entries
        }
    }

    /// N3 编辑边界门：nil = 通过；否则返回应置的 lastError。
    /// domains ≥1（T1 评审转达项：新增/编辑表单路径必须拒空）。
    private static func validateEdit(ip: String, domains: [String]) -> HostsError? {
        guard HostsValidator.isValidIPv4(ip) || HostsValidator.isValidIPv6(ip) else {
            return .invalidIP(ip)
        }
        guard !domains.isEmpty else { return .invalidHostname("") }
        for domain in domains where !HostsValidator.isValidHostname(domain) {
            return .invalidHostname(domain)
        }
        return nil
    }

    private static func mapError(_ error: Error) -> HostsError {
        if let hostsError = error as? HostsError { return hostsError }
        return .unknown(error.localizedDescription)
    }
}