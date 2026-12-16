# HandyBar awake 自定义输入修复设计（地基④ 验收反馈 · 小改动）

日期：2026-12-16 · 状态：待 owner 批准 · 落点：分支 `phase2-awake`（`ba9498f` 之后追加提交，合并前）

## 1. 背景与根因（owner GUI 验收反馈）

owner 验收 awake 模块时报告「自定义不生效」。排查结论（systematic-debugging，无代码功能缺陷）：

1. **可发现性（主诉，根因）**：自定义分钟输入只在按回车（`.onSubmit`）时提交，无确认按钮、无提示文案。owner 输入后以为已生效。回车后功能正常。
2. **卡死边角（连带，latent）**：`showCustomInput` 是独立 @State——提交成功后收起，但 picker 停在「自定义」；再选「自定义」时 SwiftUI `onChange` 同值不触发 → 输入框永不重展开。变体：**关窗重开**时 `selectedDuration` 已是 `.minutes(n)`，onAppear 同步使 picker 直接显示「自定义」而输入框初值 false → 开窗即见「自定义」却无输入框。即 T5#1 / GUI 验收清单第 7 项，owner 本次裁决一并修复。
3. **ViewBridge 报错（观察项，非缺陷）**：`ViewBridge to RemoteViewService Terminated (NSViewBridgeErrorCanceled)` 出现于提交自定义瞬间（聚焦输入框被移除的时机）；无崩溃记录（DiagnosticReports 最新 HandyBar crash = 12-13，早于本期）、提交功能正常、报错 hint 自标 benign。判定：控制台噪音，记录观察，不阻塞。
4. **xcstrings 工作树噪音（操作性）**：owner Xcode 构建触发重提取——83 键集合与提交态一致、awake 条目内容零差异，仅旧键补 `extractionState: "stale"` + 重排 + 一条旧 comment 改写 + EOF 换行丢失。**实施前必须 `git checkout --` 还原**，在提交态干净基础上加新键（避免噪音混入提交）。

## 2. 目标 / 非目标

**目标**：
- G1 自定义输入的可发现性：输入框下方常驻提示「按回车生效」。
- G2 卡死两类变体（提交后重选不展开 / 关窗重开无输入框）作为不变量消失。
- G3 本地化双语门禁保持绿（83 → 84 键）。

**非目标**：
- 不改提交机制（仍 `.onSubmit` 回车提交；不做实时逐键生效、不加确认按钮、不做失焦提交——后两者方案已在讨论中评估，owner 选最小文案方案）。
- 不动控制器/引擎/路由/图标/钩子（零 Kit 改动）。
- 不改未激活时的反馈语义（合法输入静默记录为待用时长，输入框留存可见值即反馈；owner 已认可，不加「将在激活时生效」提示行）。
- 不修 ViewBridge 噪音（观察项）。

## 3. 决策

### D-F1 提示键（G1）

- 新键 `awake.duration.custom.hint`（沿 awake 家族命名；字典序落在 `.error` 与 `.placeholder` 之间）：
  - en: `Press Return to apply.`
  - zh-Hans: `按回车生效`（owner 原话）
  - comment（英，沿仓库惯例）: `Hint below the custom duration field: the value applies on Return.`
- 位置：自定义输入框正下方，`.font(.caption)` + `Color.secondary` 灰色小字；`customError` 红字在其下方（错误出现时两者共存，布局稳定不跳动）。输入框可见期间恒显（含提交成功后）。

### D-F2 卡死修复（G2）：`showCustomInput` 派生化

`@State private var showCustomInput = false` → 计算属性：

```swift
/// picker 显示「自定义」⇔ 输入框可见（不变量）：提交后不收起、
/// 关窗重开经 onAppear 同步自动展开并带出当前值——两类卡死变体消失。
private var showCustomInput: Bool { pickerSelection == .custom }
```

连带删除四处赋值（`.indefinite` 分支、`applyPreset`、`commitCustom` 成功路径、`.custom` 分支的注释注记相应更新）——派生后这些赋值全部冗余。

**行为变化（取代 ④ 计划 D1 的「成功提交收起」半句）**：提交成功后输入框**保持可见**，显示已提交/已记录的分钟数。与 D-F1 提示行语义自洽（picker=自定义 ⇔ 输入框+提示恒在）。其余 D1 语义（哨兵不立即提交、校验 1-1440、非法行内错误不生效）不变。

**回声路径核对**（实施时验证）：
- 关窗重开持 `.minutes(45)`：onAppear → sync → `pickerSelection = .custom` → onChange 触发 `handlePickerChange(.custom)`（仅清错误，无 selectDuration）→ 输入框展开带出 "45"。无循环。
- 激活中提交 "45"：`selectDuration` → `activeDuration` 变 → onChange → sync → `pickerSelection` 已是 `.custom`（不变，不再触发）；`customMinutes` 归一化重写（" 45"/"045" → "45"；未激活路径不 sync、保留原文——可接受，记录为我的裁决）。
- 非法输入按回车：错误显示，输入框不动（派生值不受影响）。

### D-F3 实施顺序与验证矩阵

1. `git checkout -- Sources/HandyBar/Resources/Localizable.xcstrings`（还原重提取噪音，§1.4）。
2. xcstrings 在提交态干净基础上插入 1 键（手工条目沿 Task 4 模板：comment/extractionState "manual"/双语 translated）。
3. `AwakeWindowView.swift`：派生化 + 删赋值 + 提示行（唯一代码文件）。
4. 验证：
   - V1 `xcodebuild build -scheme HandyBar CODE_SIGNING_ALLOWED=NO` → SUCCEEDED（无新文件，免 xcodegen）。
   - V2 `python3 scripts/check_localization.py …` → `OK: 84 key(s)`。
   - V3 定向回归 `AwakeControllerTests + IOPMAwakeEngineTests + ModuleRegistryTests`（18 例；Kit 零改动，防意外）。
   - V4 `git status` 干净（无 xcstrings 噪音残留、无 xcodeproj 漂移）。
   - V5 owner GUI 复验：① 选自定义 → 输入框下见灰色提示「按回车生效」② 输入 45 回车 → 生效（激活中剩余行 45:00）③ 提交后输入框仍可见 ④ 关窗重开 → 输入框自动展开带出 45 ⑤ 输入 0/9999/abc 回车 → 红字错误不生效 ⑥ 提交瞬间 ViewBridge 报错是否仍在（观察项记录）。
5. 提交：`fix: awake 自定义输入提示行 + 输入框展开派生化（修卡死边角）`。

## 4. 影响面

- 文件：`Sources/HandyBar/Awake/AwakeWindowView.swift`（唯一代码文件）+ `Localizable.xcstrings`（+1 键）+ 本设计文档。
- Kit/引擎/路由/图标/钩子/UI 测试用例：零触碰（既有 `test_launch_hook_opens_awake_window` 只断言开关与窗口标题，不受影响）。
- 键数：83 → 84。

## 5. Approaches（讨论记录）

- **方案 A 实时逐键生效**（未选）：所见即所得但激活中逐键重算倒计时、需防 sync 覆盖输入；owner 认为改动偏大。
- **方案 B 确认按钮**（未选）：显式但 +1 交互步骤、卡死仍需单独修。
- **方案 C 失焦提交**（排除）：SwiftUI macOS 无可靠失焦回调。
- **方案 D 提示文案 + 派生化修卡死**（owner 选定）：最小改动直面根因（可发现性），卡死作为不变量修复顺带消失。
