# HandyBar Phase 3 · ⑭ Launcher（应用快速启动）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** ⌥⇧L 全局热键 / 面板「Launcher」行触发：浮动搜索面板（光标所在屏顶部居中）→ 键入模糊过滤已安装应用 → ↑↓ 选择、↵ 启动并收面板、ESC/点外/再按热键收起。零 TCC 权限。

**Architecture:** Kit 层纯 Foundation 模糊评分（`LauncherFuzzy.score/rank`，TDD 钉值）+ `LauncherModule` 注册（第 11 模块）；App 层 `LauncherAppIndex`（四根+Utilities 扫描、bundleID 去重）+ `LauncherPanelWindow`（NSPanel canBecomeKey）+ `LauncherSession`（热键第五实例 / 面板生命周期 / 查询状态 / 启动编排）；接线沿 10 模块管线（environmentObject / 面板路由特例 / 钩子 / xcstrings 追加 / 冒烟）。

**Tech Stack:** Swift 5 / SwiftUI（.onKeyPress，macOS 14+ API）/ AppKit（NSPanel + NSHostingView）/ Carbon RegisterEventHotKey（复用 HotKeyRegistrar）/ NSWorkspace（icon + openApplication）/ XCTest。

**Spec:** `docs/superpowers/specs/2026-12-23-handybar-phase3-launcher-design.md`（批量豁免制 2026-12-23，controller 裁决 §11；本文钉值细化）

## Global Constraints

- macOS 15.0 起步；无签名（`CODE_SIGNING_ALLOWED=NO`）；**零新 TCC 面**（NSWorkspace 启动 app 无需授权）。
- Kit 层零 AppKit/SwiftUI（纯 Foundation）；app 层文件落 `Sources/HandyBar/Launcher/` 自含（MouseUtils P11 先例）。
- 热键第五实例：`kVK_ANSI_L = 0x25`（MacOSX26.2 SDK Events.h:232，已核）+ `optionKey | shiftKey`，signature `0x48424C4E`（"HBLN"），id 5（1–4 已占用：HBPK/HBOC/HBMS/HBZI）。
- 热键失败降级（L1 先例）：install 返回 false → registrar 已诚实日志，session 不重复日志、不 alert；面板/钩子路径不受影响。
- `.planning/` 与 `Localizable.xcstrings` 提取器噪声**永不提交**；xcstrings 只提交本计划新增的 4 键（手动 JSON 插入，不由 Xcode 提取器重写全文件）。
- 每任务 commit 一次；commit 前 `git status` 核对只含本任务文件。
- 测试基线：293 executed / 1 skipped / 0 failures（CoreML 环境性用例若复现按先例隔离归因记录，不计破坏）。本计划后预期 **306 executed / 1 skipped / 0 failures**（+12 LauncherFuzzy +1 ModuleRegistry）。

## Task 1: Kit 层——LauncherFuzzy 评分 + LauncherModule 注册（TDD）

**Files:**
- Create: `Sources/HandyBarKit/Launcher/LauncherFuzzy.swift`
- Create: `Tests/HandyBarKitTests/LauncherFuzzyTests.swift`
- Modify: `Sources/HandyBarKit/Modules/BuiltInModules.swift`（+LauncherModule，头注释 10→11）
- Modify: `Tests/HandyBarKitTests/ModuleRegistryTests.swift`（+1 测试，注释 10→11）

**评分规则（钉值，测试钉精确整数）：**

| 常量 | 值 | 语义 |
|---|---|---|
| `basePerMatch` | 10 | 每个命中字符基础分 |
| `prefixBonus` | 40 | 首个命中位于候选 index 0 |
| `runBonus` | 15 | 每对连续命中索引（matched[j+1] == matched[j]+1） |
| `boundaryBonus` | 20 | 每个命中字符紧跟词边界：前一字符 ∈ {空格, `-`, `_`} 或 camelCase 转换（前小写且现大写，按候选原大小写判） |
| `exactMatchBonus` | 500 | trim 后大小写不敏感全等 |

