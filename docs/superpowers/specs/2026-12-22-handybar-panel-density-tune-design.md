# HandyBar 面板密度调整 — 设计文档

日期：2026-12-22
状态：owner 已批准（Option A：均匀 ~20% 密度收紧）
范围：**仅 app 层 UI 参数**；Kit 层零改动；本地化键零新增

## 1. 意图与动机

2026-12-21 图标网格改造（4 列 + 双行标签）已落地，owner 视觉验收后反馈：
面板整体偏松，希望进一步收紧密度以显示更多模块，同时保持 4 列网格 + 双行标签 +
Phase 角标的核心设计不变。

**Owner 裁决（2026-12-22）：**
- **Option A**（选定）：均匀 ~20% 密度收紧，保留网格 + 双行标签
- Option B（否决）：改 3 列大图标（牺牲信息密度换视觉冲击）
- Option C（否决）：垂直滚动列表（回归旧形态）

## 2. 密度参数调整（钉值）

| 参数 | 旧值 | 新值 | 变化 | 理由 |
|------|------|------|------|------|
| **面板宽度** | 360px | 340px | −20px | 4 列等宽下每列仍 ≥80px，标签可两行换行 |
| **VStack spacing** | 4pt | 3pt | −25% | 行间距收紧，减少纵向空白 |
| **HStack spacing** | 4pt | 3pt | −25% | 列间距收紧，与行间距对齐 |
| **图标字号** | 22pt | 18pt | −18% | SF Symbols 在 18pt 仍清晰可辨 |
| **标签字号** | 11.5pt | 10.5pt | −9% | 双行标签保持可读（中文 10.5pt ≈ 小五号） |
| **标签区高度** | 28pt | 24pt | −14% | 双行 10.5pt 行高 ≈24pt 足够 |
| **格子垂直 padding** | 6pt | 4pt | −33% | 上下留白收紧，hover 高亮区仍 ≥32pt |

**综合效果：**
- 面板高度：~406px → ~340px（−16%）
- 每行模块高度：~54px → ~44px（−18%）
- 10 模块总高度：3 行 × 44 + 2 行间距 × 3 = 138px（原 3 × 54 + 2 × 4 = 170px）

## 3. 设计决策（owner 批准）

### 3.1 网格结构不变
- 4 列等宽（`HStack(spacing: 3)` + `ForEach` 分块）
- 非 lazy `VStack`/`HStack`（R1 先例：首点不裁剪）
- planned 模块灰置（`opacity 0.4`）+ Phase 角标
- footer 保持文本行（设置 / 检查更新 / 退出）

### 3.2 图标与标签
- SF Symbols 系统符号（零资产成本，深浅色自适应）
- 图标 18pt，标签 10.5pt 居中
- 标签最多 2 行（`.lineLimit(2)`），短行用 `Color.clear` 占位保持 1/4 宽

### 3.3 交互不变
- 点击 = 开模块窗口 + 硬前置（`moduleWindowRouting` 原样）
- hover = 圆角高亮（`RoundedRectangle` 6pt 圆角，`Color.secondary.opacity(0.15)`）
- 不自定义图标、不拖拽排序、不固定-pin

## 4. 约束与守卫

- **本地化**：零新增键（复用 `module.*.title` + `panel.*`）；`scripts/check_localization.py` 门须过（现 192 键）
- **Kit 层**：`ToolModule` 协议零改动；`BuiltInModules` 注册不变
- **构建**：warning 基线 3；全量门 293/1S/0F
- **UI 测试**：环境性失败已接受（TCC 限制），不重跑不改绿

## 5. 实现范围

**单文件改动：** `Sources/HandyBar/App/HandyBarPanelView.swift`
- `.frame(width: 340)`（原 360）
- `VStack(spacing: 3)`（原 4）
- `HStack(spacing: 3)`（原 4）
- `.font(.system(size: 18))`（原 22）
- `.font(.system(size: 10.5))`（原 11.5）
- `.frame(height: 24)`（原 28）
- `.padding(.vertical, 4)`（原 6）

**本地化文件：** `Localizable.xcstrings` 仅因 Xcode 提取器重排序产生 diff，
**不随本任务提交**（已知噪声模式，沿 2026-12-21 先例）。

## 6. 验收门（三道）

1. **构建门**：`xcodebuild build` 零新 warning（基线 3）
2. **本地化门**：`scripts/check_localization.py --xcstrings Sources/HandyBar/Resources/Localizable.xcstrings` 退出 0
3. **Kit 套件门**：全量测试 293/1S/0F（UI 测试环境性失败除外）

**Owner GUI 验收**（停止点）：
- 面板宽度 340px，4 列图标网格
- 图标 18pt，标签 10.5pt 双行
- planned 模块灰置 + 角标
- hover 高亮正常
- 点击行为不变

## 7. 非目标

- 不改面板高度自适应逻辑（沿 2026-12-18 设计）
- 不改模块窗口内部
- 不做 resize / 拖拽 / 排序
- 不改 footer 行为

## 8. 先例与引用

- **设计文档**：`docs/superpowers/specs/2026-12-21-handybar-panel-icon-grid-design.md`（图标网格基线）
- **实施计划**：`docs/superpowers/plans/2026-12-21-handybar-panel-icon-grid.md`
- **Owner 裁决**：2026-12-22，Option A（均匀密度收紧）
- **视觉稿**：`.superpowers/brainstorm/63381-1797902176/panel-icon-grid.html`（2026-12-21）