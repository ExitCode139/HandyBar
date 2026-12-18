# HandyBar Phase 2 · 地基⑦ PowerRename 实施计划

> 2026-12-17 · 分支：`phase2-powerrename`（自 main `0a0dc60`，设计文档 `a97fde2` owner 批准）
> 上游：`docs/superpowers/specs/2026-12-17-handybar-phase2-powerrename-design.md`
> 执行方式：subagent-driven development（沿地基④⑤⑥先例）；每任务 TDD、独立 commit、review。

## 0. 全局钉值（所有任务共享）

### 0.1 已核实的先例事实（2026-12-17 主代理核实，builder 不必重查）

- **控制器先例在 Kit**：`OCRPickerController` / `ColorPickerController` / `AwakeController`
  全部位于 `Sources/HandyBarKit/`，形态 `@MainActor public final class …: ObservableObject`，
  imports 仅 Combine/Foundation/os（**零 SwiftUI、零 AppKit**）。仓库**没有 app 层单测
  target**（project.yml 只有 HandyBarKitTests + HandyBarUITests）——所以 PowerRename
  控制器必须放 Kit，测试进 `Tests/HandyBarKitTests/`。
- **App 层接线先例**（`Sources/HandyBar/App/HandyBarApp.swift`）：
  - 窗口 scene：`Window(LocalizedStringKey("window.xxx.title"), id: "xxx") { View().environmentObject(ctrl) }.defaultSize(...)`（power-ocr scene 在 124-128 行）；
  - 控制器 = app 级 `@StateObject`（关窗不断言，awake 注释 100-101 行）；
  - 启动钩子：`MenuBarLabelView.onAppear` 内 `if environment["HANDBAR_OPEN_XXX"] == "1" { openWindow(id:) + NSApp.activate(ignoringOtherApps: true) }`（201-205 行为 power-ocr 先例）。
- **面板路由**（`HandyBarPanelView.swift` 94-99 行）：`moduleWindowRouting: [String: String]`
  字典，+1 行 `"power-rename": "power-rename"` 即可（default 路径 openWindow(id:) + activate）。
- **模块 flip**：`Sources/HandyBarKit/Modules/BuiltInModules.swift` 的 `PowerRenameModule`
  已存在（id `power-rename`，category `.productivity`，phase 2，`.planned`）；
  `Tests/HandyBarKitTests/ModuleRegistryTests.swift` 的 `test_planned_modules_marked`
  目前枚举 `["power-rename", "image-resizer", "light-switch"]`（23 行）——flip 时移除
  `"power-rename"` 并新增 `test_powerrename_is_available_phase2`（沿 powerocr 先例 17-20 行）。
- **拖拽先例**（`UpscalerWindow.swift` 45/78 行）：`.onDrop(of: [.fileURL])` +
  `provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier)`。
- **冒烟钩子先例**（`SmokeUITests.swift` 167-184 行）：launchEnvironment 设
  `HANDBAR_OPEN_POWERRENAME=1` + `AppleLanguages=(en)`；签名元素 = 空态文本（en/zh 双查）
  或常驻控件；窗口标题用 `NSPredicate(format: "title == '…' OR title == '…'")`。
- **xcstrings 现状**：96 键（check_localization.py 实测）。新键 `extractionState: "manual"`。
  构建/checkout 会引发键序噪音 → commit 前 `git checkout -- Sources/HandyBar/Resources/Localizable.xcstrings`
  仅当纯键序漂移（值不变）时执行——沿先例纪律。
- **SDK 核实（2026-12-17，主代理）**：`FileManager.isEqualFile(at:to:)` **不存在**
  （NSFileManager.h 与 Foundation.swiftinterface 均无）——同文件判定改用 `stat()`
  inode 比对（见 §2 T1）。
- 构建：`xcodebuild -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug build`；
  **每新增 Swift 文件后必须 `xcodegen generate`**（xcodeproj 不在 repo）。
  appintentsmetadataprocessor warning = 既有噪音，忽略。
- 定向测试：`xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS' -only-testing:HandyBarKitTests/<类名>`。
  全量 KitTests ~20 min（后台跑，**不要设显式 timeout**——600s 显式 timeout 会 SIGTERM）。
  当前基线：153 executed / 1 skipped / 0 failures。