**算法（钉死）：**
1. `q = query.trimmingCharacters(in: .whitespaces)`；`q.isEmpty → nil`。
2. `c = candidate.trimmingCharacters(in: .whitespaces)`；匹配与边界判定均用 trim 后的 `c`。
3. 贪心子序列：`Array(c)` 左到右，`Character.lowercased()` 单字符比较命中 `Array(q)` 游标；`q` 未耗尽 → `nil`。
4. 分数 = base×q.count + prefix + run×对数 + boundary×次数 + exact；全 nil 分支除外。
5. `rank`：`limit <= 0 → []`；compactMap score 去 nil → sorted（分数降序，平票 `name(lhs) < name(rhs)` 升序）→ prefix(limit) → 保原元素。

- [ ] **Step 1: RED——写 `LauncherFuzzyTests.swift`（12 测试，全部断言精确整数/精确序列）**

```swift
import XCTest
import HandyBarKit

final class LauncherFuzzyTests: XCTestCase {
    // 1. 子序列命中：base 30 + prefix 40 + run 2 对 30 = 100
    func test_subsequence_hit_scores_prefix_and_runs() {
        XCTAssertEqual(LauncherFuzzy.score(query: "saf", candidate: "Safari"), 100)
    }
    // 2. 无匹配
    func test_no_match_returns_nil() {
        XCTAssertNil(LauncherFuzzy.score(query: "xyz", candidate: "Safari"))
    }
    // 3. 大小写不敏感（同结构 → 同分）
    func test_case_insensitive() {
        XCTAssertEqual(LauncherFuzzy.score(query: "SAF", candidate: "safari"), 100)
    }
    // 4. 前缀+连续 run 胜过散点：Mail = 20+40+15 = 75；Camera（m@2,a@5 散点）= 20
    func test_prefix_and_run_beat_scattered() {
        XCTAssertEqual(LauncherFuzzy.score(query: "ma", candidate: "Mail"), 75)
        XCTAssertEqual(LauncherFuzzy.score(query: "ma", candidate: "Camera"), 20)
    }
    // 5. 边界 vs 连续（精确钉值）："a c" = 20+40+20 = 80（边界）；"ab"×"abc" = 20+40+15 = 75（连续 run，无边界）
    func test_boundary_and_run_exact_values() {
        XCTAssertEqual(LauncherFuzzy.score(query: "ac", candidate: "a c"), 80)
        XCTAssertEqual(LauncherFuzzy.score(query: "ab", candidate: "abc"), 75)
    }
    // 6. camelCase 边界：DarkMode（M@4 前 k 小写）= 20+40+20 = 80；domino（m@2 前 o 小写）= 60
    func test_camelcase_boundary() {
        XCTAssertEqual(LauncherFuzzy.score(query: "dm", candidate: "DarkMode"), 80)
        XCTAssertEqual(LauncherFuzzy.score(query: "dm", candidate: "domino"), 60)
    }
    // 7. 全等加分（含 trim）：safari = 60+40+75+500 = 675
    func test_exact_match_bonus() {
        XCTAssertEqual(LauncherFuzzy.score(query: "safari", candidate: "Safari"), 675)
        XCTAssertEqual(LauncherFuzzy.score(query: "  SAFARI  ", candidate: "Safari"), 675)
    }
    // 8. 空查询（含纯空白）→ nil
    func test_empty_query_returns_nil() {
        XCTAssertNil(LauncherFuzzy.score(query: "", candidate: "Safari"))
        XCTAssertNil(LauncherFuzzy.score(query: "   ", candidate: "Safari"))
    }
    // 9. rank 排序 + 平票 tiebreak + limit 截断 + 无匹配剔除
    //    Apple = 10+40 = 50；Avocado = 10+40 = 50（A@0 贪心命中）；Banana = 10；Cherry 无 'a' 剔除
    func test_rank_sorts_tiebreaks_and_truncates() {
        let items = ["Banana", "Apple", "Avocado", "Cherry"]
        XCTAssertEqual(LauncherFuzzy.rank(query: "a", items: items, name: { $0 }, limit: 10),
                       ["Apple", "Avocado", "Banana"])
        XCTAssertEqual(LauncherFuzzy.rank(query: "a", items: items, name: { $0 }, limit: 2),
                       ["Apple", "Avocado"])
    }
    // 10. rank 保原元素（payload 身份）
    func test_rank_preserves_elements() {
        struct Ref: Equatable { let id: Int; let name: String }
        let items = [Ref(id: 1, name: "Safari"), Ref(id: 2, name: "Notes"), Ref(id: 3, name: "Spectacle")]
        let ranked = LauncherFuzzy.rank(query: "saf", items: items, name: \.name, limit: 8)
        XCTAssertEqual(ranked, [Ref(id: 1, name: "Safari")])
    }
    // 11. emoji 字素簇：🚀mail（m@1,a@2）= 20+15 = 35（emoji 非边界、非前缀）
    func test_emoji_grapheme_cluster() {
        XCTAssertEqual(LauncherFuzzy.score(query: "ma", candidate: "🚀mail"), 35)
    }
    // 12. 下划线边界：red_note（r@0,n@4 前 '_'）= 20+40+20 = 80
    func test_underscore_boundary() {
        XCTAssertEqual(LauncherFuzzy.score(query: "rn", candidate: "red_note"), 80)
    }
}
```

