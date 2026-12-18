import Combine
import Foundation
import os

/// 一次 apply/undo 的计数汇总（UI banner 用，P14）。
public struct ResizeSummary: Equatable, Sendable {
    public let resized: Int
    public let skipped: Int
    public let failed: Int
}

/// ImageResizer 控制器（设计 D1/D4 + P11 列表跟随磁盘现实）。
/// 沿 PowerRenameController 先例：@MainActor ObservableObject，Kit 层可单测。
///
/// 语义边界：
/// 1. addFiles 统一入口（沿 PowerRenameController 先例）：常规文件（含隐藏）
///    直接入列（standardizedFileURL.path 去重）；目录 → 枚举顶层常规文件（不
///    递归）；包目录（.app/.bundle 等）与其他非例行 → 忽略 + Logger（P23）。
/// 2. items 为计算属性（P12）：files/spec 变化即重算，无 @Published 同步问题。
/// 3. applyReady（P9/P11）：无 ready 项 no-op（UI 已禁用，防御性）；否则
///    planner.apply（spec 必选，裁决⑥）→ **files 不变**（源完好——与
///    PowerRename 的本质区别）→ summary 计数（A1 诚实）→ 撤销槽置新批。
/// 4. undoLastBatch（P10）：guard canUndo（仅最近一批、未作废、非空）；
///    planner.undo 删除生成文件 → summary（skipped 恒 0）→ 槽作废。
///    files 不变（源始终完好）。
/// 5. removeFiles（P15）：按索引剔行；summary 置 nil（陈旧）。
@MainActor
public final class ImageResizerController: ObservableObject {
    /// 包目录扩展名（忽略 + Logger；设计 D1「.app/.bundle 等」最小集，沿先例）。
    private static let bundleExtensions: Set<String> = ["app", "bundle"]

    private static let logger = Logger(subsystem: "com.exitcode139.handybar",
                                      category: "ImageResizer")

    /// 当前文件列表（canonical：standardizedFileURL，去重口径）。
    @Published public private(set) var files: [URL] = []

    /// 当前规格（UI 双向绑定；变化 → items 计算属性自动重算）。默认 P24。
    @Published public var spec = ResizeSpec()

    /// 最近一次 apply/undo 的计数汇总（nil = 尚无或已因剔行清除）。
    @Published public private(set) var summary: ResizeSummary?

    /// 撤销槽（P10）：仅最近一批。@Published private(set)——canUndo 需驱动 UI
    /// （沿 PowerRenameController 钉死实现）。
    @Published private(set) var lastBatch: ResizeBatch?

    /// 撤销槽作废标志：初始 true（无批次）；apply 置 false，undo 置 true。
    @Published private(set) var lastBatchUndone: Bool = true

    /// 计算属性（P12）：files/spec 变化即重算，无 @Published 同步问题。
    public var items: [ResizeItem] { planner.plan(files: files, spec: spec) }

    /// 撤销可用性（P10）：最近一批非 nil、未作废且非空。
    public var canUndo: Bool {
        guard !lastBatchUndone, let batch = lastBatch else { return false }
        return !batch.isEmpty
    }

    private let planner: ResizePlanner
    private let fileManager = FileManager.default

    public init(planner: ResizePlanner = ResizePlanner()) {
        self.planner = planner
    }

    // MARK: - Public API

    /// 添加文件（统一入口，沿 PowerRenameController.addFiles 语义）：逐 URL——
    /// 常规文件（含隐藏）直接入列（standardizedFileURL.path 去重）；目录 →
    /// 枚举顶层常规文件（不递归）逐个入列；包目录（.app/.bundle 等）忽略 +
    /// Logger；其他非例行忽略 + Logger（P23）。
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
                enqueue(url)                              // 隐藏文件一视同仁（P3 先例）
            } else if values.isDirectory == true {
                if Self.bundleExtensions.contains(url.pathExtension.lowercased()) {
                    Self.logger.notice("addFiles ignored bundle: \(url.path, privacy: .public) (ignoredBundle)")
                    continue
                }
                // 仅顶层常规文件，不递归
                let entries = (try? fileManager.contentsOfDirectory(at: url,
                                                                    includingPropertiesForKeys: [.isRegularFileKey])) ?? []
                for entry in entries {
                    let entryValues = try? entry.resourceValues(forKeys: [.isRegularFileKey])
                    if entryValues?.isRegularFile == true {
                        enqueue(entry)
                    } else if Self.bundleExtensions.contains(entry.pathExtension.lowercased()) {
                        Self.logger.notice("addFiles ignored bundle in \(url.path, privacy: .public): \(entry.path, privacy: .public) (ignoredBundle)")
                    }
                    // 其余（子目录等）静默跳过——不递归
                }
            } else {
                Self.logger.error("addFiles ignored non-regular: \(url.path, privacy: .public) (ignored)")
            }
        }
        files.append(contentsOf: added)
    }

    /// 剔除行（P15）：按 files 索引移除；items 自动重算；summary 置 nil（陈旧）。
    public func removeFiles(at offsets: IndexSet) {
        files = files.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        summary = nil
    }

    /// 应用（P9/P11）：UI 确认后调用（P13）。无 ready 项 → no-op（UI 已禁用，
    /// 防御性；不动 summary/lastBatch）。否则 planner.apply（spec 必选，裁决⑥；
    /// plan→apply TOCTOU 为设计接受，不重探测）→ **files 不变**（源完好，P11）→
    /// summary 计数（A1 诚实：resized = ready∧成功、skipped = 非 ready 项数、
    /// failed = ready∧失败；失败细节已由 planner 逐条 Logger）→ 撤销槽置新批
    /// + undone 标志复位。
    public func applyReady() {
        let planned = items
        guard planned.contains(where: { $0.status == .ready }) else { return }
        let (results, batch) = planner.apply(planned, spec: spec)

        let readyCount = planned.filter { $0.status == .ready }.count
        let resized = results.filter(\.succeeded).count
        // 成员级构造（memberwise init 为 internal，模块内可见；钉死接口不加 public init）
        summary = ResizeSummary(resized: resized,
                                skipped: planned.count - readyCount,
                                failed: readyCount - resized)
        lastBatch = batch
        lastBatchUndone = false
    }

    /// 撤销（P10）：guard canUndo（仅最近一批、未作废、非空）；planner.undo
    /// 删除生成文件 → summary（resized = 删除成功数、skipped 恒 0、failed =
    /// 失败数——沿 PowerRename undo 复用 summary 先例）→ 槽作废
    /// （lastBatchUndone = true）。files 不变（源始终完好）。
    public func undoLastBatch() {
        guard !lastBatchUndone, let batch = lastBatch, !batch.isEmpty else { return }
        let outcomes = planner.undo(batch)

        summary = ResizeSummary(resized: outcomes.filter(\.succeeded).count,
                                skipped: 0,
                                failed: outcomes.filter { !$0.succeeded }.count)
        lastBatchUndone = true
    }
}