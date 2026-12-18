import Combine
import Foundation
import os

/// 一次 apply/undo 的计数汇总（UI banner 用，P13）。
public struct RenameSummary: Equatable, Sendable {
    public let renamed: Int
    public let skipped: Int
    public let failed: Int
    public init(renamed: Int, skipped: Int, failed: Int) {
        self.renamed = renamed
        self.skipped = skipped
        self.failed = failed
    }
}

/// PowerRename 控制器（设计 D1/D4/D5 + Q4 列表跟随磁盘现实）。
/// 沿 OCRPickerController 先例：@MainActor ObservableObject，Kit 层可单测。
///
/// 语义边界：
/// 1. addFiles 统一入口（P2/P3/P4）：常规文件（含隐藏）直接入列，
///    standardizedFileURL.path 去重；目录 → 枚举顶层常规文件（不递归）；
///    包目录（.app/.bundle 等）与其他非例行 → 忽略 + Logger。
/// 2. items 为计算属性（P11）：files/rule 变化即重算，无 @Published 同步问题。
/// 3. applyReady（P8/P10）：无 ready 项 no-op（UI 已禁用，防御性）；否则
///    planner.apply → files 成功项换新路径、失败/非 ready 项留原路径（保持顺序）
///    → summary 计数 → 撤销槽置新批。
/// 4. undoLastBatch（P9/P10）：guard canUndo（仅最近一批、未作废、非空）；
///    planner.undo → files 成功项回退旧路径 → summary（skipped 恒 0）→ 槽作废。
/// 5. removeFiles（P14）：按索引剔行；summary 置 nil（陈旧）。
@MainActor
public final class PowerRenameController: ObservableObject {
    /// 包目录扩展名（P4：忽略 + Logger；设计 D1「.app/.bundle 等」最小集）。
    private static let bundleExtensions: Set<String> = ["app", "bundle"]

    private static let logger = Logger(subsystem: "com.exitcode139.handybar",
                                      category: "PowerRename")

    /// 当前文件列表（canonical：standardizedFileURL，P2 去重口径）。
    @Published public private(set) var files: [URL] = []

    /// 当前规则（UI 双向绑定；变化 → items 计算属性自动重算）。
    @Published public var rule = RenameRule()

    /// 最近一次 apply/undo 的计数汇总（nil = 尚无或已因剔行清除）。
    @Published public private(set) var summary: RenameSummary?

    /// 撤销槽（D5/P9）：仅最近一批；undo 后置 lastBatchUndone 作废。
    /// @Published private(set)——canUndo 需驱动 UI（实现钉死）。
    @Published public private(set) var lastBatch: RenameBatch?

    /// 撤销槽作废标志：undoLastBatch 成功后 true（槽失效，直至下次 apply 复位）。
    @Published public private(set) var lastBatchUndone = false

    /// 计算属性（P11）：files/rule 变化即重算，无 @Published 同步问题。
    public var items: [RenameItem] { planner.plan(files: files, rule: rule) }

    /// 撤销可用性（P9）：最近一批非空、未作废且含成功移动。
    public var canUndo: Bool {
        guard !lastBatchUndone, let batch = lastBatch else { return false }
        return !batch.isEmpty
    }

    private let planner: RenamePlanner
    private let fileManager = FileManager.default

    public init(planner: RenamePlanner = RenamePlanner()) {
        self.planner = planner
    }

    // MARK: - Public API