- [ ] **Step 2: 跑测试确认 RED**

Run: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests/LauncherFuzzyTests CODE_SIGNING_ALLOWED=NO 2>&1 | tail -5`（沿 ZoomIt/MouseUtils 先例——`HandyBarKit` scheme 无 test action，必须走 `HandyBar` scheme + `-only-testing`）
Expected: 编译失败（LauncherFuzzy 不存在）或 12 测试全红。

- [ ] **Step 3: GREEN——实现 `Sources/HandyBarKit/Launcher/LauncherFuzzy.swift`**

```swift
import Foundation

/// Launcher 模糊评分（⑭ 设计 §5/§6；纯函数、零依赖、可测）：
/// 大小写不敏感子序列匹配 + 前缀/连续 run/词边界/全等加分（权重钉值见
/// 计划 Task 1 表）。`score` 返回 nil = 无匹配；`rank` 排序截断保原元素。
public enum LauncherFuzzy {
    /// 每命中字符基础分。
    static let basePerMatch = 10
    /// 首命中位于 index 0 加分。
    static let prefixBonus = 40
    /// 每对连续命中索引加分。
    static let runBonus = 15
    /// 每词边界命中加分（空格 / `-` / `_` / camelCase 小写→大写转换）。
    static let boundaryBonus = 20
    /// trim 后大小写不敏感全等加分。
    static let exactMatchBonus = 500
    /// 结果上限（app 层传 8，设计 §5）。
    public static let defaultLimit = 8

    /// 模糊评分：nil = 无匹配（含空/纯空白查询）。算法钉死见计划 Task 1。
    public static func score(query: String, candidate: String) -> Int? {
        let q = Array(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return nil }
        let c = Array(candidate.trimmingCharacters(in: .whitespaces))
        var qi = 0
        var matched: [Int] = []
        for (i, ch) in c.enumerated() {
            guard qi < q.count else { break }
            if ch.lowercased() == q[qi].lowercased() {
                matched.append(i)
                qi += 1
            }
        }
        guard qi == q.count else { return nil }
        var total = basePerMatch * q.count
        if matched.first == 0 { total += prefixBonus }
        for j in stride(from: 1, to: matched.count, by: 1) where matched[j] == matched[j - 1] + 1 {
            total += runBonus
        }
        for m in matched where m > 0 {
            let prev = c[m - 1]
            let cur = c[m]
            if prev == " " || prev == "-" || prev == "_" || (prev.isLowercase && cur.isUppercase) {
                total += boundaryBonus
            }
        }
        let trimmedCandidate = candidate.trimmingCharacters(in: .whitespaces)
        let trimmedQuery = query.trimmingCharacters(in: .whitespaces)
        if trimmedCandidate.caseInsensitiveCompare(trimmedQuery) == .orderedSame {
            total += exactMatchBonus
        }
        return total
    }