- 本地化门：`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings`；
  脚本单测门：`python3 -m unittest discover -s Tests/Scripts`（当前 103 OK）。
- commit 约定：`feat(powerrename): 中文描述`（heredoc `git commit -F -`）。

### 0.2 本计划钉死的值（设计文档 §9 留给 builder 的决策，在此定稿）

| # | 项 | 钉值 |
|---|---|---|
| P1 | 同文件判定 | `stat()` 比对 `st_dev`+`st_ino`（Darwin import；stat 失败 → false，保守判 conflict） |
| P2 | URL 去重口径 | `url.standardizedFileURL.path` 字符串相等（addFiles 内） |
| P3 | 隐藏文件 | 入列（常规文件一视同仁） |
| P4 | 目录枚举 | 仅顶层常规文件，不递归；`.app`/`.bundle` 等目录忽略 + Logger |
| P5 | 状态优先级 | ruleError（整表）> invalid（空名或含 `/`）> noChange（精确相等）> conflict（磁盘/计划内） |
| P6 | find 为空 | **修订 B（owner 裁决 2026-12-17 GUI 验收；原钉「返回 `[]`」）**：`plan` 全部文件按 `.noChange` 列出（newName 空，PowerToys 式「拖入即列」，非错误行）；UI 显示 `powerrename.rule.empty` 提示 + Apply 禁用 |
| P7 | 计划内重名判定 | 按 **target 路径**（`targetURL.path`）判重，非仅 newName——不同目录同名不冲突 |
| P8 | apply 输入 | 只处理 `.ready` 项（内部过滤）；返回 ready 项的逐项结果 + 成功 moves 批次 |
| P9 | undo 顺序 | 逆序（LIFO）；批次槽仅最近一批，undo 后槽作废（`canUndo == false` 直至下次 apply） |
| P10 | 列表跟随磁盘现实 | apply/undo 成功后 files 中对应 URL 更新（成功项换新路径，失败项留原路径），规则保留，items 自动重算 |
| P11 | items 形态 | 控制器**计算属性**（`planner.plan(files:rule:)` 每次求值），非 @Published——无状态同步 bug；千文件内开销可忽略（设计 D4） |
| P12 | 确认对话框 | SwiftUI `.confirmationDialog`（title + message 带计数 + Apply/Cancel） |
| P13 | 结果汇总 | 窗口内 inline banner（summary.message 格式化）+ 撤销按钮；非模态 |
| P14 | 行剔除 | 每行删除按钮（trash icon）；无 clear-all（YAGNI，最小集哲学） |
| P15 | 状态着色 | ready = 默认色；noChange = `.secondary`；conflict = `.orange`；invalid/ruleError = `.red` |
| P16 | 窗口尺寸 | 720×540（设计 D1 提议定稿） |
| P17 | NSOpenPanel | 「添加文件」：canChooseFiles + allowsMultipleSelection；「选择文件夹」：canChooseDirectories（canChooseFiles=false），枚举走 addFiles 统一路径（P4） |
| P18 | 预览列 | 两列：旧名（basename）→ 新名（basename）+ 行尾状态词；路径不变（设计 D2），表头显示 `powerrename.preview.header` |

### 0.3 本地化键清单（20 键定稿，96 → 116；en / zh-Hans）

| key | en | zh-Hans |
|---|---|---|
| `window.power-rename.title` | PowerRename | 批量重命名 |
| `powerrename.empty` | No files yet. | 暂无文件 |
| `powerrename.drop.hint` | Drop files or folders here | 把文件或文件夹拖到这里 |
| `powerrename.add.files` | Add Files… | 添加文件… |
| `powerrename.add.folder` | Add Folder… | 选择文件夹… |
| `powerrename.find.label` | Find | 查找 |
| `powerrename.replace.label` | Replace with | 替换为 |
| `powerrename.regex.label` | Regular expression | 正则表达式 |
| `powerrename.regex.hint` | Regex mode supports $1 capture references. | 正则模式支持 $1 捕获引用。 |
| `powerrename.rule.empty` | Enter text to find to start. | 输入要查找的文本以开始。 |
| `powerrename.preview.header` | Preview | 预览 |
| `powerrename.status.nochange` | No change | 无变化 |
| `powerrename.status.conflict` | Conflict | 冲突 |
| `powerrename.status.invalid` | Invalid name | 非法名称 |
| `powerrename.status.ruleerror` | Bad regex | 正则错误 |
| `powerrename.apply` | Apply Renames | 应用重命名 |
| `powerrename.confirm.title` | Apply renames? | 应用重命名？ |
| `powerrename.confirm.message` | %lld item(s) will be renamed, %lld will be skipped. | 将重命名 %lld 项，跳过 %lld 项。 |
| `powerrename.summary.message` | %lld renamed, %lld skipped, %lld failed. | 成功 %lld 项，跳过 %lld 项，失败 %lld 项。 |
| `powerrename.undo` | Undo Last Batch | 撤销上一批 |

