# HandyBar 面板改造：图标网格布局 — 设计文档

日期：2026-12-21
状态：owner 已批准（visual companion UI 稿 + 裁决清单，owner「按你推荐的」= 4 列 + 全部推荐裁决）
范围：**仅 app 层 UI**；Kit 层零改动

## 1. 意图与动机

面板现状 = 300px 宽垂直列表：10 个模块行 + 3 个底部项 ≈ 406px 高，模块越多越长
（maxHeight 520 封顶后滚动）。owner 2026-12-21 拍板：改成图标网格布局，压缩纵向
空间，先出 UI 稿再开发。UI 稿已经 visual companion 呈报并获批准
（`.superpowers/brainstorm/63381-1797902176/`，session 内容 `panel-icon-grid.html`）。

## 2. 目标 / 非目标

**目标：**
- 模块区改 **4 列图标网格**（图标 + 标签），高度 ≈406 → ≈300（−26%），且模块增多时收益放大
- 面板宽度 300 → 360
- planned 模块（未来 ⑭⑮ 等）= 同网格灰置 + 阶段角标，**不再按分类分组**
- Kit 层零改动（`ToolModule` 协议不动）
- 点击行为不变：开模块窗口 + 硬前置（`moduleWindowRouting` 原样）

**非目标 / 反目标：**
- 不自绘图标（SF Symbols 系统符号：零资产成本、深浅色自适应、与 app 现有用图一致）
- 不做面板 resize / 拖拽 / 模块拖拽排序 / 固定-pin 交互
- 不改 footer 行为（设置 / 检查更新 / 退出保持文本行）
- 不改任何模块窗口内部

## 3. 约束

- macOS 15.0；SwiftUI；面板 = `MenuBarExtra(isInserted:)` + `.menuBarExtraStyle(.window)`，
  内容 `HandyBarPanelView`（宽度在视图内 `.frame(width:)` 控制）
- 双语文案 en + zh-Hans，`scripts/check_localization.py` 守卫（现 192 键）；
  本改造**预期零新增键**（复用 `module.*.title` + `panel.settings` / `panel.check-for-updates` /
  `panel.quit` / `panel.phase.tag`）；`category.*.title` 键面板不再使用但保留在 xcstrings
- 高度自适应沿 2026-12-18 设计（`ScrollView { VStack }` 稳定理想高度，首点不裁剪）
- 真实 warning 数基线 3；全量门 293/1S/0F；UI 测试不在门内（§7 一并处理）

## 4. 方案（列数选型，owner 已拍板）

| 方案 | 行数（10 模块） | 宽 | 权衡 |
|------|------|------|------|
| 3 列 | 4 行 | ~300 | 与现状高度差有限，收益小 |
| **4 列（owner 选）** | 3 行（4+4+2） | ~360 | 均衡：格子宽裕，英文标签可两行换行 |
| 5 列 | 2 行 | ~400 | 最矮但格子窄，英文标签（Image Upscaler）更挤 |

## 5. 设计决策（owner 批准的裁决）

1. **网格**：4 列等宽；格 = SF Symbol 图标（26pt）+ 标签（11.5pt 居中，下方）；
   hover = 圆角高亮（沿现状）；planned 格灰置（~0.4 opacity）+ 点击禁用
2. **图标**：SF Symbols；映射 `module.id → symbol name` 放 **app 层**（与
   `moduleWindowRouting` 同模式），Kit 协议零改动。建议符号表（builder 可按视觉微调）：
   - image-upscaler → `arrow.up.left.and.arrow.down.right`
   - awake → `cup.and.saucer.fill`（菜单栏已在用同族）
   - color-picker → `eyedropper`（取色器窗口已在用）
   - power-rename → `pencil.circle`
   - image-resizer → `arrow.down.right.and.arrow.up.left`
   - power-ocr → `text.viewfinder`
   - light-switch → `circle.lefthalf.filled`
   - hosts → `network`
   - mouse-utils → `cursorarrow.rays`（备选 `location.north.fill`）
   - zoomit → `plus.magnifyingglass`
3. **图标颜色**：单色 primary（深浅色自适应），不用强调色
4. **标签**：复用现有双语文案键；英文长名自动两行换行；标签区固定两行高、垂直居中
   → 网格行高恒定（不因个别标签换行参差不齐）
5. **planned 模块**：同网格灰置 + 右上角「第 N 阶段」角标（复用 `panel.phase.tag` 格式），
   不按分类分组；当前无 planned 模块，⑭⑮ 上线即此形态
6. **footer**：分隔线 + 3 个文本行（设置… / 检查更新… / 退出 HandyBar），行为不变；
   **必须保持 Button 形态**（UI 测试 `panel.buttons["Settings…"]` 定位依赖）
7. **面板尺寸**：宽 360；高度自适应内容；maxHeight 封顶沿 520（未来模块超出再滚动）

## 6. 改动面（文件）

- `Sources/HandyBar/App/HandyBarPanelView.swift`：body 模块区重写为网格
  （新 `ModuleGridCellView` 接替 `ModuleRowView` 的模块角色）；图标映射表；
  width 300→360；planned 分支并入同一网格
- `UITests/HandyBarUITests/SmokeUITests.swift`：面板测试更新（§7）
- 本地化：预期零新增键（复用现有）；若 builder 新增角标/提示文案，按 xcstrings 惯例走
- Kit 层：**零改动**

## 7. UI 测试影响（已知，本任务一并处理）

- `test_panel_lists_upscaler_and_planned_modules`：「至少一个 Phase 2 planned 行」断言
  **已过期**——⑬ 收官后 10 模块全 available，无 planned 行（UI 测试不在门内，未暴露）。
  本任务更新为：断言 10 个 available 模块标签存在（双语任一）；planned 形态留注释
  （⑭⑮ 上线时补断言）
- `test_panel_settings_row_opens_settings_window`：footer 保持 Button → 预期零改动，回归验证
- 模块标签保持 `Text` → `staticTexts` 定位继续有效

## 8. 留给 builder 的

- 具体符号选用微调（建议符号在 26pt 下观感不佳可换同族替代）
- 网格间距 / 圆角 / 内边距视觉微调（以 UI 稿比例为准）
- `LazyVGrid` vs `Grid` 选型（4 列定数，末行 2 格左对齐）
- 角标位置（右上）与字号；图标 accessibilityLabel（标签已可见，双保险）

## 9. 已知限制

- 图标网格无分类信息（原 planned 分组语境消失）——可接受：面板是启动器不是百科
- 线框图标为手绘占位；实装 = SF Symbols，观感以实机为准
- 面板变宽 360 后，菜单栏下拉视觉变宽（owner 已在 UI 稿中确认接受）