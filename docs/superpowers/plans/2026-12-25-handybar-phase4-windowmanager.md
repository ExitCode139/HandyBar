# ⑯ Window Manager 实施计划（Phase 4 · 窗口管理）

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 窗口贴靠工具箱：列出目标 app（last-external-app 跟踪器）的窗口 → 一键贴到左半/右半/最大化，或撤销恢复上次 frame。纯公开 AX API（`AXUIElementSetAttributeValue` 写 `kAXPositionAttribute`/`kAXSizeAttribute`），BuiltInModules 12→13。

**Architecture:** Kit 层纯几何引擎（SnapFrame/SnapTarget/SnapGeometry/WindowSnapshot/WindowIdentityKey/SnapHistory，headless XCTest 钉值）+ app 层薄 AX 会话（WindowManagerSession：lastExternalApp 跟踪/AX 枚举/三段写读回/fullscreen 先退再贴/⑮ 权限组件复用/撤销）+ Hosts 模式设置窗视图（零业务逻辑）+ 标准接线（模块注册/图标/路由/scene/钩子/xcstrings）。

**Tech Stack:** Swift 5 / SwiftUI+AppKit / ApplicationServices（AXUIElement C API，⑮ 同形态——SDK 无 Swift-native 包装）/ NSScreen visibleFrame / XCTest。

**Spec:** `docs/superpowers/specs/2026-12-25-handybar-phase4-windowmanager-design.md`（裁决 D1–D12 钉死 §2）；评估报告 `.superpowers/sdd/2026-12-25-handybar-phase4-windowmanager/evaluation-report.md`（API 证据/探针/R1–R10）。

## 批次上下文

- **批量豁免制**（owner 2026-12-23「都做了吧，中间别停了」）：设计/计划批准 HARD GATE 豁免，controller 设计裁决全部留档（= 设计 §2 D1–D12），owner 终验收可否决。
- **R1 合并策略**：三门全绿 → ff 合并 main → **及时 push origin/main**（owner 2026-12-24 覆盖条款：不等待 GUI 验收）→ 删分支。**GUI 验收 = 批次末尾 owner 停止点**（R4 合并制）：最终 main 上一次性验收，验收清单 = 设计 §7 **十二项**。
- 本计划 = 批次最后一站（⑯）；⑭ launcher / ⑮ KeyboardManager 已收官合并（main = `f740672`）。分支 `phase4-windowmanager` 分叉 `f740672`，HEAD = 设计 `051d7f8`。
- **SDD 执行**（R2）：每任务 fresh-subagent 实现 + 评审；subagent 模型 = `strata256/qwen4-35b-a3b-ud-q4_k_xl`（回退 `strata128` → 本地 `strata`，AGENTS.md 路由）；文件/shell 工具恒在本机 Mac。

**测试计数钉值**（Kit 基线 = ⑮ 收官后 **322-1S-0F**；执行数以门输出为准）：

| 任务 | 新增测试 | Kit 全量预期 |
|---|---|---|
| T1 | 16（`WindowManagerSnapTests`） | **338-1S-0F** |
| T2 | 0（app 层 AX/UI 不可 headless——⑮ 先例，走 GUI 验收） | 338-1S-0F（不变，跑门惯例） |
| T3 | 1（`test_window_manager_is_available_phase4`） | **339-1S-0F** |

## Global Constraints

- 构建全程 `CODE_SIGNING_ALLOWED=NO`（无签名）；**新增任何 Swift 文件后先 `xcodegen generate`**（pbxproj gitignored，`project.yml` 目录 glob 无需改；T1/T2 新增文件 → 必须，T3 无新文件 → 不需要）。
- Kit 层只 `import Foundation`（D11 纯度，沿 LauncherFuzzy 先例）；一切可测逻辑进 Kit，app 层薄胶水不单测（⑮ 先例 → owner GUI 验收）。
- **零私有 API**（D12）：v1 唯一非 SDK 常量 = `"AXFullScreen"` 属性名**字符串**（ShiftIt/Rectangle/windowpac 先例，非私有函数）。
- 三门（每任务收口）：① `xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug CODE_SIGNING_ALLOWED=NO`（零新 warning；appintents 既有噪音口径沿 ⑮ 留档）② `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` ③ `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO`（`CoreMLPerfTests.test_per_tile_prediction_512` 已知环境 flake：quiet-window 重跑 PASS = 非回归，⑮ T1 先例）。
- 门日志重定向 `.superpowers/sdd/2026-12-25-handybar-phase4-windowmanager/`（gitignored，永不入库）。
- xcstrings：现 **213 keys 清洁基线**；新键手动 JSON 插入（字母序锚点，en + zh-Hans 双份，`extractionState: "manual"`）；extractor 噪声一律丢弃。
- commit 惯例：中文 conventional commits（`feat(kit):` / `feat(app):` / `feat:` / `docs:`）；`.planning/` 与 `.superpowers/` 永不入库。
- TDD：RED→GREEN 严格交替；断言精确值（沿 LauncherFuzzyTests 钉值惯例）。
- 测试命令分层：快循环 `-only-testing:HandyBarKitTests/<新测试类>`（秒级）；每任务 commit 前跑一次全量（后台无上限 + 日志重定向）。

## Review Focus

spec 暗示但无任务测试覆盖、最可能咬人的输入/条件（每行钉到 owning task）：