（格式化键先例：`modules.phase.tag` "Phase %lld"、upscaler queue "In queue: %lld"——xcstrings
已支持占位符；comment 字段照先例写明占位符含义。）

---

## Task 1 · Kit：规则模型 + 纯计划层（plan）

**文件**：
- 新建 `Sources/HandyBarKit/PowerRename/RenameRule.swift`
- 新建 `Sources/HandyBarKit/PowerRename/RenamePlanner.swift`
- 新建 `Tests/HandyBarKitTests/RenamePlannerTests.swift`（本任务只写 plan 部分）
- `xcodegen generate`（新增文件后）

**接口（逐字钉死）**：

```swift
// RenameRule.swift
import Foundation

/// 重命名规则（设计 D2）：basename 上的字面/正则全量替换。
public struct RenameRule: Equatable, Sendable {
    public var find: String
    public var replace: String
    public var useRegex: Bool
    public init(find: String = "", replace: String = "", useRegex: Bool = false)
}

public enum RenameStatus: Equatable, Sendable {
    case ready, noChange, conflict, invalid, ruleError
}

public struct RenameItem: Identifiable, Equatable, Sendable {
    public let oldURL: URL
    public let newName: String        // 提议 basename；ruleError 时为 ""
    public let status: RenameStatus
    public var id: URL { oldURL }     // files 已去重 → oldURL 唯一
    public init(oldURL: URL, newName: String, status: RenameStatus)
}
```

```swift
// RenamePlanner.swift —— 本任务只实现 plan；apply/undo 在 Task 2 追加
import Foundation

public struct RenamePlanner: Sendable {
    private let fileManager: FileManager
    public init(fileManager: FileManager = .default)

    /// 逐项计划（设计 D2/D3 + 钉值 P5/P6/P7）。纯逻辑 + 只读磁盘探测（fileExists/stat）。
    public func plan(files: [URL], rule: RenameRule) -> [RenameItem]
}
```

**plan 语义（照设计 + 钉值实现）**：
1. `rule.find.isEmpty` → 全部文件按 `.noChange`（newName 空）列出（P6 修订 B，owner 裁决 2026-12-17；原「返回 `[]`」）。
2. `rule.useRegex`：`NSRegularExpression(pattern: rule.find, options: [])` 构造抛错 →
   **所有**项 `.ruleError`、`newName = ""`（整表规则错误）。
3. 逐项（按 files 顺序）：
   - basename = `oldURL.lastPathComponent`（含扩展名，路径不变）；
   - 字面模式：basename 中 `rule.find` 全部出现替换为 `rule.replace`（区分大小写，
     `replacingOccurrences(of:with:)` 即全量）；
   - 正则模式：`string(byReplacingMatches:withTemplate:options:range:)` 于整段
     basename（**模板语义** `$1`，设计 D2/Q2 裁决）；
   - 优先级 P5：`newName.isEmpty || newName.contains("/")` → `.invalid`；
     `newName == basename` → `.noChange`；
   - target = `oldURL.deletingLastPathComponent().appendingPathComponent(newName)`；
     `fileManager.fileExists(atPath: target.path)` 且 **非同一文件** → `.conflict`；
     同文件判定 = P1：对 oldURL 与 target 各 `stat()`，`st_dev`+`st_ino` 全等 → 同文件
     （覆盖大小写不敏感卷上的 case-variant 自碰撞，Q3 裁决）；stat 失败 → 非同文件；
   - 计划内重名（P7）：维护「已认领 target 路径集合」（仅 `.ready` 项认领）；当前项
     target 路径已被更早 ready 项认领 → `.conflict`；否则认领并 `.ready`。
