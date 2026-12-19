# 面板高度自适应内容 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** HandyBar 主面板高度随内容自适应（消底部空白），`List` → `ScrollView + VStack`，去固定 360 高。

**Architecture:** 单文件改动（`HandyBarPanelView.swift`）：body 容器换 `ScrollView { VStack }`，宽 300 保留、`maxHeight: 520` 上限；`List` 的 Section 头/行 hover 视觉手工近似复刻（设计 J1）；`ModuleRowView` 公共签名不变。

**Tech Stack:** SwiftUI（macOS 15.0）· `MenuBarExtra(.window)` 按内容 ideal 尺寸定高。

**Spec:** `docs/superpowers/specs/2026-12-18-handybar-panel-autoheight-design.md`（owner 批准 2026-12-18）

## Global Constraints

- 仅 App 层：Kit 层零改动（§5.2 纪律）；本地化零新增键，门 `OK: 145` 不变；本改动**不触碰 xcstrings**。
- commit 惯例：`feat(panel): 中文描述`，heredoc `git commit -F -`。
- 分支：`phase2-imageresizer` 追加 commit；owner GUI 验收与命名重定位一并验；合并/push = owner 停止点。
- A1 诚实：ScrollView 在 `MenuBarExtra(.window)` 的 ideal 高度稳定性 = R1 实证项，不假装已验证。

## Review Focus

1. **首点裁切回归（R3）**：面板第一次点击必须完整显示——当年 fixed height 所修 bug，预期不复发。钉法：owner Xcode 实证（无自动化路径，见 Task 1 诚实 TDD 说明）。
2. **ScrollView ideal 高度不稳（R1）**：预期高度贴合内容、无空白；不稳则按设计 J3 回退方案 B（行数估算）。钉法：owner Xcode 实证 + J3 回退条款在案。
3. **空白复发**：内容 < 上限时面板 = 内容高。钉法：owner 目视。
4. **未来增长溢出（G3）**：模块增多超 520pt 时可滚动不截断。钉法：结构审查（ScrollView 在案）+ owner 目视。
5. **hover 反馈丢失**：可交互行悬停仍有圆角高亮，planned 行不亮。钉法：代码审查（`ModuleRowView`/`PanelFooterButton` 的 `onHover` + disabled 分支）+ owner 目视。

---

### Task 1: 面板容器 List → ScrollView+VStack 自适应

**Files:**
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`（body L14-68、`ModuleRowView` L120-149、新增文件私有 `PanelFooterButton`）

**Interfaces:**
- Consumes: 无前置任务。
- Produces: `HandyBarPanelView`（body 不变公共面）、`ModuleRowView(module:onTap:)`（**签名不变**，仅内部加 hover/padding——本文件 2 处调用零波及）、`PanelFooterButton(titleKey:action:)`（文件私有，仅本文件 3 处 footer 用）。

- [ ] **Step 1: body 容器重写**

`List { … }` → `ScrollView { VStack(alignment: .leading, spacing: 2) { … }.padding(.vertical, 8) }`，结构对位：
- `ForEach(pinnedModules …)` → `ModuleRowView` 行，原样。
- `Section { … } header: { … }` → 扁平化：分组头 `Text` + 组内 `ForEach` 行。分组头样式基线：`.font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8).padding(.bottom, 2).padding(.horizontal, 8)`（基线值，owner 目视验收可调——设计 R2）。
- 3 个 footer `Button` → `PanelFooterButton(titleKey:action:)`（Step 3 定义）。
- frame：`.frame(width: 300, height: 360)` → `.frame(width: 300, maxHeight: 520)`（设计 J2）。

- [ ] **Step 2: 改写 L61-66 注释**

原注释（List 首布局 lazy 高度 bug 史）改写为新方案说明：保留一句 bug 史（为何不用 `List`）+ 新方案（`ScrollView`+`VStack` ideal 高度稳定确定）+ 指向设计文档 R1/J3（实证未过则回退方案 B）。

- [ ] **Step 3: 新增 `PanelFooterButton`（文件私有）**

```swift
private struct PanelFooterButton: View {
    let titleKey: LocalizedStringKey
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(titleKey)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
                .padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(isHovering ? Color.secondary.opacity(0.15) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
```

3 处调用：`panel.settings`/`openSettings()`、`panel.check-for-updates`/`updates.checkNow()`、`panel.quit`/`NSApp.terminate(nil)`（Quit 注释 L49-50 保留）。

- [ ] **Step 4: `ModuleRowView` 加 hover + 行 padding**

签名不变（`module`/`onTap`）。body 的 `HStack` 之后追加：`.padding(.vertical, 5).padding(.horizontal, 8)` + `.background(RoundedRectangle(cornerRadius: 6).fill(isHovering && !isPlanned ? Color.secondary.opacity(0.15) : .clear))` + `@State private var isHovering = false` + `.onHover { isHovering = $0 }`（在 `.disabled(isPlanned)` 之前）。其余（accent/灰、Phase 标签、onTapGesture 守卫）逐字不变。

- [ ] **Step 5: 验证**

```bash
xcodebuild build-for-testing -scheme HandyBar -destination 'platform=macOS'   # exit 0 + TEST BUILD SUCCEEDED
python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings   # OK: 145
grep -n "height: 360" Sources/HandyBar/App/HandyBarPanelView.swift   # 0 命中
git status --porcelain   # 仅本文件改动，xcstrings 零 diff
```

**诚实 TDD 说明**：无可运行测试钉 SwiftUI 面板布局——UI runner 环境阻塞（Phase 0 先例，冒烟只写不跑）；KitTests 零 App 层覆盖；现有 UI 测试断言面（`staticTexts`/`buttons` 按文本查找）在新容器下语义不变，零改动。验证 = build + 门 + grep + **owner Xcode 实证**（Review Focus 1-5：首点不裁切/高度贴合/无空白/可滚动/hover）。

- [ ] **Step 6: Commit**

```bash
git add Sources/HandyBar/App/HandyBarPanelView.swift
git commit -F - << 'EOF'
feat(panel): 面板高度自适应内容——List→ScrollView+VStack，去固定 360 高

底部空白根源 = 硬编码 height 360（当年修 List 首布局 lazy 高度
裁切 bug）。VStack ideal 高度稳定确定，面板随内容定高；
maxHeight 520 防未来模块溢出（设计 J2）；hover/分组头手工
近似复刻（J1）。R1 实证未过则回退方案 B（J3）。
EOF
```

- [ ] **Step 7: 收口**

owner GUI 验收（与命名重定位一并）：Xcode 重建启动 → 面板首点完整 + 高度贴合内容无空白 + hover 高亮 + 「图片缩小」新名 → 合并/push 停止点（owner 拍板）。