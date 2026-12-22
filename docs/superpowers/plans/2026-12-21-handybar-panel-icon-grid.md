# HandyBar 面板图标网格改造 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 面板模块区从 300px 垂直列表改为 360px 宽 4 列图标网格（高度 −26%），Kit 层零改动。

**Architecture:** 仅 app 层 UI 重写：`HandyBarPanelView` 模块区改网格（SF Symbols 图标映射放 app 层静态字典，与 `moduleWindowRouting` 同模式）；planned 模块并入同一网格（灰置 + 阶段角标，不再分类分组）；footer 三按钮原样。UI 测试对齐新现实（修复已过期的 planned 断言）。

**Tech Stack:** SwiftUI（macOS 15.0）；MenuBarExtra `.menuBarExtraStyle(.window)`；SF Symbols。

**Spec:** `docs/superpowers/specs/2026-12-21-handybar-panel-icon-grid-design.md`（owner 已批准：4 列 + 全部推荐裁决）

## Global Constraints

- macOS 15.0；SwiftUI；面板 = `MenuBarExtra(isInserted:)` + `.menuBarExtraStyle(.window)`，内容 `HandyBarPanelView`
- **Kit 层零改动**：`ToolModule` 协议不动；图标映射放 app 层（设计 §5.2）
- 双语文案 en + zh-Hans；**预期零新增本地化键**（复用 `module.*.title` / `panel.settings` / `panel.check-for-updates` / `panel.quit` / `panel.phase.tag`）；`category.*.title` 键面板不再使用但保留（check_localization 只查缺译不查 unused，已核实）
- 本地化门：`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` → exit 0，`OK: 192 key(s), ...`，且 `git diff --stat` 对 xcstrings 为空（脚本要求显式路径参数，裸跑 = exit 2——2026-12-21 T1 评审勘误）
- 构建门：`xcodebuild -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug build CODE_SIGNING_ALLOWED=NO` → SUCCEEDED；真实 warning 数 = 输出中 `grep -cE '\.swift:[0-9]+:[0-9]+: warning:'` = 基线 **3**（delta 0）
- 全量门（回归保险，预期零变动）：`xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO` → **293 executed / 1 skipped / 0 failures**
- **高度自适应必须用非 lazy 容器**（VStack/HStack 分块）：R1 先例（2026-12-18 auto-height 设计）= lazy 容器（List）首过理想高度不稳 → 首点裁剪。禁用 LazyVGrid/List 承载网格
- footer 三行**必须保持 `Button` 形态**（UI 测试 `panel.buttons["Settings…"]` 定位依赖）
- 点击行为不变：`onTap(for:)` / `moduleWindowRouting` / `ModuleWindow.open` 原样
- 无新文件 → **无需 xcodegen 再生成**（两个 Task 都只改既有文件）
- commit 约定：`feat/fix/docs(scope): 中文描述`，heredoc `git commit -F -`；scope = `panel`
- `.planning/` 与 `.superpowers/` 保持 untracked，永不 commit

## Review Focus

规格暗示但无单测覆盖、最可能咬人的失效模式（UI 层无法钉单测，逐行给出钉住机制）：

1. **首点面板裁剪**（R1 先例）：网格若用 lazy 容器，首次点开可能裁剪 → 钉住：T1 Step 1 强制非 lazy 分块 + GUI 验收 1。
2. **末行 2 格被拉伸**：HStack 行内 2 个 cell 若不设占位会各占半宽 → 钉住：T1 Step 1 强制每行补满 4 槽（`Color.clear`）+ GUI 验收 2。
3. **英文长名溢出 / 行高参差**：`Image Upscaler`、`Mouse Utils`、`Hosts Editor` 在 84pt 格内 → 钉住：T1 标签两行固定区（`lineLimit(2)` + `frame(height: 28)`）+ GUI 验收 5（en 界面）+ T2 staticTexts 存在性。
4. **深色模式可读性**：图标/标签须随系统外观 → 钉住：图标用 template 色 primary（不硬编码颜色）+ GUI 验收 4。
5. **planned 格可点/不灰**（未来 ⑭⑮ 上线即现形）：须 `disabled` + 灰置 + 无 hover → 钉住：T1 代码结构（`.disabled(isPlanned)` 沿现状）+ T2 测试注释（⑭⑮ 上线补断言）。
6. **footer Button 可达性破坏**：设置行 UI 测试依赖 `panel.buttons` → 钉住：T1 不动 `PanelFooterButton` + 既有 `test_panel_settings_row_opens_settings_window`（T2 编译验证）。

## Owner GUI 验收清单（合并前，沿先例）