4. Logger：`os.Logger(subsystem: "com.exitcode139.handybar", category: "PowerRename")`
   （沿先例；plan 本身零日志——纯产出，日志留给 apply）。

**测试（`RenamePlannerTests`，临时目录 fixture，setUp 建临时目录 / tearDown 删除）**：
1. `test_literal_replaces_all_occurrences`（多处匹配）
2. `test_literal_no_match_yields_nochange`
3. `test_chinese_and_spaces_in_names`
4. `test_regex_capture_template`（`(\w+)\.txt` → `$1-back.txt` 类捕获引用）
5. `test_regex_syntax_error_marks_all_ruleerror`
6. `test_empty_find_lists_files_as_nochange`（P6 修订 B，原 `test_empty_find_returns_empty_plan`）
7. `test_invalid_empty_newname`（find == 整个 basename、replace == ""）
8. `test_invalid_newname_with_slash`
9. `test_nochange_exact_equal`
10. `test_conflict_target_exists_on_disk`
11. `test_conflict_duplicate_target_in_plan`（同目录两文件 → 同一新名：先 ready 后 conflict，P7）
12. `test_same_newname_different_dirs_both_ready`（P7 反例）
13. `test_case_only_rename_is_ready`（`file.txt` → `FILE.TXT`：大小写不敏感卷上磁盘探测
    命中自身但 stat 同 inode → ready；大小写敏感卷上目标不存在 → 亦 ready。两种卷均绿）
14. `test_basename_only_path_unchanged`（断言 target 目录 == 源目录）

**流程**：先写测试（RED：Cannot find 'RenameRule' 编译失败即 RED）→ 实现 → GREEN →
`xcodebuild test … -only-testing:HandyBarKitTests/RenamePlannerTests` → build 全量绿 →
commit `feat(powerrename): Kit 规则模型 + 计划层（plan 纯函数 + 冲突/非法/规则错误语义）`。

---

## Task 2 · Kit：apply / undo（磁盘层）

**文件**：追加 `RenamePlanner.swift`（apply/undo + 结果模型）；追加
`Tests/HandyBarKitTests/RenamePlannerTests.swift`（apply/undo 部分）。无新文件，无需 xcodegen。

**接口（逐字钉死）**：

```swift
// RenamePlanner.swift 追加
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
}

public struct RenameBatch: Equatable, Sendable {
    public let moves: [RenameMove]      // apply 成功项，按 items 顺序
    public var isEmpty: Bool { moves.isEmpty }
}

extension RenamePlanner {
    /// 执行 .ready 项（P8：内部过滤；非 ready 忽略）。部分失败不阻塞整批（逐项结果 +
    /// Logger 诚实记录，A1）。返回 ready 项逐项结果 + 成功批次。
    @discardableResult
    public func apply(_ items: [RenameItem]) -> (results: [RenameApplyOutcome], batch: RenameBatch)

    /// 逆序撤销（P9）：move to→from；from 被占（fileExists 且非同一文件，P1 同判定）→
    /// 跳过 + failed 结果（不伪造）。空批次 → [] 幂等。
    @discardableResult
    public func undo(_ batch: RenameBatch) -> [RenameApplyOutcome]
}
```

**测试（追加，同 fixture 模式）**：
15. `test_apply_all_success_moves_batch_correct`（move 后磁盘断言：新名存在、旧名消失、batch.moves 逐项正确）
16. `test_apply_partial_failure_does_not_block`（制造一个失败：把某项 target 路径预建成**目录**——moveItem 文件→已存在目录会失败；断言其余成功、失败项 outcome.succeeded == false 且 failureReason 非 nil）
17. `test_apply_ignores_non_ready_items`（列表混入 noChange/conflict/invalid → 只动 ready）
18. `test_undo_roundtrip_restores_names`（apply 后 undo → 磁盘回到原名）
19. `test_undo_skips_when_old_path_occupied`（apply 后在旧路径新建占用文件 → undo 该项 skipped/failed，其余成功）
20. `test_undo_empty_batch_is_noop`