    /// 添加文件（统一入口，P2/P3/P4）：逐 URL——常规文件（含隐藏，P3）直接入列
    /// （standardizedFileURL.path 去重，P2）；目录 → 枚举顶层常规文件（不递归）
    /// 逐个入列；包目录（.app/.bundle 等）忽略 + Logger；其他非例行忽略 + Logger。
    public func addFiles(_ urls: [URL]) {
        var seen = Set(files.map(\.path))     // files 已 canonical → path 即去重口径
        var added: [URL] = []

        func enqueue(_ url: URL) {
            let canonical = url.standardizedFileURL
            if seen.insert(canonical.path).inserted {
                added.append(canonical)
            }
        }

        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey]) else {
                Self.logger.error("addFiles ignored (type unresolvable): \(url.path, privacy: .public) (ignored)")
                continue
            }
            if values.isRegularFile == true {
                enqueue(url)                              // P3：隐藏文件一视同仁
            } else if values.isDirectory == true {
                if Self.bundleExtensions.contains(url.pathExtension.lowercased()) {
                    Self.logger.notice("addFiles ignored bundle: \(url.path, privacy: .public) (ignoredBundle)")
                    continue
                }
                // P4：仅顶层常规文件，不递归
                let entries = (try? fileManager.contentsOfDirectory(at: url,
                                                                    includingPropertiesForKeys: [.isRegularFileKey])) ?? []
                for entry in entries {
                    let entryValues = try? entry.resourceValues(forKeys: [.isRegularFileKey])
                    if entryValues?.isRegularFile == true {
                        enqueue(entry)
                    } else if Self.bundleExtensions.contains(entry.pathExtension.lowercased()) {
                        Self.logger.notice("addFiles ignored bundle in \(url.path, privacy: .public): \(entry.path, privacy: .public) (ignoredBundle)")
                    }
                    // 其余（子目录等）静默跳过——P4 不递归
                }
            } else {
                Self.logger.error("addFiles ignored non-regular: \(url.path, privacy: .public) (ignored)")
            }
        }
        files.append(contentsOf: added)
    }

    /// 剔除行（P14）：按 files 索引移除；items 自动重算；summary 置 nil（陈旧）。
    public func removeFiles(at offsets: IndexSet) {
        files = files.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        summary = nil
    }

    /// 应用（P8/P10）：UI 确认后调用（confirmationDialog，P12）。无 ready 项 →
    /// no-op（UI 已禁用，防御性）。否则 planner.apply → files 中成功项换新路径、
    /// 失败/非 ready 项留原路径（保持顺序，列表跟随磁盘现实）→ summary 计数
    /// （P13）→ 撤销槽置新批 + undone 标志复位。
    public func applyReady() {
        let planned = items
        guard planned.contains(where: { $0.status == .ready }) else { return }
        let (results, batch) = planner.apply(planned)

        // P10：成功项换新路径，其余留原路径；顺序 = planned（= files）顺序
        var targets: [URL: URL] = [:]
        for outcome in results where outcome.succeeded {
            targets[outcome.sourceURL] = outcome.targetURL
        }
        files = planned.map { targets[$0.oldURL] ?? $0.oldURL }

        // P13：计数如实来自 planner 结果（A1——失败细节已由 planner 逐条 Logger）
        summary = RenameSummary(renamed: results.filter(\.succeeded).count,
                                skipped: planned.filter { $0.status != .ready }.count,
                                failed: results.filter { !$0.succeeded }.count)
        lastBatch = batch
        lastBatchUndone = false
    }

    /// 撤销（P9/P10）：guard canUndo（仅最近一批、未作废、非空）；planner.undo →
    /// files 成功项回退旧路径（失败项留新路径——磁盘现实）→ summary（skipped 恒 0）
    /// → 槽作废（lastBatchUndone = true）。
    public func undoLastBatch() {
        guard !lastBatchUndone, let batch = lastBatch, !batch.isEmpty else { return }
        let outcomes = planner.undo(batch)

        var restored: [URL: URL] = [:]
        for outcome in outcomes where outcome.succeeded {
            restored[outcome.sourceURL] = outcome.targetURL
        }
        files = files.map { restored[$0] ?? $0 }

        summary = RenameSummary(renamed: outcomes.filter(\.succeeded).count,
                                skipped: 0,
                                failed: outcomes.filter { !$0.succeeded }.count)
        lastBatchUndone = true
    }
}