1. 首点面板打开无裁剪；宽 ≈360、高 ≈300（10 模块无滚动条）
2. 4 列网格 4+4+2；末行左对齐不拉伸；图标与标签居中对齐
3. hover 圆角高亮；抽查 3 个模块（ZoomIt / 取色器 / Hosts 编辑）点击开正确窗口
4. 深色模式：图标与标签清晰可读
5. 英文界面：长名两行换行、无溢出、行高一致
6. zh-Hans：10 个标签全部正确
7. footer 三项可点（设置开窗口 / 检查更新 / 退出）

---

### Task 1: 面板图标网格重写（app 层）

**Files:**
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`（整文件重写模块区；`PanelFooterButton` 与 `onTap`/`moduleWindowRouting` 原样保留）

**Interfaces:**
- Consumes: `ToolModule`（Kit，零改动）、`ModuleRegistry`、xcstrings 既有键、既有 `onTap(for:)` 路由
- Produces: `HandyBarPanelView`（类型名与使用方 `HandyBarApp.swift:103` 不变）；文件内 `ModuleGridCellView`（新 cell 视图）与 `moduleIcons`（私有静态映射）；T2 依赖的渲染契约 = 模块标签仍是 `Text(LocalizedStringKey(module.titleKey))` → `staticTexts` 可定位；footer 仍是 `Button`

**说明（无 RED-GREEN 的理由，沿 R3 先例）：** app 层 SwiftUI 视图无单测 target（Kit 测试 import 不到 app 模块；MouseUtils T2 / ZoomIt T2 同款明示偏差）。验证 = 构建门 + 本地化门 + 全量门 + T2 UI 测试 + owner GUI 验收。

- [ ] **Step 1: 重写 `HandyBarPanelView.swift` 模块区为 4 列图标网格**

结构（签名级；body 由实现者写）：

```swift
// HandyBarPanelView 内：
private static let moduleIcons: [String: String] = [
    "image-upscaler": "arrow.up.left.and.arrow.down.right",
    "awake": "cup.and.saucer.fill",
    "color-picker": "eyedropper",
    "power-rename": "pencil.circle",
    "image-resizer": "arrow.down.right.and.arrow.up.left",
    "power-ocr": "text.viewfinder",
    "light-switch": "circle.lefthalf.filled",
    "hosts": "network",
    "mouse-utils": "cursorarrow.rays",
    "zoomit": "plus.magnifyingglass",
]
private static let fallbackIcon = "puzzlepiece"   // 未来模块未映射时兜底（⑭⑮ 上线时补映射）

/// available 在前、planned 在后，各按 registry 顺序（替代 pinnedModules + plannedGroups）
private var allModules: [ToolModule] {
    registry.all.filter { $0.availability == .available }
        + registry.all.filter { $0.availability == .planned }
}
```

body 模块区（**非 lazy 分块，Review Focus #1**）：`ScrollView { VStack { 网格; 分隔线; footer×3 } }`，网格 = `VStack(spacing: 4)` 包 `allModules` 按 stride(0, 4) 分块，每块一个 `HStack(spacing: 4)`，**行内不足 4 格补 `Color.clear` 占位至 4 槽**（Review Focus #2）；每格 `.frame(maxWidth: .infinity)` 等宽。尺寸：`.frame(width: 360)`（原 300）+ `.frame(maxHeight: 520)` 不变；外层 `.padding(.vertical, 8)` 沿现状，网格另加 `.padding(.horizontal, 6)`（UI 稿比例，builder 可微调）。

`ModuleGridCellView`（新 struct，文件内）：

```swift
struct ModuleGridCellView: View {
    let module: ToolModule
    var onTap: (() -> Void)? = nil
}
```

行为（沿 `ModuleRowView` 的 hover/disabled/onTapGesture 模式）：
- 图标 `Image(systemName: Self.moduleIcons[module.id] ?? Self.fallbackIcon).font(.system(size: 26))`，**template 色随 primary**（Review Focus #4，不硬编码颜色）
- 标签 `Text(LocalizedStringKey(module.titleKey)).font(.system(size: 11.5)).multilineTextAlignment(.center).lineLimit(2).frame(height: 28)`（两行固定区 → 行高恒定，Review Focus #3）
- planned：`.opacity(0.4)` + `.disabled(true)` + 无 hover 高亮；右上角标 `.overlay(alignment: .topTrailing)` = `Text(verbatim: String(format: Self.phaseTagFormat, module.roadmapPhase)).font(.system(size: 9)).foregroundStyle(.secondary)`（复用现有 `phaseTagFormat`；`phaseTagFormat` 从 `ModuleRowView` 移入 `ModuleGridCellView`）
- hover：非 planned 且 hovering → `RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15))`（沿现状）
- 点击：`guard !isPlanned` + `onTap?()`（沿现状）；不另加 accessibility 修饰（可见 Text 标签已覆盖 a11y，设计 §8 留白裁决 = 不加）

删除（仅本文件使用，已核实）：`ModuleRowView`、`plannedGroups`、`categoryTitleKey`、`pinnedModules`。**保留原样**：`PanelFooterButton`、`onTap(for:)`、`moduleWindowRouting`、`UpdateController` 环境对象、footer 三按钮。

- [ ] **Step 2: 构建门**

Run: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug build CODE_SIGNING_ALLOWED=NO`
Expected: `** BUILD SUCCEEDED **`；`... | grep -cE '\.swift:[0-9]+:[0-9]+: warning:'` = **3**（基线，delta 0）