1. **奇数宽屏半贴平铺**（1441 → half 720.5）：左半 maxX == 右半 minX 精确平铺（无缝无叠）——T1 测试 4 钉死。
2. **screenContaining 半开边界 + miss nil**：origin == screen.maxX 不命中（half-open `[minX, maxX)`）；miss → nil → 调用方 fallback 主屏——T1 测试 7 钉死 + T2 评审核对（NSScreen.main 兜底）。
3. **isSameFrame 逐分量容差边界**：|Δ| ≤ 2.0 true / 2.1 false，width-only 差异同样判——T1 测试 8 钉死。
4. **AX 写 = 提议语义**（xa11y 平台档：succeeds when received, not applied）：**不假报成功**，读回什么报什么——T2 评审硬性核对项 + owner GUI §7-8（Electron 如实）。
5. **fullscreen 异步过渡**：中途读值可能瞬态 → `asyncAfter(1.0)` 重试**恰 1 次**（递归 guard，不无限——R9）——T2 评审核对项 + owner GUI §7-6。
6. **忙 app 读超时**（R5）：`AXUIElementSetMessagingTimeout` 1.5s + degraded 行标灰禁用，UI 不卡——T2 评审核对项 + owner GUI §7-7。
7. **lastExternalApp 排除自身 pid**（R6）：didActivate 必须排除 HandyBar 自己（LSUIElement 开窗必抢 frontmost，直读必列自己）——T2 评审硬性核对项 + owner GUI §7-2。
8. **`kAXFocusedWindow` 永不读**（R4 -25212 NoValue 探针实证）：列表直接枚举 `kAXWindowsAttribute`——T2 评审核对项（grep 零引用）。
9. **撤销 key 启发式**（D8）：title 空/重名 → 错窗恢复低概率——文档化不承诺（`window-manager.help.identity` 文案）；T1 测试 14 钉 key 语义。
10. **权限不自动 alert**（D9 capability-driven）：枚举/写失败才如实报（lastError），引导 = 用户主动路径——T2 评审核对项。
11. **坐标系约定 = AX top-left y-down**（评审 Critical 增补，2026-12-25；锚点二次修正 fixup-2）：AX 全局坐标 (0,0) = **菜单栏/主屏**左上角、y **向下**增（SDK AXAttributeConstants.h 原文实证）；NSScreen.visibleFrame = bottom-left y-up——**映射必须 y-flip**：`SnapFrame(x: V.minX, y: T − V.maxY, width: V.width, height: V.height)`，**T = 主屏 frame.maxY**（经 `OverlayCoordinates.appKitGlobalTop`——CGMainDisplayID 解析；ColorPicker 终审 C1 同款坑先例：**不能用 max(全部 maxY)**，副屏高于主屏顶边时全链 +Δ 静默偏移且写读回同错不能捕获）；快照/写回/命中测试全链 AX 同构——T2 fixup-2 执行 + 复评硬性核对项 + owner GUI §7-3/4/6。

---

### Task 1: Kit 纯几何引擎（TDD，16 测）

**Files:**
- Create: `Sources/HandyBarKit/WindowManager/SnapFrame.swift`
- Create: `Sources/HandyBarKit/WindowManager/SnapTarget.swift`
- Create: `Sources/HandyBarKit/WindowManager/SnapGeometry.swift`
- Create: `Sources/HandyBarKit/WindowManager/WindowSnapshot.swift`（含 `isStandardWindow` 顶层纯函数）
- Create: `Sources/HandyBarKit/WindowManager/WindowIdentityKey.swift`
- Create: `Sources/HandyBarKit/WindowManager/SnapHistory.swift`
- Create: `Tests/HandyBarKitTests/WindowManagerSnapTests.swift`（全部 16 测一个文件，⑮ 先例）
- **不动**：`BuiltInModules.swift` / `ModuleRegistryTests.swift`（本任务只加 Kit 文件，不接线，registry 不动——注册 = T3）。

**Interfaces:**
- Consumes: 无（首任务）。
- Produces（T2 依赖，签名钉死）:

```swift
// SnapFrame.swift —— D11 自有值类型（Foundation-only；不赌 CGRect 再导出）
public struct SnapFrame: Equatable, Codable, Sendable {
    public let x: CGFloat
    public let y: CGFloat
    public let width: CGFloat
    public let height: CGFloat
    public init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat)
    // 派生纯 helper（computed）：minX(=x)/maxX(=x+width)/minY(=y)/maxY(=y+height)/midX/midY
}

// SnapTarget.swift
public enum SnapTarget: String, Codable, CaseIterable, Sendable {
    case leftHalf, rightHalf, maximize   // rawValue 钉死："leftHalf"/"rightHalf"/"maximize"
}

// SnapGeometry.swift —— 纯静态函数（D3/D4 数学全在此，headless 可测）
public enum SnapGeometry {
    /// 目标 frame。左半 = (screen.minX, screen.minY, w/2, h)；右半 = (screen.maxX − w/2, …)；
    /// 最大化 = 整 screen。结果恒 ⊆ screen。windowFrame v1 未消费（签名钉死留 fast-follow
    /// 四象限/跨屏用——设计 §9），夹取语义由「screen 派生」构造保证。
    public static func targetFrame(for target: SnapTarget, windowFrame: SnapFrame,
                                   screenVisibleFrame: SnapFrame) -> SnapFrame
    /// 含窗口 origin（minX, minY）的屏 visibleFrame；half-open [minX, maxX) × [minY, maxY)；
    /// 首个命中即返；无命中 → nil（调用方 fallback 主屏——T2）。
    public static func screenContaining(windowFrame: SnapFrame,
                                        screenVisibles: [SnapFrame]) -> SnapFrame?
    /// 读回校验（D4）：逐分量 |Δ| ≤ tolerance；默认 2pt。
    public static func isSameFrame(_ a: SnapFrame, _ b: SnapFrame, tolerance: CGFloat = 2) -> Bool
}

// WindowSnapshot.swift —— app 胶水从 AX 构建的纯数据快照（设计 §3）
public struct WindowSnapshot: Identifiable, Equatable, Sendable {
    public let pid: Int32
    public let appName: String
    public let title: String          // 空字符串 = 无标题（UI 兜底「(无标题)」+ index）
    public let subrole: String?       // nil = 读失败/缺失（degraded 语境见下）
    public let frame: SnapFrame
    /// 目标 app 窗口数组内枚举序号（identityKey 分量；快照内唯一——List 行稳定性保证）。
    public let index: Int
    /// true = 几何属性读失败的降级行（D7/R5：UI 标灰 + 按钮禁用）。默认 false。
    public let degraded: Bool
    public init(pid: Int32, appName: String, title: String, subrole: String?,
                frame: SnapFrame, index: Int, degraded: Bool = false)
    /// 启发式身份（D8）；同时作 Identifiable id（index 保证快照内唯一）。
    public var identityKey: WindowIdentityKey { … }
    public var id: WindowIdentityKey { identityKey }
}

/// 纯函数：subrole == "AXStandardWindow"（kAXStandardWindowSubrole 字符串；排
/// dialog/panel，Amethyst shouldBeManaged 先例）。nil / "" / 其他 → false。
public func isStandardWindow(subrole: String?) -> Bool

// WindowIdentityKey.swift —— D8 启发式身份（四元组；title 可能空/重名 → 文档化不承诺）
public struct WindowIdentityKey: Hashable, Equatable, Sendable {
    public let pid: Int32
    public let title: String
    public let subrole: String?
    public let index: Int
    public init(pid: Int32, title: String, subrole: String?, index: Int)
}

// SnapHistory.swift —— D8 会话级 in-memory 撤销历史（class：session 持单实例；
// 会话生命周期即弃，无持久化——设计 §4「持久化：无」）
public final class SnapHistory {
    public init()
    public func remember(key: WindowIdentityKey, frame: SnapFrame)      // 同 key 覆盖 = latest 胜
    public func restoreFrame(for key: WindowIdentityKey) -> SnapFrame?  // 只读非破坏（peek）
    public func hasHistory(for key: WindowIdentityKey) -> Bool
    public func forget(key: WindowIdentityKey)                          // 撤销消费（T2 写尝试后无条件调）
    public func clear()                                                 // 全清
}
```

