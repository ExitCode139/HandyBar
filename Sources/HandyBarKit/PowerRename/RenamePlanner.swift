import Foundation
import Darwin
import os

/// 重命名计划器（设计 D2/D3）：plan = 纯逻辑 + 只读磁盘探测（fileExists/stat），
/// 不写盘；apply/undo = 磁盘层（FileManager 移动，冲突跳过不覆盖，P8/P9）。
public struct RenamePlanner: Sendable {
    /// 日志约定（沿 PowerOCR/Upscaler 先例）；plan 本身零日志——纯产出，
    /// 日志留给 apply/undo 的失败项（A1：不伪造、不静默吞错）。
    private static let logger = Logger(subsystem: "com.exitcode139.handybar",
                                      category: "PowerRename")

    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// 逐项计划（设计 D2/D3 + 钉值 P5/P6/P7）。纯逻辑 + 只读磁盘探测（fileExists/stat）。
    public func plan(files: [URL], rule: RenameRule) -> [RenameItem] {
        // P6（owner 裁决 2026-12-17 修订 B）：find 为空 → 规则未定义，全部文件按
        // noChange 列出（newName 空 → 预览行省略箭头段，只显旧名 + 「无变化」；
        // PowerToys 式「拖入即列」，字面/正则两模式同语义）
        guard !rule.find.isEmpty else {
            return files.map { RenameItem(oldURL: $0, newName: "", status: .noChange) }
        }

        // 正则构造失败 → 整表 ruleError（P5：ruleError 优先级最高）
        var regex: NSRegularExpression?
        if rule.useRegex {
            do {
                regex = try NSRegularExpression(pattern: rule.find, options: [])
            } catch {
                return files.map { RenameItem(oldURL: $0, newName: "", status: .ruleError) }
            }
        }

        // P7：已被 ready 项认领的 target 路径集合（仅 ready 认领）
        var claimedTargets = Set<String>()
        var items: [RenameItem] = []
        items.reserveCapacity(files.count)

        for url in files {
            let basename = url.lastPathComponent
            // 替换：字面（区分大小写全量）或正则（模板语义 $1，Q2 裁决）
            let newName: String
            if let regex {
                let range = NSRange(location: 0, length: (basename as NSString).length)
                newName = regex.stringByReplacingMatches(in: basename, options: [],
                                                         range: range, withTemplate: rule.replace)
            } else {
                newName = basename.replacingOccurrences(of: rule.find, with: rule.replace)
            }

            // P5：空名或含 "/" → invalid；与源名精确相等 → noChange
            if newName.isEmpty || newName.contains("/") {
                items.append(RenameItem(oldURL: url, newName: newName, status: .invalid))
                continue
            }
            if newName == basename {
                items.append(RenameItem(oldURL: url, newName: newName, status: .noChange))
                continue
            }

            // 路径不变：target = 源目录 + newName（设计 D2）
            let target = url.deletingLastPathComponent().appendingPathComponent(newName)

            // 磁盘冲突：target 已存在且非同一文件。
            // P1 同文件判定：stat st_dev+st_ino（覆盖大小写不敏感卷 case-variant
            // 自碰撞，Q3 裁决）；stat 失败 → 判非同文件（保守 → conflict）。
            if fileManager.fileExists(atPath: target.path), !Self.isSameFile(url, target) {
                items.append(RenameItem(oldURL: url, newName: newName, status: .conflict))
                continue
            }
            // 计划内重名（P7）：更早的 ready 项已认领同 target 路径 → conflict
            if claimedTargets.contains(target.path) {
                items.append(RenameItem(oldURL: url, newName: newName, status: .conflict))
                continue
            }
            claimedTargets.insert(target.path)
            items.append(RenameItem(oldURL: url, newName: newName, status: .ready))
        }
        return items
    }

    /// P1 同文件判定：对两 URL 各 stat()，st_dev+st_ino 全等 → 同文件；
    /// 任一 stat 失败 → false（保守判非同文件，已存在的 target 按 conflict 处理）。
    private static func isSameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        var lhsStat = stat()
        var rhsStat = stat()
        guard statFile(lhs, &lhsStat), statFile(rhs, &rhsStat) else { return false }
        return lhsStat.st_dev == rhsStat.st_dev && lhsStat.st_ino == rhsStat.st_ino
    }

    private static func statFile(_ url: URL, _ buf: inout stat) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return stat(path, &buf) == 0
        }
    }
}