- [ ] **Step 3: 本地化门**

Run: `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings && git diff --stat Sources/HandyBar/Resources/Localizable.xcstrings`
Expected: `OK: 192 key(s), ...` exit 0；xcstrings diff 为空（零新增键；若意外新增 = 偏离设计 §5，停下来呈报）

- [ ] **Step 4: 全量回归门**

Run: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO`
Expected: **293 executed / 1 skipped / 0 failures**（Kit 零改动，此门是回归保险；若红 = 意外触及 Kit，停下来呈报）

- [ ] **Step 5: Commit**

```bash
git add Sources/HandyBar/App/HandyBarPanelView.swift
git commit -F - <<'EOF'
feat(panel): 模块区改 4 列图标网格

面板 300→360 宽；垂直列表→图标网格（高 −26%）。SF Symbols 映射放 app 层
（moduleWindowRouting 同模式，Kit 零改动）；planned 并入同网格（灰置 +
阶段角标，不再分类分组）；非 lazy 分块沿 auto-height R1 先例；末行补
Color.clear 占位保列宽；footer 三按钮原样（UI 测试 Button 定位依赖）。
EOF
```

---

### Task 2: UI 测试对齐图标网格

**Files:**
- Modify: `UITests/HandyBarUITests/SmokeUITests.swift:25-47`（`test_panel_lists_upscaler_and_planned_modules`）

**Interfaces:**
- Consumes: Task 1 渲染契约（模块标签 = `Text` → `staticTexts`；footer = `Button`）；既有私有 helper `launchApp()` / `openPanel(from:)` / `waitAnyExistence(of:timeout:)`
- Produces: 更新后的测试方法 `test_panel_grid_lists_all_available_modules`（无下游消费）

- [ ] **Step 1: 更新过期断言**

`test_panel_lists_upscaler_and_planned_modules` → 更名 `test_panel_grid_lists_all_available_modules`：
- 保留 upscaler 双语断言（`Image Upscaler` / `图片放大器`）
- **删除** Phase 2 / 第 2 阶段断言（:40-46，已过期：⑬ 收官后 10 模块全 available，无 planned 行）
- **新增**：其余 9 个模块双语标签存在性断言，每对 `waitAnyExistence(of: [panel.staticTexts[en], panel.staticTexts[zh]], timeout: 5)`：
  `Awake/保持唤醒`、`Color Picker/取色器`、`Power Rename/批量重命名`、`Image Resizer/图片缩小`、`Power OCR/文字识别`、`Light Switch/深浅色切换`、`Hosts Editor/Hosts 编辑`、`Mouse Utils/鼠标工具`、`ZoomIt/ZoomIt`
- 方法注释更新：说明网格形态；planned 格（灰置 + 角标）断言留 TODO 注释（⑭⑮ 上线时补）
- `test_panel_settings_row_opens_settings_window` **零改动**（footer 保持 Button；Review Focus #6）

- [ ] **Step 2: UI 测试编译门**

Run: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar build-for-testing CODE_SIGNING_ALLOWED=NO`
Expected: `** TEST BUILD SUCCEEDED **`（UITests target 编译通过）

- [ ] **Step 3:（可选强证据）实跑面板 UI 测试**

Run: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarUITests/SmokeUITests/test_panel_grid_lists_all_available_modules -only-testing:HandyBarUITests/SmokeUITests/test_panel_settings_row_opens_settings_window CODE_SIGNING_ALLOWED=NO`
Expected: 两测绿。若环境性失败（status-item 点击不稳定等），记录并降级为 owner GUI 验收覆盖——**不阻断**（UI 测试不在项目门内，沿先例）

- [ ] **Step 4: Commit**

```bash
git add UITests/HandyBarUITests/SmokeUITests.swift
git commit -F - <<'EOF'
fix(panel): 面板 UI 测试对齐图标网格并修复过期断言

test_panel_lists_upscaler_and_planned_modules → test_panel_grid_lists_all_
available_modules：删除已过期 Phase 2 planned 断言（⑬ 后 10 模块全
available），改为 10 模块双语标签存在性；planned 格断言留 TODO（⑭⑮
上线补）。settings footer 测试零改动（Button 形态保持）。
EOF
```

---

## 完成定义

T1 + T2 全绿 + owner GUI 验收 7 项全过 → finishing-a-development-branch → 合并/push（owner 停止点）。