> **设计 §3 字段表增补留档**：`index` + `degraded` 两字段为 plan 增补——`WindowIdentityKey` 需要 index（设计 §3 自相矛盾处：key 四元组含 index 而 snapshot 字段表未列）；D7「读超时行标灰」需要 degraded 标志。两者皆纯数据，不破 D11 纯度。评审项。

- [x] **Step 0: xcodegen 预备**——`xcodegen generate`（新目录 `Sources/HandyBarKit/WindowManager/` 入工程 glob；确认基线可构建可选——Step 5 三门覆盖）。

- [x] **Step 1: RED——写 `WindowManagerSnapTests.swift`（16 测，全部精确断言）**

测试清单（类名 `WindowManagerSnapTests`；屏样本钉值 `screen0 = SnapFrame(x: 0, y: 25, width: 1440, height: 875)`，maxX = 1440 / maxY = 900）：

1. `test_target_frame_left_half_exact`：`targetFrame(for: .leftHalf, windowFrame: screen0, screenVisibleFrame: screen0)` == `SnapFrame(x: 0, y: 25, width: 720, height: 875)`（windowFrame 用任意值同结果——钉「v1 不消费」）。
2. `test_target_frame_right_half_exact`：`.rightHalf` == `SnapFrame(x: 720, y: 25, width: 720, height: 875)`（maxX − w/2 = 1440 − 720）。
3. `test_target_frame_maximize_equals_screen`：`.maximize` == screen0 原样（Equatable）。
4. `test_target_frame_odd_width_exact_tiling`：屏宽 1441（`SnapFrame(x: 0, y: 25, width: 1441, height: 875)`）→ half = 720.5（CGFloat 精确）；左半 == `(0, 25, 720.5, 875)`、右半 == `(720.5, 25, 720.5, 875)`；`left.maxX == right.minX`（无缝无叠平铺，Review Focus 1）。
5. `test_target_frame_result_subset_screen`：windowFrame = `(9999, -500, 50, 50)`（全 off-screen）→ 三 target 结果均 ⊆ screen0（`minX ≥ 0 && maxX ≤ 1440 && minY ≥ 25 && maxY ≤ 900`）——夹取由构造保证（Review Focus 边界）。
6. `test_screen_containing_hit`：`screenVisibles = [screen0, SnapFrame(x: 1440, y: 0, width: 1920, height: 1080)]`；windowFrame origin `(1500, 300)` → 返回第二屏 visibleFrame 原样（Equatable）。
7. `test_screen_containing_miss_and_half_open_bounds`：origin `(1440, 300)` → 第二屏（minX 闭）；origin `(3360, 300)`（== 第二屏 maxX）→ **nil**（half-open 排除）；origin `(5000, 5000)` → nil；y 边界：origin `(100, 25)`（== screen0 minY）→ screen0 命中、origin `(100, 900)`（== screen0 maxY，无他屏覆盖）→ nil。
8. `test_is_same_frame_tolerance_boundary`：a = `(0, 0, 100, 100)`；b1 `(1.9, 0, 100, 100)` → true；b2 `(2.0, 0, 100, 100)` → true（≤ 闭）；b3 `(2.1, 0, 100, 100)` → false；width-only 差 `(0, 0, 102.01, 100)` → false；**默认容差** = 2（不带 tolerance 参数调用与显式 2.0 行为一致——b3 默认调用 false）。
9. `test_snap_history_remember_restore_has`：`remember(k1, f1)` → `hasHistory(k1)` true；`restoreFrame(for: k1)` == f1（精确值）。
10. `test_snap_history_restore_nil_when_absent`：未知 key → `restoreFrame` nil + `hasHistory` false。
11. `test_snap_history_overwrite_same_key_latest_wins`：`remember(k1, f1)` 后 `remember(k1, f2)` → `restoreFrame == f2`。
12. `test_snap_history_forget_and_clear`：k1/k2 各 remember → `forget(k1)` → hasHistory(k1) false 且 k2 不受影响；`clear()` → 全 false/nil。
13. `test_is_standard_window_filter`：`"AXStandardWindow"` → true；`"AXDialog"` / `"AXSystemDialog"` / `"AXFloatingWindow"` / `""` / `nil` → 全 false。
14. `test_identity_key_equality_and_hash`：四字段全等 → `==` 且 `hashValue` 相等、`Set([k1, k1'])`.count == 1；任一字段（pid/title/subrole/index）不同 → `!=`；`subrole: nil` vs `subrole: ""` → `!=`（nil ≠ 空串——AX 缺失语义钉死）。
15. `test_snap_frame_target_codable_round_trip`：SnapFrame JSON encode→decode Equatable 原值（Codable 合成）；`SnapTarget(rawValue:)` 三 case rawValue == `"leftHalf"`/`"rightHalf"`/`"maximize"` 且 Codable 往返。
16. `test_window_snapshot_identity_and_derived`：两 snapshot 仅 index 不同 → `id` 不同（List 行稳定）；派生值钉死：`SnapFrame(x: 10, y: 20, width: 100, height: 50)` → minX 10 / maxX 110 / minY 20 / maxY 70 / midX 60 / midY 45；`degraded` init 缺省 false。