**流程**：RED → GREEN → 定向 `RenamePlannerTests` → build → commit
`feat(powerrename): Kit apply/undo（FileManager 磁盘层，冲突跳过 + 逆序撤销）`。

---

## Task 3 · Kit：PowerRenameController（状态机）

**文件**：
- 新建 `Sources/HandyBarKit/PowerRename/PowerRenameController.swift`
- 新建 `Tests/HandyBarKitTests/PowerRenameControllerTests.swift`
- `xcodegen generate`

**接口（逐字钉死）**：

```swift
import Combine
import Foundation
import os

/// 一次 apply/undo 的计数汇总（UI banner 用，P13）。
public struct RenameSummary: Equatable, Sendable {
    public let renamed: Int
    public let skipped: Int
    public let failed: Int
}

/// PowerRename 控制器（设计 D1/D4/D5 + Q4 列表跟随磁盘现实）。
/// 沿 OCRPickerController 先例：@MainActor ObservableObject，Kit 层可单测。
@MainActor
public final class PowerRenameController: ObservableObject {
    @Published public private(set) var files: [URL] = []
    @Published public var rule = RenameRule()
    @Published public private(set) var summary: RenameSummary?

    /// 计算属性（P11）：files/rule 变化即重算，无 @Published 同步问题。
    public var items: [RenameItem] { planner.plan(files: files, rule: rule) }

    /// 撤销槽（D5/P9）：仅最近一批；undo 后作废。
    public private(set) var lastBatch: RenameBatch?      // 非 @Published——canUndo 随 summary 重绘即可？
                                                         // 否：canUndo 需驱动 UI → @Published private(set)
    // 实现钉死：lastBatch 与 lastBatchUndone 均 @Published private(set)，canUndo 为计算属性。

    public init(planner: RenamePlanner = RenamePlanner())
    public var canUndo: Bool { /* lastBatch 非空且未 undo 且 moves 非空 */ }

    /// 添加文件（统一入口，P2/P3/P4）：逐 URL——常规文件（含隐藏）直接入列（standardizedFileURL.path 去重）；
    /// 目录 → 枚举顶层常规文件（不递归）逐个入列；其他（.app/.bundle 等）忽略 + Logger。
    public func addFiles(_ urls: [URL])

    /// 剔除行（P14）：按 files 索引移除；items 自动重算；summary 置 nil（陈旧）。
    public func removeFiles(at offsets: IndexSet)

    /// 应用（P8/P10）：UI 确认后调用（confirmationDialog，P12）。apply → files 中成功项
    /// URL 换新路径（保持顺序）、失败项留原路径 → summary 计数（renamed=成功、
    /// skipped=非 ready 项数、failed=ready 中失败数）→ lastBatch 置新批 + undone 标志复位。
    /// 无 ready 项 → no-op（UI 已禁用，防御性）。
    public func applyReady()

    /// 撤销（P9/P10）：guard canUndo；undo → files 成功项回退旧路径 → summary
    /// （renamed=成功、skipped=0、failed=失败数）→ lastBatchUndone = true（槽作废）。
    public func undoLastBatch()
}
```

**测试（`PowerRenameControllerTests`，临时目录 fixture）**：
1. `test_addfiles_filters_directories_to_toplevel_regular_files`（目录含 2 文件 + 1 子目录 + 模拟 `.app` 目录 → 只有 2 文件入列）
2. `test_addfiles_dedupes`（同文件两次 → 单条；不同路径同 basename → 两条）
3. `test_items_derive_from_rule`（加文件 + 字面规则 → items 状态 ready、newName 正确）
4. `test_empty_find_lists_files_as_nochange`（P6 修订 B，原 `test_empty_find_yields_empty_items`）
5. `test_applyready_updates_files_and_summary`（磁盘断言新名存在；files 换新 URL；summary 计数正确；canUndo true）
6. `test_applyready_counts_skipped`（混入 noChange/conflict → skipped 计数）
7. `test_undo_restores_files_and_consumes_slot`（undo 后 files 回旧 URL；canUndo false；再调 undoLastBatch no-op）
8. `test_second_apply_replaces_undo_slot`（apply A → apply B → 只能撤销 B，A 不可撤销，P9）
9. `test_removefiles_drops_row_and_clears_summary`
10. `test_applyready_without_ready_is_noop`（全 noChange → summary nil、磁盘零变化）