    /// 排序 + 截断：分数降序，平票名称升序（`<`，确定性）；保原元素；limit ≤ 0 → []。
    public static func rank<Item>(query: String, items: [Item],
                                  name: (Item) -> String, limit: Int) -> [Item] {
        guard limit > 0 else { return [] }
        let scored: [(Item, Int)] = items.compactMap { item in
            guard let s = score(query: query, candidate: name(item)) else { return nil }
            return (item, s)
        }
        return scored
            .sorted { if $0.1 != $1.1 { return $0.1 > $1.1 }; return name($0.0) < name($1.0) }
            .prefix(limit)
            .map(\.0)
    }
}
```

- [ ] **Step 4: 跑测试确认 GREEN**

Run: 同 Step 2。Expected: 12 tests passed, 0 failures。

- [ ] **Step 5: RED→GREEN——`LauncherModule` 注册**

`ModuleRegistryTests.swift` 追加（沿 test_zoomit 形态）：

```swift
    func test_launcher_is_available_phase3() {
        let l = ModuleRegistry(modules: BuiltInModules.all).module(id: "launcher")
        XCTAssertEqual(l?.availability, .available); XCTAssertEqual(l?.roadmapPhase, 3)
    }
```

并把 `test_no_planned_modules_remain` 注释「10 模块」更新为「11 模块（Phase 3 ⑭ launcher 入册）」。

`BuiltInModules.swift`：
- 头注释 `(10 modules, all available)` → `(11 modules, all available)`，行内补 `` `launcher` joins the roster (phase 3) ``。
- `all` 数组尾追加 `LauncherModule(),`（zoomit 之后）。
- 文件尾追加：

```swift
struct LauncherModule: ToolModule {
    var id: String { "launcher" }
    var titleKey: String { "module.launcher.title" }
    var category: ModuleCategory { .productivity }
    var roadmapPhase: Int { 3 }
    var availability: ModuleAvailability { .available }
}
```

- [ ] **Step 6: 全量 Kit 测试**

Run: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E "Executed|failed" | tail -3`
Expected: **306 executed, 1 skipped, 0 failures**（293 + 13；CoreML 环境性用例异常按先例记录）。

- [ ] **Step 7: Commit**

`git add Sources/HandyBarKit/Launcher/LauncherFuzzy.swift Tests/HandyBarKitTests/LauncherFuzzyTests.swift Sources/HandyBarKit/Modules/BuiltInModules.swift Tests/HandyBarKitTests/ModuleRegistryTests.swift`
→ `feat(kit): ⑭ launcher 模糊评分 + 模块注册（TDD，13 测）`

## Task 2: App 层——索引 / 面板 / 会话

**Files:**
- Create: `Sources/HandyBar/Launcher/LauncherAppIndex.swift`
- Create: `Sources/HandyBar/Launcher/LauncherPanelWindow.swift`（含 `LauncherPanelView` + 行视图）
- Create: `Sources/HandyBar/Launcher/LauncherSession.swift`
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（+4 键，手动 JSON 插入字母序位）

**几何钉值（设计 §11）：** 宽 620；光标所在屏（`NSEvent.mouseLocation` + `NSMouseInRect`，ZoomIt 多屏裁决先例）visibleFrame 水平居中；顶距 = visibleFrame 高 22%；高 = `56 + min(results, 8) × 40 + 12`，clamp `[120, 420]`，每次查询变化重算。

**面板窗（沿 ZoomItOverlayWindow 先例三 override）：** `canBecomeKey = true` / `canBecomeMain = false` / `hidesOnDeactivate = false`（getter/setter 双写形态）；level `.floating`；session 创建一次复用；`windowDidResignKey → hide()`（点外收起）。

- [ ] **Step 1: `LauncherAppIndex.swift`**

```swift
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
```

- [ ] **Step 2: `LauncherPanelWindow.swift`——NSPanel subclass + SwiftUI 内容**

```swift
import AppKit
import SwiftUI
import HandyBarKit

/// Launcher 浮动面板（⑭ 设计 §5）：可成 key 的 NSPanel（沿 ZoomItOverlayWindow
/// 先例三 override——canBecomeKey true / canBecomeMain false / hidesOnDeactivate
/// false 双写）。几何/层级由 LauncherSession 编排。
final class LauncherPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override var hidesOnDeactivate: Bool {
        get { false }
        set { super.hidesOnDeactivate = newValue }
    }
}
```