- [x] **Step 2: 跑测试确认 RED**

Run: `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarKitTests/WindowManagerSnapTests CODE_SIGNING_ALLOWED=NO 2>&1 | tail -20`
Expected: 编译失败（类型未定义 = RED 成立）。

- [x] **Step 3: GREEN——实现 6 个 Kit 文件**（签名见 Interfaces 块；实现要点）
  - `SnapFrame`：纯值类型 + computed 派生（minX = x 等）；`import Foundation` only。**CGFloat 可用性验证 = 本步编译门**（Apple 平台 Foundation 再导出 CGFloat——⑮ T2「AppKit 传递 Foundation 符号」同源机制；若编译失败按设计 D11 降级 `Double` 并留档评审项）。
  - `SnapGeometry.targetFrame`：`let s = screenVisibleFrame; let half = s.width / 2`；left = `(s.minX, s.minY, half, s.height)`；right = `(s.maxX − half, s.minY, half, s.height)`；maximize = s。windowFrame 参数不消费（下划线或注释钉死）。
  - `screenContaining`：`screenVisibles.first(where: { $0.minX <= f.minX && f.minX < $0.maxX && $0.minY <= f.minY && f.minY < $0.maxY })`（half-open，Review Focus 2）。
  - `isSameFrame`：四分量 `abs(Δ) <= tolerance` 全真。
  - `WindowSnapshot`：`identityKey` = `WindowIdentityKey(pid: pid, title: title, subrole: subrole, index: index)`；`id` 转发。
  - `isStandardWindow`：`subrole == "AXStandardWindow"`（字符串字面量；注释锚定 AXRoleConstants.h:414 kAXStandardWindowSubrole）。
  - `SnapHistory`：内部 `[WindowIdentityKey: SnapFrame]` 字典；`final class`（无锁——@MainActor session 单线程消费，T2 保证）。
  - 全部文件头注释中文，锚点引用设计 §3 / D 裁决编号。

- [x] **Step 4: 跑测试确认 GREEN（快循环）**

Run: 同 Step 2 命令。Expected: **16 测全 PASS**。

- [x] **Step 5: 三门全量**（日志重定向 `.superpowers/sdd/2026-12-25-handybar-phase4-windowmanager/`）
  - build：`xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug CODE_SIGNING_ALLOWED=NO 2>&1 | tee gate-t1-build.log | tail -3` → BUILD SUCCEEDED 零新 warning（Kit 新文件为 public API，无 dead-code warning 预期；若有按 warning 处理）。
  - localization：`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` → **OK: 213 key(s)** exit 0（本任务不触 xcstrings）。
  - Kit 全量（后台无上限）：`xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO 2>&1 | tee gate-t1-kit.log | grep -E "Executed|failed" | tail -3` → 预期 **338 executed, 1 skipped, 0 failures**（322 基线 + 16 新测；CoreMLPerfTests flake → quiet-window 重跑判非回归）。

- [x] **Step 6: SDD 任务评审**——fresh subagent（远程 strata256/strata128，diff = 本任务 commit）。核对清单：D11 纯度（6 文件全 `import Foundation` only）/ CGFloat vs Double 裁决留档 / half-open 边界语义 / 测试断言与计划钉值一致 / `index`+`degraded` 增补留档可接受。零 Critical/Important 或修复重评。

- [x] **Step 7: Commit**

```bash
git add Sources/HandyBarKit/WindowManager Tests/HandyBarKitTests/WindowManagerSnapTests.swift
git commit -m "feat(kit): ⑯ Window Manager 纯几何引擎——SnapFrame/SnapTarget/SnapGeometry/WindowSnapshot/WindowIdentityKey/SnapHistory + 16 测（TDD；不接线，registry 不动）"
```

---

### Task 2: app 层 session + 设置窗视图（不单测，三门 + 评审）

**Files:**
- Create: `Sources/HandyBar/WindowManager/WindowManagerSession.swift`
- Create: `Sources/HandyBar/WindowManager/WindowManagerWindowView.swift`
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（新增 25 键，纯增）

**Interfaces:**
- Consumes: T1 全部（`SnapFrame`/`SnapTarget`/`SnapGeometry`/`WindowSnapshot`/`WindowIdentityKey`/`SnapHistory`/`isStandardWindow`）。
- Produces（T3 依赖）:

```swift
// WindowManagerSession.swift（⑮ session 形态：@MainActor + NSObject + ObservableObject）
@MainActor
final class WindowManagerSession: NSObject, ObservableObject {
    // 视图消费面（@Published private(set)，钉死）：
    @Published private(set) var windows: [WindowSnapshot]               // 打开时快照（D2；仅手动刷新）
    @Published private(set) var targetApp: (pid: Int32, name: String)?  // lastExternalApp（D2；排除自身 pid）
    @Published private(set) var isTrusted: Bool                         // 1s 轮询镜像（D9）
    @Published private(set) var lastError: String?                      // 诚实诊断 verbatim（D4/R5）
    @Published private(set) var snapStatus: [WindowIdentityKey: String] // 每窗写后读回落位摘要（D4）
    // 命令面：
    func refresh()                        // 重跑枚举快照（手动按钮 / 开窗列表空时）
    func snap(window: WindowSnapshot, target: SnapTarget)   // D4/D5 贴靠路径
    func undo(window: WindowSnapshot)    // D8：restoreFrame → 同写路径 → forget(key)（无条件）
    func hasHistory(for window: WindowSnapshot) -> Bool     // 撤销钮启用
    func showPermissionAlert()           // D9 逐字复用 ⑮ 模板（KeyboardManagerSession.swift:123-144）
}

// WindowManagerWindowView.swift（Hosts 模式，视图零业务逻辑）
struct WindowManagerWindowView: View {
    @EnvironmentObject private var session: WindowManagerSession
}
```