**流程**：RED → GREEN → 定向 `PowerRenameControllerTests` → build → commit
`feat(powerrename): Kit 控制器（文件列表/规则/计划/应用/撤销状态机，列表跟随磁盘现实）`。

---

## Task 4 · App：power-rename 窗口 UI

**文件**：
- 新建 `Sources/HandyBar/PowerRename/PowerRenameWindow.swift`
- `xcodegen generate`
- **本任务不改 HandyBarApp.swift**（scene 接线在 Task 5；本任务只保证视图文件编译绿——
  但视图未被任何 scene 引用时 build 仍绿，SwiftUI 文件参与编译即可）

**视图结构（钉值 P12-P18 落地）**：

```
PowerRenameWindow: View
  @EnvironmentObject var controller: PowerRenameController
  ┌ 规则区（顶部 VStack）
  │   TextField(find.label) / TextField(replace.label) / Toggle(regex.label)
  │   regex 开启时显示 regex.hint 文案；find 为空时显示 rule.empty 提示
  ├ 文件入口（按钮行）：Add Files… / Add Folder…（NSOpenPanel，P17 → controller.addFiles）
  │   + drop.hint 文案；整窗 .onDrop(of: [.fileURL])（Upscaler 先例）→ controller.addFiles
  ├ 预览表（中部，占满剩余空间）
  │   preview.header 表头；List(controller.items)：旧 basename → 新 basename + 状态词
  │   （状态词 = status 对应的 4 个本地化键；着色 P15）；每行尾删除按钮 → removeFiles
  │   files 为空 → empty 空态文案
  └ 底部操作栏
      Apply Renames 按钮（禁用条件：无 ready 项 || find 为空）
      → .confirmationDialog（P12：confirm.title + confirm.message 格式化计数 + Apply/Cancel）
      → 确认后 controller.applyReady()
      summary != nil → summary.message inline banner（P13）+ 失败原因计数
      canUndo → Undo Last Batch 按钮 → controller.undoLastBatch()
```

**实现要点**：
- NSOpenPanel：`NSOpenPanel()` runModal；folder 面板 `canChooseDirectories = true,
  canChooseFiles = false`；返回 URLs → `controller.addFiles`（目录枚举在控制器内，P4）。
- 确认计数：ready = `controller.items.filter { $0.status == .ready }.count`；
  skipped = `items.count - ready`（confirm.message 两占位符）。
- 格式化文案：`Text(LocalizedStringKey(...))` 不适用占位符插值时，沿项目先例用
  `String(format:)` + `Text(verbatim:)`（检查 xcstrings 先例键的用法：`modules.phase.tag`
  与 upscaler queue 键在代码中的消费方式，照抄该模式）。
- 零业务逻辑：视图只读 controller 状态、调 controller 方法（A1：失败计数如实来自 summary）。
- 双语：所有用户可见文案走 §0.3 键清单；无硬编码字符串。

**验证**：build 绿（`-configuration Debug build`）+ build-for-testing 绿。
commit `feat(powerrename): 窗口 UI（规则输入/拖拽/预览表/确认/汇总/撤销）`。

---

## Task 5 · 接线收口（flip + scene + 路由 + 钩子 + 本地化 + 冒烟）

**文件与改动（全部仅增/flip，零外涉——ColorPicker/Awake/PowerOCR/Upscaler/Settings/Sparkle 行为一行不动）**：

1. **TDD flip**（先改测试再改实现）：
   - `Tests/HandyBarKitTests/ModuleRegistryTests.swift`：新增
     `test_powerrename_is_available_phase2`（沿 powerocr 先例：`module(id: "power-rename")`
     → `.available` + phase 2）；`test_planned_modules_marked` 枚举移除 `"power-rename"`。
     RED（实现未 flip 时新测试红）→ flip `BuiltInModules.swift` PowerRenameModule
     `.planned` → `.available` → GREEN。
