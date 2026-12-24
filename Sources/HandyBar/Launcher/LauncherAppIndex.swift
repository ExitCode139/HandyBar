import Foundation

/// 已安装应用条目（⑭ T2）：显示名 + bundleID + URL（图标按 URL 懒加载）。
struct LauncherApp: Equatable {
    let name: String
    let bundleIdentifier: String?
    let url: URL
}

/// 应用索引（⑭ 设计 §5）：扫根收集 .app bundle → bundleID 去重（首见优先）。
/// 根序钉死：/Applications → /System/Applications → Utilities → /Applications/Utilities
/// → ~/Applications（用户根最后，重复时 /Applications 优先）。
/// 仅顶层枚举（嵌套 bundle 经显式 Utilities 根覆盖）；跳过 `.` 前缀项。
enum LauncherAppIndex {
    static let defaultRoots: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/System/Applications"),
        URL(fileURLWithPath: "/System/Applications/Utilities"),
        URL(fileURLWithPath: "/Applications/Utilities"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
    ]

    static func scan(roots: [URL] = defaultRoots, fileManager: FileManager = .default) -> [LauncherApp] {
        var seenIDs = Set<String>()
        var apps: [LauncherApp] = []
        for root in roots {
            guard let entries = try? fileManager.contentsOfDirectory(at: root,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]) else { continue }
            for url in entries where url.pathExtension == "app" {
                let bundle = Bundle(url: url)
                if let id = bundle?.bundleIdentifier {
                    guard seenIDs.insert(id).inserted else { continue }
                }
                let name = fileManager.displayName(atPath: url.path)
                apps.append(LauncherApp(name: name,
                                        bundleIdentifier: bundle?.bundleIdentifier,
                                        url: url))
            }
        }
        return apps
    }
}