- [x] **Step 1: `WindowManagerSession.swift`**——实现要点（设计 §4 钉死）：
  - **D2 lastExternalApp 跟踪**：init 种子 = `NSWorkspace.shared.frontmostApplication`（`processIdentifier != getpid()` → 采纳 `(pid, localizedName ?? "")`；否则 nil——首开空态由用户切 app 或重启补）；`NSWorkspace.shared.notificationCenter` 加 `didActivateApplicationNotification` 观察者（`userInfo[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication`；**排除自身 pid**——R6/Review Focus 7 硬性）；target 变化 → `targetApp` 更新 + `windows = []` + `snapStatus = [:]`（列表属旧目标不残留——D2「切 app 后下次打开自然用新目标」）。
  - **刷新语义（D2 钉死）**：列表 = **打开时快照**（视图 `.onAppear { if session.windows.isEmpty { session.refresh() } }`）；此后**不自动刷新**（避免列表在用户眼前跳变）；手动「刷新」钮 = `refresh()`。
  - **AX 枚举（R4 fallback）**：`AXUIElementCreateApplication(target.pid)` → `AXUIElementSetMessagingTimeout(el, 1.5)`（D7）→ copy `kAXWindowsAttribute` → 逐窗读 `kAXTitleAttribute`（缺失 → ""）/`kAXSubroleAttribute`（缺失 → nil）/`kAXPositionAttribute`（先 `AXValueGetType == .cgPoint` 再 unwrap——Rectangle 安全模式）/`kAXSizeAttribute`（.cgSize）→ `isStandardWindow` 过滤 → `WindowSnapshot(pid, appName, title, subrole, frame, index: enumerated offset, degraded: 几何读失败 true)`。**绝不读 `kAXFocusedWindow`**（R4 -25212 实证——Review Focus 8；「哪个窗被贴」由用户点行内按钮显式指定，无默认目标）。app 级失败（-25211 无权限 / -25204 超时 / copy 失败）→ `lastError` 诚实（AXError 码 + 语境 verbatim）+ `windows = []`；单窗几何读失败 → degraded 行保留（UI 标灰）。
  - **屏推导（评审 Critical 修正 + fixup-2 锚点二次修正——y-flip 钉死）**：AX 坐标 = top-left y-down（SDK 原文实证），NSScreen.visibleFrame = bottom-left y-up，**不可直映射**。映射公式：每屏 V → `SnapFrame(x: V.minX, y: T − V.maxY, width: V.width, height: V.height)`，**T = 主屏 frame.maxY，经 `OverlayCoordinates.appKitGlobalTop`**（`ColorPicker/PickerOverlayWindow.swift:20-31`——CGMainDisplayID 解析主屏；**禁用 max(全部 maxY)**：副屏高于主屏顶边 → 全链 +Δ 静默偏移，ColorPicker 终审 C1 同款坑）；`SnapGeometry.screenContaining(window.frame, flippedScreens) ?? 主屏同式 flip`（`NSScreen.main ?? NSScreen.screens.first`）——Review Focus 2/11。
  - **贴靠 `snap(window:target:)`（D4/D5）**：① 屏 + `SnapGeometry.targetFrame`；② `AXUIElementIsAttributeSettable` 预检 position/size（`UnsafeMutablePointer<DarwinBoolean>`——评估 §2 探针踩点）→ 不可 settable → `lastError` 诚实 → return；③ 读 `"AXFullScreen"`（字符串常量 CFString）→ true → 写 `CFBoolean(false)` → `DispatchQueue.main.asyncAfter(.now() + 1.0)` 重试**恰 1 次**（`retryCount` 递归 guard ≤ 1——R9 不无限，Review Focus 5）；④ 三段写 `AXValueCreate(.cgSize)` 写 size → `AXValueCreate(.cgPoint)` 写 position → 再写 size（Rectangle `setFrame` 形态）；⑤ 读回 position+size → `SnapGeometry.isSameFrame` 2pt → `snapStatus[key]` = **如实**字符串（读回实值「已贴至 …」/被拒/被夹实值——**绝不假报成功**，D4 提议语义，Review Focus 4）；⑥ `history.remember(key: window.identityKey, frame: window.frame)`（快照 frame = 贴靠前位置，撤销恢复此值）。
  - **撤销 `undo(window:)`（D8）**：`history.restoreFrame(for: key)` nil → no-op；有值 → 同 ④⑤ 写路径写回（含 fullscreen 检查）→ `history.forget(key)`（**无条件**——GUI §7-5「再点撤销钮禁用（历史已清）」语义钉死）。
  - **D9 权限（⑮ 组件逐字复用）**：`showPermissionAlert()` = `KeyboardManagerSession.swift:123-144` 同构（`NSApp.activate(ignoringOtherApps: true)` 先行 → `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt…])` 登记 → NSAlert（window-manager 键文案）→「去授权」→ `Privacy_Accessibility` pane URL）；1s trust 轮询（`:252-268` 镜像：`Timer.scheduledTimer` + `[weak self]` + `MainActor.assumeIsolated`）；false→true → `refresh()`（无 tap，「恢复」= 重新枚举）。**不自动 alert**（capability-driven：写/枚举失败才如实报，Review Focus 10）。
  - **持久化：无**（会话级；窗口列表/撤销历史都不存盘——与 ⑮ 不同，无 store）。
  - Logger：subsystem `com.exitcode139.handybar`，category `WindowManager`。
  - import：AppKit / ApplicationServices / HandyBarKit（⑮ 同形态）。