/// 单项执行结果。source/target = 意图移动的两端（无论成败）。
public struct RenameApplyOutcome: Equatable, Sendable {
    public let sourceURL: URL
    public let targetURL: URL
    public let succeeded: Bool
    public let failureReason: String?   // 错误描述；Logger 用，UI 只呈现计数
}

/// 一次成功批次的移动记录（撤销依据）。
public struct RenameMove: Equatable, Sendable {
    public let from: URL
    public let to: URL
    public init(from: URL, to: URL) {
        self.from = from
        self.to = to
    }
}

public struct RenameBatch: Equatable, Sendable {
    public let moves: [RenameMove]      // apply 成功项，按 items 顺序
    public var isEmpty: Bool { moves.isEmpty }
    public init(moves: [RenameMove]) {
        self.moves = moves
    }
}

extension RenamePlanner {
    /// 执行 .ready 项（P8：内部过滤；非 ready 忽略）。部分失败不阻塞整批（逐项结果 +
    /// Logger 诚实记录，A1）。返回 ready 项逐项结果 + 成功批次。
    /// 不重新探测冲突——plan 之后的磁盘变化由 moveItem 失败如实暴露（测试 16 即此路径）。
    @discardableResult
    public func apply(_ items: [RenameItem]) -> (results: [RenameApplyOutcome], batch: RenameBatch) {
        var results: [RenameApplyOutcome] = []
        var moves: [RenameMove] = []
        for item in items where item.status == .ready {
            let target = item.oldURL.deletingLastPathComponent().appendingPathComponent(item.newName)
            do {
                try fileManager.moveItem(at: item.oldURL, to: target)
                results.append(RenameApplyOutcome(sourceURL: item.oldURL, targetURL: target,
                                                  succeeded: true, failureReason: nil))
                moves.append(RenameMove(from: item.oldURL, to: target))
            } catch {
                let from = item.oldURL.lastPathComponent
                let to = target.lastPathComponent
                Self.logger.error("apply move failed: \(from, privacy: .public) → \(to, privacy: .public): \(String(describing: error), privacy: .public) (applyFailed)")
                results.append(RenameApplyOutcome(sourceURL: item.oldURL, targetURL: target,
                                                  succeeded: false,
                                                  failureReason: error.localizedDescription))
            }
        }
        return (results, RenameBatch(moves: moves))
    }

    /// 逆序撤销（P9）：move to→from；from 被占（fileExists 且非同一文件，P1 同判定）→
    /// 跳过 + failed 结果（不伪造）。空批次 → [] 幂等。
    @discardableResult
    public func undo(_ batch: RenameBatch) -> [RenameApplyOutcome] {
        var outcomes: [RenameApplyOutcome] = []
        for move in batch.moves.reversed() {
            // 旧路径被占且非同一文件（case-only 撤销时 to/from 同 inode → 不拦）→ 跳过
            if fileManager.fileExists(atPath: move.from.path), !Self.isSameFile(move.to, move.from) {
                let occupied = move.from.lastPathComponent
                Self.logger.error("undo skipped: \(occupied, privacy: .public) occupied by another file (undoSkipped)")
                outcomes.append(RenameApplyOutcome(sourceURL: move.to, targetURL: move.from,
                                                   succeeded: false,
                                                   failureReason: "target path already exists"))
            } else {
                do {
                    try fileManager.moveItem(at: move.to, to: move.from)
                    outcomes.append(RenameApplyOutcome(sourceURL: move.to, targetURL: move.from,
                                                       succeeded: true, failureReason: nil))
                } catch {
                    let from = move.to.lastPathComponent
                    let to = move.from.lastPathComponent
                    Self.logger.error("undo move failed: \(from, privacy: .public) → \(to, privacy: .public): \(String(describing: error), privacy: .public) (undoFailed)")
                    outcomes.append(RenameApplyOutcome(sourceURL: move.to, targetURL: move.from,
                                                       succeeded: false,
                                                       failureReason: error.localizedDescription))
                }
            }
        }
        return outcomes
    }
}