`LauncherPanelView`（SwiftUI）要点：
- `@EnvironmentObject private var launcher: LauncherSession`；`@FocusState private var searchFocused: Bool`。
- 结构：VStack { 搜索区（TextField placeholder `launcher.search.placeholder`，`$launcher.query` 绑定经 `launcher.update(query:)`——用自定义 Binding 或 onChange）; 内容区 }。
- 内容区三态：`launcher.query` trim 为空 → `Text(LocalizedStringKey("launcher.empty-query"))`；否则 `results.isEmpty` → `Text(LocalizedStringKey("launcher.no-matches"))`；否则结果行 VStack（非惰性，R1 auto-height 先例——不用 List/LazyVStack）。
- 结果行 `LauncherResultRow`：图标 24pt（`NSWorkspace.shared.icon(forFile: app.url.path)`，`.onAppear` 懒加载进 `@State`，L6 闪帧可接受）+ 名称；选中行背景 `Color.secondary.opacity(0.15)` 圆角 6（沿面板 hover idiom）；行点击 = 选中 + 启动（`launcher.selectAndLaunch(index:)`）。
- 键处理（容器级，macOS 14+ API）：`.onKeyPress(.upArrow) { launcher.moveSelection(-1); return .handled }`、`.downArrow` +1、`.return` → `launcher.launchSelected()`、`.escape` → `launcher.hide()`。**已知风险（plan B）**：若 TextField 吞掉 return/escape，改 `TextField.onSubmit` + 视图级 esc 处理；GUI 验收第 7 项核实。
- 自动聚焦：`.onAppear { focusSearch() }` + `.onChange(of: launcher.showCount) { _, _ in focusSearch() }`（面板复用，onAppear 不重触发——showCount 每次 show 递增）。

- [ ] **Step 3: `LauncherSession.swift`**