- [x] **Step 2: `WindowManagerWindowView.swift`**——Hosts 模式（`HostsWindowView.swift` 先例；视图零业务逻辑）：
  - 目标行：`targetApp` 名（`window-manager.target.format`）+「刷新」钮 → `session.refresh()`；`targetApp == nil` → `window-manager.no-target` 空态。
  - 窗口列表 `List(session.windows)`：行 = 标题（空 → `window-manager.untitled` + `" #\(index)"` 兜底）+ `window-manager.frame.format` frame 摘要（`String(format: "%.0f…")` 数值 locale-neutral）+ 按钮组【左半】【右半】【最大化】【撤销】→ `session.snap(window:target:)` / `session.undo(window:)`；`degraded` → 整行 `.disabled(true)` + `.foregroundStyle(.secondary)`（D7 标灰）；撤销钮仅 `session.hasHistory(for:)` 时启用。
  - 行下 `snapStatus[window.identityKey]` verbatim 状态行（caption 次要色——D4 如实呈现）。
  - 权限状态行：`isTrusted` 绿/红 + 「授予辅助功能权限…」钮 → `session.showPermissionAlert()`（⑮ 模板）；`lastError` 如实行（verbatim）。
  - 空态：无目标 app / 目标无标准窗口 两态文案。
  - 帮助区：`DisclosureGroup`「已知限制」+ §6 八条（`window-manager.help.*` 键，LocalizedStringKey）。
  - 全部字符串 `LocalizedStringKey`；**键随本任务加**（⑮ T2 先例：避免 T3 积压）。

- [x] **Step 3: xcstrings 新增 25 键**（213 → 预期 **238**，以门输出为准；字母序锚点插入，en + zh-Hans 双份，`extractionState: "manual"`，纯增零漂移）：

| key | en | zh-Hans |
|---|---|---|
| `module.window-manager.title` | Window Manager | 窗口管理 |
| `window.window-manager.title` | Window Manager | 窗口管理 |
| `window-manager.target.format` | Target app: %@ | 目标应用：%@ |
| `window-manager.refresh` | Refresh | 刷新 |
| `window-manager.snap.left` | Left Half | 左半 |
| `window-manager.snap.right` | Right Half | 右半 |
| `window-manager.snap.maximize` | Maximize | 最大化 |
| `window-manager.undo` | Undo | 撤销 |
| `window-manager.untitled` | Untitled | 无标题 |
| `window-manager.frame.format` | %@×%@ @ (%@, %@) | %@×%@ @ (%@, %@) |
| `window-manager.snap-status.format` | Snapped to %@ (readback) | 已贴至 %@（读回） |
| `window-manager.no-target` | No external app detected — switch to an app and reopen. | 未检测到外部应用——切到目标应用后重新打开。 |
| `window-manager.empty-state` | No standard windows. | 无标准窗口。 |
| `window-manager.grant-permission` | Grant Accessibility… | 授予辅助功能权限… |
| `window-manager.permission.title` | Accessibility Permission Required | 需要辅助功能权限 |
| `window-manager.permission-restart-hint` | HandyBar must be restarted after granting. | 授权后需重启 HandyBar。 |
| `window-manager.help.title` | Known limitations | 已知限制 |
| `window-manager.help.propose` | Some apps may reject or clamp resize requests (Electron/Java especially); the status line shows the actual result — no fake success. | 个别应用可能拒绝或夹取尺寸调整请求（Electron/Java 系尤甚）；状态行如实呈现实际结果，不假报成功。 |
| `window-manager.help.fullscreen` | Fullscreen windows must exit fullscreen first (handled automatically with one retry; extreme apps may fail). | 全屏窗口需先退出全屏才能贴靠（自动处理并重试一次；极端应用可能失败）。 |
| `window-manager.help.space` | Windows cannot be moved across Spaces/desktops (no public API); snapping applies to the window's current Space. | 不能跨 Space/桌面移动窗口（Apple 无公开 API）；贴靠作用于窗口当前所在 Space。 |
| `window-manager.help.stage` | With Stage Manager on, grouped windows may override snap results (no detection API). | Stage Manager 开启时，成组窗口可能覆盖贴靠结果（无探测 API）。 |
| `window-manager.help.built-in-tiling` | Sequoia+ built-in drag-edge tiling may stack with HandyBar snapping (System Settings → Desktop & Dock). | macOS 15+ 内建拖边贴靠可能与 HandyBar 行为叠加（系统设置 → 桌面与程序坞）。 |
| `window-manager.help.tcc` | Grant is tied to the app's file path (unsigned); moving the app or changing its bundle id requires re-granting. Users who already granted Keyboard Manager see no new prompt. | 授权绑定文件路径（未签名）：移动应用或改 bundle id 需重授；已授权键位重映射的用户零新弹窗。 |
| `window-manager.help.no-hotkey` | No global hotkeys in v1 — snapping is panel-click driven; hotkeys are a fast-follow. | v1 无全局热键——贴靠为面板点击流；热键为后续计划。 |
| `window-manager.help.identity` | Window identity uses a heuristic key (titles may be empty or duplicated); undo may occasionally restore the wrong window (low probability). | 窗口身份为启发式 key（标题可能为空/重名）；撤销偶发错窗可能（低概率）。 |

（implementer 可按视图实际所需微调 ±2 键，门 = en+zh 双份配对 + 字母序 + 纯增；`snap-status.format` 由 session 侧 `String(format:)` 消费——app 层可 NSLocalizedString，设计 §4 状态行语义。）

- [x] **Step 4: `xcodegen generate` + build 门**——`xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug CODE_SIGNING_ALLOWED=NO 2>&1 | tee gate-t2-build.log | tail -3` → BUILD SUCCEEDED **零新 warning**（appintents 既有噪音口径沿 ⑮）。

- [x] **Step 5: localization 门**——`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` → **OK: ~238 key(s)** exit 0（键数如实报，以门输出为准）。

- [x] **Step 6: Kit 全量**（后台无上限，`tee gate-t2-kit.log`）——预期 **338-1S-0F 不变**（本任务不触 Kit；跑门惯例）。

