# 面板高度自适应内容（设计 · 短文档）

> 2026-12-18 · 状态：**待 owner 批准** · 关联分支：`phase2-imageresizer`（追加 commit，与命名重定位一起验收/合并） · 来源：owner GUI 验收中报「退出 HandyBar 后面还有很多空的地方，能根据内容决定下拉菜单长度吗」（截图 2026-12-18 21.52）

## 1. 意图与为什么

面板底部有 ~60pt 空白。根源：`HandyBarPanelView.swift:67` 硬编码 `.frame(width: 300, height: 360)`——当年为修「`List` 在 `MenuBarExtra(.window)` 首次布局 pass 报不稳定（lazy）高度 → 面板第一次点击被裁切」的 bug 而定的确定性高度（注释在案：按当时 ~12 行 ≈340pt + 余量）。

内容此后变少：现 ~11 行（6 可用模块 + 1 计划分组头 + LightSwitch + 3 按钮 ≈ 300pt）< 360pt → 底部空白。目标：面板高度随内容自适应，消掉空白；且未来模块增多时不溢出屏幕。

## 2. 目标 / 非目标

**目标**：
- G1：面板高度 = 内容高度（`MenuBarExtra(.window)` 按内容 ideal 尺寸定高），无多余空白。
- G2：宽度保持 300 不变。
- G3：内容增长防护——`maxHeight` 上限，超出可滚动（roadmap 模块持续上线）。
- G4：零测试波及（UITests 只断言面板内文本/按钮存在，不断言尺寸——已核实 `SmokeUITests.swift`）。

**非目标**：
- 不改其他窗口、模块行内容、路由。
- 零新增本地化键（145 门不变）；分组头沿用现有 `category.*.title` 键。
- 不改 `MenuBarExtra` 的 `.window` 样式。
- 不追求与 `List` 默认视觉像素级一致——尽量近似，owner 目视验收为准。

## 3. 方案（owner 已选）与裁决

**A（owner 选）· `List` → `ScrollView + VStack`，去固定高**：`VStack` 的 ideal 高度是稳定确定值（无 `List` 的 lazy 问题），直捣根源；面板高度随内容。
- B · 保留 `List` 按行数估算高度：确定性保留但行高魔法数，文本换行/字体变化漂移——「假自适应」，弃。
- C · 保留 `List` + `GeometryReader` 测量：最精确但可能 reintroduce 首次点击裁切 bug（fixed height 正是为它而生），弃。

**主代理裁决（owner 可否决）**：
- J1：视觉复刻——行 padding / 分组头样式 / hover 高亮用 `VStack` + `Text`/`Button` + `.onHover` 手工近似 `List` 默认外观（现状截图无可见分隔线，主要是行距 + hover 圆角高亮）。
- J2：`maxHeight` 上限定 **520pt**（提议值；当前内容 ~300pt 远低于上限，仅为未来模块增多防溢出；值可调）。
- J3：回退条款——若实证发现 `ScrollView` 在 `MenuBarExtra(.window)` 里也报不稳定 ideal 高度（首点裁切/高度错误），回退方案 B（行数估算，确定性）。

## 4. 改动面（blast radius）

- `Sources/HandyBar/App/HandyBarPanelView.swift`（1 文件）：body 容器 `List` → `ScrollView { VStack }`；`.frame(width: 300, height: 360)` → `.frame(width: 300)` + `.frame(maxHeight: 520)`；`Section` 头与行样式手工复刻；删除/改写 L61-66 注释（原 bug 记录改为新方案说明）。
- 零 Kit 层、零本地化、零测试改动。

## 5. 已知风险与实证验证

- **R1（核心，已呈 owner）**：`ScrollView` 在 `MenuBarExtra(.window)` 里是否报稳定 ideal 高度，主代理不能 100% 确定——需 Xcode 实证：**第一次点击**不裁切 + 高度贴合内容 + 无空白。owner GUI 验收即门禁；不稳则走 J3 回退。
- R2：视觉回归——hover/分组头可能与 `List` 默认略有差异；近似复刻，owner 目视验收为准。
- R3：首次点击裁切回归（当年 fixed height 所修 bug）——列入实证项。

## 6. 时序

追加 commit 到 `phase2-imageresizer` 分支 → owner GUI 验收**一并验**（命名重定位「图片缩小」+ 本面板高度）→ 合并/push 停止点不变。

## 7. 留给 builder 的

实现 + 视觉复刻细节（J1/J2）+ build 验证（`build-for-testing` + 本地化门 145 复核）；R1/R2/R3 实证与目视验收 = owner Xcode 环节。