```swift
import AppKit
import Carbon
import HandyBarKit
import os

/// Launcher 会话（⑭ T2）：app 生命周期持有者——⌥⇧L 全局热键（Carbon
/// RegisterEventHotKey **第五实例**）+ 面板生命周期 + 查询状态 + 启动编排。
///
/// 热键失败降级（L1 / MouseUtils 先例 2）：⌥⇧L 被占用 → install 返回 false，
/// registrar 已诚实日志——session 不重复日志、不 alert；面板/钩子路径不受影响。
@MainActor
final class LauncherSession: ObservableObject, NSWindowDelegate {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "Launcher")

    /// 查询状态（视图绑定）；结果与选中随查询更新。
    @Published private(set) var query = ""
    @Published private(set) var results: [LauncherApp] = []
    @Published private(set) var selectedIndex = 0
    /// 每次 show 递增——视图据此重新聚焦（面板复用 onAppear 不重触发）。
    @Published private(set) var showCount = 0

    private var apps: [LauncherApp] = []
    private var panel: LauncherPanelWindow?

    // ⑭：⌥⇧L——kVK_ANSI_L = 0x25（Events.h:232）；signature "HBLN" =
    // 0x48424C4E（沿 "HBPK"/"HBOC"/"HBMS"/"HBZI" 构造先例）；id 5（1–4 已占用）。
    private let hotKey = HotKeyRegistrar(keyCode: kVK_ANSI_L, modifiers: optionKey | shiftKey,
                                         signature: 0x48424C4E /* "HBLN" */, id: 5)

    init() {
        hotKey.install { [weak self] in
            MainActor.assumeIsolated { self?.toggle() }
        }
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// 热键路径：显示中收起，否则显示。面板行路径恒 show()（T3 接线）。
    func toggle() { isVisible ? hide() : show() }

    func show() {
        guard !isVisible else { return }
        // 索引每次显示重建（设计 §5/L4 钉死——无过期状态；实测超标再改缓存）。
        apps = LauncherAppIndex.scan()
        let panel = ensurePanel()
        update(query: "")
        position(panel)
        showCount += 1
        // LSUIElement hard-front 三件套（ModuleWindow 先例）：activate 请求 +
        // makeKeyAndOrderFront + orderFrontRegardless。
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    func hide() {
        guard isVisible else { return }
        panel?.orderOut(nil)
        query = ""
        results = []
        selectedIndex = 0
    }

    /// 查询更新（视图 TextField onChange）：空 trim → 空结果（视图显提示文案）；
    /// 否则 rank limit 8；选中复位 0；面板高度重算。
    func update(query newQuery: String) {
        query = newQuery
        let trimmed = newQuery.trimmingCharacters(in: .whitespaces)
        results = trimmed.isEmpty ? []
            : LauncherFuzzy.rank(query: trimmed, items: apps, name: \.name,
                                 limit: LauncherFuzzy.defaultLimit)
        selectedIndex = 0
        if let panel { position(panel) }
    }

    /// ↑↓ 移动（clamp 0..<count，不环绕——v1 钉死）。
    func moveSelection(_ delta: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = min(max(selectedIndex + delta, 0), results.count - 1)
    }

    /// ↵ 启动选中：先 hide（收面板 + 清查询）→ openApplication（异步，失败仅
    /// 日志）→ NSApp.deactivate 还焦点（openApplication 默认配置已激活目标）。
    func launchSelected() {
        guard results.indices.contains(selectedIndex) else { return }
        let app = results[selectedIndex]
        hide()
        NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                self.logger.error("openApplication failed for \(app.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        NSApp.deactivate()
    }

    /// 行点击 = 选中 + 启动。
    func selectAndLaunch(index: Int) {
        guard results.indices.contains(index) else { return }
        selectedIndex = index
        launchSelected()
    }

    // MARK: - 面板编排

    private func ensurePanel() -> LauncherPanelWindow {
        if let panel { return panel }
        let panel = LauncherPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 120),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.windowDelegate = self
        let hosting = NSHostingView(rootView: LauncherPanelView().environmentObject(self))
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    /// 几何钉值（设计 §11）：宽 620，光标所在屏 visibleFrame 水平居中，顶距
    /// 22% 屏高；高随结果数重算（clamp [120, 420]）。
    private func position(_ panel: LauncherPanelWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
        guard let vf = screen?.visibleFrame ?? NSScreen.screens.first?.visibleFrame else { return }
        let height = panelHeight()
        panel.setFrame(NSRect(x: vf.midX - 310, y: vf.maxY - 0.22 * vf.height - height,
                              width: 620, height: height), display: true)
    }

    private func panelHeight() -> CGFloat {
        let h = 56 + CGFloat(min(results.count, 8)) * 40 + 12
        return min(max(h, 120), 420)
    }

    // MARK: - NSWindowDelegate

    /// 点面板外（失 key）→ 收起（设计 §5 三退场路径之一）。
    func windowDidResignKey(_ notification: Notification) { hide() }
}
```

- [ ] **Step 4: xcstrings +4 键（手动 JSON 插入，字母序位；en + zh-Hans 双份）**

| 键 | en | zh-Hans |
|---|---|---|
| `launcher.empty-query` | `Type an app name` | `输入应用名称` |
| `launcher.no-matches` | `No matching apps` | `无匹配应用` |
| `launcher.search.placeholder` | `Search apps…` | `搜索应用…` |
| `module.launcher.title` | `Launcher` | `快速启动` |

每键形态沿现有键：`{"localizations": {"en": {"stringUnit": {"state": "translated", "value": "..."}}, "zh-Hans": {...}}}`。设计 §6 列 3 键，**计划钉 +1**（`launcher.empty-query`——设计 §5「空查询提示文案」的本地化遗漏，controller 裁决补键）。

- [ ] **Step 5: 三门**

- build: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug build CODE_SIGNING_ALLOWED=NO 2>&1 | tail -3` → **BUILD SUCCEEDED**（注意：T2 后 session/panel 尚未接线，LauncherSession 无引用方——仅编译验证，无 dead-code warning 预期；若有按 warning 处理）
- localization: `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` → `OK: 196 key(s)` exit 0
- Kit 全量：沿 Task 1 Step 6（306/1S/0F，app 层不动 Kit）

- [ ] **Step 6: Commit**

`git add Sources/HandyBar/Launcher/ Sources/HandyBar/Resources/Localizable.xcstrings`
→ `feat(app): ⑭ launcher 索引/面板/会话（app 层，xcstrings +4 键）`

⚠️ xcstrings 提交前 `git diff Sources/HandyBar/Resources/Localizable.xcstrings` 核对**只含 4 新键**——若 Xcode 提取器噪声混入（工作区既有脏状态），`git checkout -p` 或手动还原噪声块后再 add。

## Task 3: 接线——面板路由特例 / environmentObject / 钩子

**Files:**
- Modify: `Sources/HandyBar/App/HandyBarApp.swift`
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`