- [x] **Step 7: SDD 任务评审**——fresh subagent（diff = 本任务 commit）。**硬性核对项**（Review Focus 4–10）：D2 快照语义（列表冻结于打开 / 刷新 = 手动 / 切 app 清列表 / 观察者排除自身 pid）/ D4 绝不假报成功（读回什么报什么）/ D5 重试恰 1 次 / D9 ⑮ 组件逐字同构（alert :123-144 + 轮询 :252-268，不自动弹）/ R4 全文件 grep `kAXFocusedWindow` 零引用 / D7 超时 1.5s + degraded 禁用链 / undo forget 无条件。零 Critical/Important 或修复重评。

- [x] **Step 8: Commit**

```bash
git add Sources/HandyBar/WindowManager Sources/HandyBar/Resources/Localizable.xcstrings
git commit -m "feat(app): ⑯ Window Manager session + 设置窗——lastExternalApp 跟踪 + AX 枚举/三段写读回/fullscreen 先退再贴 + ⑮ 权限组件复用 + Hosts 模式视图 + xcstrings 键"
```

---

### Task 3: 接线收口（面板/scene/钩子）+ Registry 12→13 + 三门全量

**Files:**
- Modify: `Tests/HandyBarKitTests/ModuleRegistryTests.swift`（+`test_window_manager_is_available_phase4` + `test_no_planned_modules_remain` 注释 12→13）
- Modify: `Sources/HandyBarKit/Modules/BuiltInModules.swift`（+`WindowManagerModule` + 头注释 12→13）
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`（moduleIcons :135-147 +1；moduleWindowRouting :93-104 +1；fallback 注释更新）
- Modify: `Sources/HandyBar/App/HandyBarApp.swift`（@StateObject :48 区 +1；Window scene :222-227 后 +1；钩子 :331-334 后 +1；:256-267 文档注释追加）
- xcstrings **零新增**（`module.window-manager.title` / `window.window-manager.title` 已 T2 入册）——门验证。

**Interfaces:**
- Consumes: T2 `WindowManagerSession`（无参 init——沿 `MouseUtilsSession()`/`KeyboardManagerSession()` 形态）+ `WindowManagerWindowView`。
- Produces: 无后续（批次收官模块）。

- [x] **Step 0: 图标探针（⑮ T3 同法，NSImage 存在性验证）**——设计 §5 钉 `macwindow`：

```bash
cat > /tmp/hb16-icon-probe.swift <<'EOF'
import AppKit
let img = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
print("macwindow: \(img == nil ? "MISSING" : "OK")")
EOF
swift /tmp/hb16-icon-probe.swift
```

Expected: `macwindow: OK`。**MISSING → fallback `rectangle.split.2x1`**（评估报告 §6 备选）同法复探后再入册；探针输出留档任务报告。

- [x] **Step 1: Registry TDD RED**——`ModuleRegistryTests.swift` 加（沿 `test_keyboard_manager_is_available_phase3` 形态）：

```swift
    func test_window_manager_is_available_phase4() {
        let w = ModuleRegistry(modules: BuiltInModules.all).module(id: "window-manager")
        XCTAssertEqual(w?.availability, .available); XCTAssertEqual(w?.roadmapPhase, 4)
    }
```

Run: `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarKitTests/ModuleRegistryTests CODE_SIGNING_ALLOWED=NO 2>&1 | tail -10`
Expected: 新测 FAIL（`module(id:)` == nil——RED 成立）。

- [x] **Step 2: Registry GREEN——`BuiltInModules.swift`**（Interfaces 钉死）：

```swift
struct WindowManagerModule: ToolModule {
    var id: String { "window-manager" }
    var titleKey: String { "module.window-manager.title" }
    var category: ModuleCategory { .system }   // 设计 D10：第二个 .system 实例（⑮ 同族）
    var roadmapPhase: Int { 4 }
    var availability: ModuleAvailability { .available }
}
```

`all` 数组 +1（`KeyboardManagerModule()` 后）+ 头注释更新：「`window-manager` joins the roster (phase 4, second `.system` module) — (**13 modules**, all available)」。**不变量注释翻转**：`test_no_planned_modules_remain` 注释 12→13（「Phase 4 ⑯ window-manager 入册——13 模块，不变量仍全 available」）。Run 同类 → 15/15 PASS（GREEN）。

- [x] **Step 3: 面板两处 + 注释**——`moduleIcons["window-manager"] = "macwindow"`（Step 0 探针 OK 前提）；`moduleWindowRouting["window-manager"] = "window-manager"`（标准路由——有 Window scene，**不是** launcher onTap 特例）；fallback 注释更新为「(all Phase 0-4 shipped modules are mapped — ⑯ window-manager joined 2026-12-25)」。

- [x] **Step 4: HandyBarApp 四处**——① `@StateObject private var windowManager = WindowManagerSession()`（:48 keyboardManager 后）；② Window scene（keyboard-manager scene :222-227 后，沿形态）：

```swift
        // The standalone Window Manager window（Phase 4 ⑯）：目标 app 窗口列表
        // + 每窗贴靠按钮组 + 权限状态行（设计 D1 面板形态）。session 经
        // environmentObject 注入（LightSwitch scene 先例形态）。
        Window(LocalizedStringKey("window.window-manager.title"), id: "window-manager") {
            WindowManagerWindowView()
                .environmentObject(windowManager)
        }
        .defaultSize(width: 480, height: 640)
```

③ `HANDBAR_OPEN_WINDOW_MANAGER=1` 启动钩子（keyboard-manager 钩子 :331-334 后、launcher 钩子前）：

```swift
            if environment["HANDBAR_OPEN_WINDOW_MANAGER"] == "1" {
                Self.logger.info("HANDBAR_OPEN_WINDOW_MANAGER=1 — opening the window-manager window at launch")
                ModuleWindow.open(id: "window-manager", via: openWindow)
            }
