import Foundation
import Darwin
import os

/// 重命名计划器（设计 D2/D3）：纯逻辑 + 只读磁盘探测（fileExists/stat），
/// 不写盘——apply/undo 在 Task 2 追加。
public struct RenamePlanner: Sendable {
    /// 日志约定（沿 PowerOCR/Upscaler 先例）；plan 本身零日志——纯产出，
    /// 日志留给 apply（T2）。
    private static let logger = Logger(subsystem: "com.exitcode139.handybar",
                                      category: "PowerRename")

    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// 逐项计划（设计 D2/D3 + 钉值 P5/P6/P7）。纯逻辑 + 只读磁盘探测（fileExists/stat）。
    public func plan(files: [URL], rule: RenameRule) -> [RenameItem] {
        // P6：find 为空 → 空计划（规则未定义，非错误行）
        guard !rule.find.isEmpty else { return [] }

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