- [ ] **Step 1: `HandyBarApp.swift` 四处**

1. `@StateObject`（zoomIt 之后，:42 附近）：

```swift
    // Launcher 会话（Phase 3 ⑭）：app 生命周期持有者——⌥⇧L 全局热键 +
    // 浮动搜索面板；关窗概念不适用（面板 only，无 Window scene）。
    @StateObject private var launcher = LauncherSession()
```

2. MenuBarExtra 面板注入（:103–105）：`HandyBarPanelView()` 链上追加 `.environmentObject(launcher)`。
3. MenuBarLabelView：`@EnvironmentObject private var launcher: LauncherSession`（awake 旁）；label scene 注入 `.environmentObject(launcher)`（:109–110 链上）；onAppear 钩子链尾（zoomit 之后）追加：

```swift
            if environment["HANDBAR_OPEN_LAUNCHER"] == "1" {
                Self.logger.info("HANDBAR_OPEN_LAUNCHER=1 — showing the launcher panel at launch")
                launcher.show()
            }
```

4. 头注释（:249 附近）补一行：`` `HANDBAR_OPEN_LAUNCHER=1` shows the launcher panel at launch ``（钩子文档同步惯例）。

- [ ] **Step 2: `HandyBarPanelView.swift` 三处**

1. `@EnvironmentObject private var launcher: LauncherSession`（updates 旁，:12）。
2. `onTap(for:)`（:108–114）特例分支——launcher 无 Window scene，不走 moduleWindowRouting：

```swift
    private func onTap(for module: ToolModule) -> (() -> Void)? {
        guard module.availability == .available else { return nil }
        // ⑭ launcher：无 Window scene（面板 only）——特例直调 session.show()，
        // 不走 moduleWindowRouting（已显示时 show 幂等 no-op）。
        if module.id == "launcher" {
            return { launcher.show() }
        }
        guard let windowID = Self.moduleWindowRouting[module.id] else { return nil }
        return {
            ModuleWindow.open(id: windowID, via: openWindow)
        }
    }
```

3. `ModuleGridCellView.moduleIcons`（:127–138）追加 `"launcher": "magnifyingglass",`（zoomit 之后）；fallback 注释（:139–140）更新为「⑮ add their mappings when they ship」（⑭ 已映射）。

- [ ] **Step 3: 三门全量**

- build: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug build CODE_SIGNING_ALLOWED=NO 2>&1 | tail -3` → **BUILD SUCCEEDED**，零新 warning
- localization: 同上 → `OK: 196 key(s)` exit 0
- Kit 全量: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E "Executed|failed" | tail -3` → **306 executed, 1 skipped, 0 failures**
- 冒烟（只写不跑惯例）：`HANDBAR_OPEN_LAUNCHER=1` 钩子已接线，owner GUI 验收用。

- [ ] **Step 4: Commit**

`git add Sources/HandyBar/App/HandyBarApp.swift Sources/HandyBar/App/HandyBarPanelView.swift`
→ `feat(app): ⑭ launcher 接线（面板路由特例/钩子/environmentObject）`

## 收官（controller 自做，非子代理任务）

- [ ] fresh-subagent 终审（diff `1e848a0..HEAD`，Review Focus 沿 ZoomIt 先例）
- [ ] 设计文档状态行更新（批量豁免制 → 实施完成）+ `.planning/progress.md` 追加
- [ ] ff 合并 `phase3-launcher → main`（R1：不 push）
- [ ] 下一模块分叉：⑫ Quick Look 可行性实证（ad-hoc 签名 QLGenerator 加载探针）

## 不可自动化面（诚实 TDD 说明，沿先例）

面板外观/聚焦/hard-front、热键全局生效、启动与焦点归还、多屏几何、TextField 键吞（plan B 触发条件）= owner GUI 验收（设计 §9 清单 9 项），不进单测。