```

④ :256-267 钩子文档注释追加 `HANDBAR_OPEN_WINDOW_MANAGER=1` for the Window Manager window 一句。⑤ 面板 content 链**不注入** windowManager（路由走 `ModuleWindow.open(id:via:)` 即够——⑮ T3 Step 2④ 同裁决；scene 内注入已覆盖）。

- [x] **Step 5: 三门全量**（日志 `gate-t3-*.log`）
  - build：零新 warning（**xcodegen 不需要**——无新文件；BuiltInModules/Panel/App 皆既有文件）。
  - localization：**OK: ~238 不变**（零新增验证）。
  - Kit 全量（后台）：预期 **339 executed, 1 skipped, 0 failures**（338 + 1 registry 测）。

- [x] **Step 6: SDD 任务评审**——fresh subagent（diff = 本任务 commit）。核对清单：D10 `.system` + roadmapPhase 4 / 图标探针输出留档 / routing 标准形态（非 launcher 特例）/ 钩子块 + 文档注释齐 / 不变量注释 12→13 / xcstrings 零漂移。零 Critical/Important 或修复重评。

- [x] **Step 7: Commit**

```bash
git add Sources/HandyBarKit/Modules/BuiltInModules.swift Tests/HandyBarKitTests/ModuleRegistryTests.swift Sources/HandyBar/App/HandyBarPanelView.swift Sources/HandyBar/App/HandyBarApp.swift
git commit -m "feat: ⑯ Window Manager 接线收口——面板图标/路由 + Window scene + 启动钩子（13 模块）"
```

- [x] **Step 8: 收官序列（controller）**——fresh-subagent 全分支终审（diff `f740672..HEAD`）→ 收口文档（设计状态行「实施完成」+ plan 复选框翻转 + `.planning/progress.md`）→ **ff 合并 main**（`f740672..HEAD`）→ **及时 push origin/main**（R1 覆盖条款：门全绿即推，不等 GUI 验收）→ 删分支 → **批次总收官报告呈 owner**（含设计 §7 十二项 GUI 验收清单 = owner 停止点，R4 合并制：owner 否决某模块 → revert 对应合并，本地已 push 则走 revert commit）。

---

## D-coverage 核对（设计 D1–D12 → 任务/文件）

| D | 裁决摘要 | 覆盖落点 |
|---|---|---|
| D1 | 交互 = 面板模块窗（零新热键/零 tap） | T2 `WindowManagerWindowView` + T3 routing/scene/钩子 |
| D2 | lastExternalApp 跟踪器 + 打开时快照 + 手动刷新（不自动） | T2 session（init 种子 + didActivate 观察者排除自身 pid + 切 app 清列表）+ 视图 `.onAppear` 空列表刷新 |
| D3 | 贴靠目标 = 左半/右半/最大化/撤销 | T1 `SnapTarget`/`SnapGeometry.targetFrame`/`SnapHistory` + T2 `snap`/`undo` 执行 |
| D4 | 写路径 = 预检 + 三段写 + 读回如实（提议语义） | T2 `snap` 路径（IsAttributeSettable → size→pos→size → 2pt 读回 → `snapStatus` verbatim，不假报成功） |
| D5 | fullscreen 先退再贴 + 1 次重试 | T2（`"AXFullScreen"` 字符串常量 → 写 false → `asyncAfter(1.0)` 重试恰 1 次） |
| D6 | enhancedUI = v1 文档化 + fast-follow | T2 帮助文案八条（`help.*` 键）+ 设计 §9 fast-follow 留档（无 v1 代码——裁决即「不做」） |
| D7 | 消息超时 1.5s + 读超时行标灰禁用 | T2（`AXUIElementSetMessagingTimeout(1.5)` + `WindowSnapshot.degraded` → 视图 `.disabled` + secondary） |
| D8 | 撤销 = 会话级 in-memory + 启发式 key | T1 `SnapHistory`/`WindowIdentityKey`（16 测中 4 测钉语义）+ T2 undo 接线（forget 无条件） |
| D9 | 权限 AX-only + ⑮ 组件逐字复用（零新弹窗/不自动 alert） | T2（`showPermissionAlert` :123-144 同构 + trust 轮询 :252-268 镜像；TCC 面仅 Accessibility） |
| D10 | category `.system`，BuiltInModules 12→13 | T3 `WindowManagerModule` + `test_window_manager_is_available_phase4` + 不变量注释翻转 |
| D11 | Kit 纯度 = 自有 `SnapFrame`（Foundation-only） | T1 全部 6 文件 `import Foundation` only；CGFloat 可用性 = Step 3 编译门验证（降级 Double = 评审项留档） |
| D12 | 私有 API 全 drop 留档 | 无代码任务——设计 §2 + 评估报告 §3 即留档；唯一非 SDK 常量 = `"AXFullScreen"` 字符串（T2 D5 消费）；`_AXUIElementGetWindow` = fast-follow（设计 §9，独立评估后再入） |

**结论：D1–D12 全部有归属，无缺口。** D6/D12 为「文档化/留档」型裁决——分别落 T2 帮助文案与设计/评估文档，无独立代码任务（非缺口）。

## 已知限制与验收移交

- app 层（AX 枚举/写入/权限/UI）不可 headless 验证（⑮ 先例）→ owner GUI 验收 = 设计 §7 **十二项**：① 权限引导全链（已授 ⑮ 用户零弹窗直接绿）② 目标 app 识别（列的不是 HandyBar 自己——R6 裁决验收）③ 左半贴靠读回一致 ④ 右半/最大化 ⑤ 撤销（恢复 + 钮禁用）⑥ fullscreen 先退再贴 ⑦ 忙 app 标灰不卡 ⑧ Electron 如实 ⑨ 刷新更新 ⑩ 空态 ⑪ `HANDBAR_OPEN_WINDOW_MANAGER=1` 钩子直开 ⑫ 帮助区八条齐。
- `HANDBAR_OPEN_WINDOW_MANAGER=1` 钩子 = GUI 验收快捷入口（D2 hook 种子即当时 frontmost——评估 §6 受益点）。
- fast-follow 桶（不入 v1，设计 §9 留档）：全局热键贴靠 / 四象限/上下半/居中 / 跨屏移动（三段写已对齐）/ enhancedUI 临时关恢复 / AXObserver live 订阅 / `_AXUIElementGetWindow` 私有身份 / 撤销历史持久化。