2. `Sources/HandyBar/App/HandyBarPanelView.swift`：`moduleWindowRouting` +1 行
   `"power-rename": "power-rename"`。
3. `Sources/HandyBar/App/HandyBarApp.swift`：
   - app 级 `@StateObject private var powerRename = PowerRenameController()`（沿 awake 先例）；
   - Window scene（power-ocr scene 之后）：
     `Window(LocalizedStringKey("window.power-rename.title"), id: "power-rename") { PowerRenameWindow().environmentObject(powerRename) }.defaultSize(width: 720, height: 540)`（P16）；
   - `MenuBarLabelView.onAppear` + `HANDBAR_OPEN_POWERRENAME` 钩子（沿 power-ocr 4 行先例：
     logger.info + openWindow(id: "power-rename") + NSApp.activate）+ 头部注释同步。
4. `Sources/HandyBar/Resources/Localizable.xcstrings`：§0.3 的 20 键全部加入
   （`extractionState: "manual"`，comment 写明占位符含义；96 → 116）。
5. `UITests/HandyBarUITests/SmokeUITests.swift`：新增
   `test_launch_hook_opens_powerrename_window`（**只写不跑**，沿 powerocr 先例 167-184 行）：
   launchEnvironment `HANDBAR_OPEN_POWERRENAME=1` + `AppleLanguages=(en)`；签名元素 =
   空态 `"No files yet."` / `"暂无文件"`（`waitAnyExistence`）；窗口标题
   `NSPredicate(format: "title == 'PowerRename' OR title == '批量重命名'")`。

**收口验证（全绿才可 commit）**：
- `xcodegen generate`（若有新文件——本任务无新文件，但 xcstrings/测试改动后照例跑一次无害）
- build + build-for-testing SUCCEEDED
- 定向：`ModuleRegistryTests` GREEN
- 本地化门：`python3 scripts/check_localization.py …` → **OK: 116 key(s)**
- 脚本单测门：`python3 -m unittest discover -s Tests/Scripts` → 103 OK
- commit 前检查 xcstrings 是否纯键序漂移（是 → `git checkout --` 还原后再 add 目标文件；
  沿先例纪律）
- commit `feat(powerrename): 接线——窗口 scene/路由/钩子/模块 available/本地化 20 键/UI 冒烟`

**owner GUI 验收清单**（合并前由 owner 本人执行，沿先例）：
1. 面板 power-rename 行可点 → 窗口打开（720×540，双语标题）；
2. 拖入文件夹 → 只列顶层常规文件；拖入 .app → 无反应（Logger 有记录）；
3. 添加文件/选择文件夹按钮可用；
4. 字面替换实时预览；regex 开关 + `$1` 提示；find 空 → 提示 + Apply 禁用；
5. 非法正则 → 整表 ruleError；
6. 大小写专属重命名（file.txt → FILE.TXT）显示 ready 非 conflict；
7. 应用前确认对话框计数正确 → 应用 → 磁盘变化 + 汇总 banner；
8. 冲突项跳过（预建同名文件验证）；撤销 → 回退 + 槽作废；
9. 中文界面全键覆盖（切 AppleLanguages=zh-Hans 过一遍）。

---

## 执行顺序与依赖

T1 → T2 → T3 → T4 → T5（严格串行：T2 依赖 T1 的模型；T3 依赖 planner；T4 依赖控制器；
T5 依赖视图与全部键清单）。每任务独立 subagent（strata128 优先，不可达回退本地并告知），
实施完派 fresh reviewer（沿 SDD 先例：spec ✅ / Critical / Important / minors parked）。

## 风险与已知坑（沿地基④⑤⑥经验）

- 全量 KitTests 后台跑**不设显式 timeout**（600s 显式 timeout 会 SIGTERM，PowerOCR 收口踩过）。
- xcstrings 键序噪音：build/checkout 后先 `git diff` 确认纯漂移再还原。
- 子代理空转（无输出退出）= 失败：git log + 报告文件核实，同 prompt 重派。
- 无签名 ad-hoc：GUI 验收轮重建后 TCC 授权可能失效——PowerRename **零 TCC 权限**，
  不受此坑影响（设计 §1）；但受保护目录首次访问弹系统提示属正常（§7 已知限制）。