# MouseUtils 涟漪彩虹色系修订（v1.1）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 涟漪三环从「黑白双描边」改为彩虹色系（三环光谱弧各一色相 + 白 1pt 内衬保留、黑 2.5pt 外描边移除），应对不同桌面主题配色。

**Architecture:** 单文件颜色逻辑改动——`PointerRippleOverlayWindow.swift` 的 `RippleRingContainerView.buildRings()` 按环 index 取色 + 类注释同步。几何（P1–P3）/动画时序（P5）/穿透（裁决①）/热键/本地化/测试全部不变；色板落 app 层（Kit 零 AppKit 不破）。

**Tech Stack:** AppKit CALayer border color（`NSColor(srgbRed:green:blue:alpha:)` 固定值）。

**Spec:** `docs/superpowers/specs/2026-12-19-handybar-phase3-mouseutils-design.md`（§5 裁决② v1.1 + §2 修订决策记录 + §9-2 验收项）——实施者须读裁决② v1.1 全文。

## Global Constraints

- macOS 15.0；Kit 层零 AppKit/SwiftUI（**本任务不触 Kit**——色板落 app 层）。
- **零新权限/零新框架/零新 target**；无 project.yml 改动；无新文件 → **无需 xcodegen 再生成**（T3 先例：全既有文件）。
- 本地化不变：182 键零改动；门复核 `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` → `OK: 182`。
- 测试基线不变：全量 **284 executed / 1 skipped / 0 failures**（颜色不进单测——外观 = owner GUI 验收 §9-2，设计 §7 诚实 TDD 说明先例）。
- commit 约定 `feat(mouse-utils): 中文描述`（heredoc `git commit -F -`）；`.planning/` 与 `.superpowers/` 绝不入库。
- 任务收口 = `xcodebuild build` + `build-for-testing`（`CODE_SIGNING_ALLOWED=NO`）双 SUCCEEDED 零 Swift warning（真计数 = `grep '\.swift:[0-9]+:[0-9]+: warning:'`；`appintentsmetadataprocessor warning:` 行 = 既有项目噪音，沿 ColorPicker/PowerOCR/Awake 口径排除）。
- 全量测试命令必须含 `-only-testing:HandyBarKitTests`；安静窗口协议（settle ≥240s、不带显式短 timeout）；perf 门红 → 安静窗口 solo 重跑一次再定性（WARN-CONTAMINATED ≠ FAIL-REGRESSION）。

## Review Focus

外观类改动，无可单测面——每行的「钉法」= 门/评审/GUI 验收（设计 §7 诚实 TDD 口径，不造假测试）：

- 浅/深壁纸下三色环可读性——owner 复验 §9-2 判别；**回退 F1**（0.75pt 黑外细线）预留不预做。
- 动态色坑：色板必须 `NSColor(srgbRed:...)` 固定值，**禁** `NSColor.systemRed` 等动态色 + `.cgColor` 快照（解析坑，设计裁决）——代码评审钉死。
- 环-色 index 对应（环0 红橙 / 环1 绿 / 环2 紫）+ stagger 时序不变——代码评审 + GUI 目检。
- 白 1pt 内衬保留；黑 2.5pt 移除；inset 0.75 / cornerRadius / 几何 / 动画全不变——diff 范围评审（恰 1 文件）。
- 注释同步（类注释 / buildRings 注释涉黑白描述 → 彩虹 v1.1）——代码评审。

---

### Task 4: 彩虹色板（取代 P6 描边色；几何/动画/穿透不变）

**Files:**
- Modify: `Sources/HandyBar/MouseUtils/PointerRippleOverlayWindow.swift`（`RippleRingContainerView.buildRings()` :119–143；类注释 :57–68；`buildRings` 文档注释 :115–118）

**Interfaces:**
- Consumes: `MouseRippleGeometry.defaultRippleSize`（P1=120）——不变；`PointerRippleOverlayWindow.sideLength`（P2=160）——不变。
- Produces: `RippleRingContainerView.ringPalette: [NSColor]`（类型内部常量，presenter/session/window 公开 API 零变动——T3 接线零改动）。

**无新测试**（设计 §7：涟漪动画观感 = owner GUI 验收 §9-2，不进单测）。门 = build 双绿 + localization 复核 + 全量回归。

- [ ] **Step 1: 加色板常量 + 改 `buildRings()` 取色**

在 `RippleRingContainerView` 加（色值 = 设计 §5 裁决② v1.1 钉值，逐字）：

```swift
/// 裁决② v1.1（owner 2026-12-20 修订）：彩虹色板——光谱弧红橙/绿/紫，固定 sRGB 值
/// （中深饱和度 = 深浅壁纸皆可读；禁动态色 .cgColor 解析坑，controller 裁决）。
/// 不变量：ringPalette.count == ringCount（buildRings 按 index 取色）。
static let ringPalette: [NSColor] = [
    NSColor(srgbRed: 1.000, green: 0.271, blue: 0.227, alpha: 1.0),  // #FF453A 红橙
    NSColor(srgbRed: 0.204, green: 0.780, blue: 0.349, alpha: 1.0),  // #34C759 绿
    NSColor(srgbRed: 0.686, green: 0.322, blue: 0.871, alpha: 1.0),  // #AF52DE 紫
]
```

`buildRings()` 改动恰两处（其余逐字不动）：
1. 循环 `for _ in 0..<Self.ringCount` → `for index in 0..<Self.ringCount`；
2. `ring.layer?.borderColor = NSColor.black.cgColor` → `ring.layer?.borderColor = Self.ringPalette[index].cgColor`。

**不变**：内衬子层白 1pt border（:135 `NSColor.white` 保留）、inset 0.75pt（:133–134）、cornerRadius（:127/:137）、frame/margin（:121/:129）、模型 opacity 0（:128）、`startAnimation()` 全体。

- [ ] **Step 2: 注释同步**

- 类注释（:57–68）：「每环按 P6 = 黑 2.5pt 描边容器 + 白 1pt 内衬子层」→「每环 = 彩虹色板描边容器（裁决② v1.1：#FF453A/#34C759/#AF52DE 按环 index）+ 白 1pt 内衬子层（黑外描边已移除）」；「描边随 scale 视觉收窄（P6 钉值…）」句保留但 P6 引用改为「P6 几何钉值（inset 0.75/同 cornerRadius）不变，描边色见裁决② v1.1」。
- `buildRings` 文档注释（:115–118）：「P6 双描边：黑 2.5pt 底 + 白 1pt 面」→「彩虹色板描边（裁决② v1.1）+ 白 1pt 内衬（P6 内衬几何不变）」。
- 涉「黑」的其他注释行 grep 复核（`grep -n '黑' Sources/HandyBar/MouseUtils/PointerRippleOverlayWindow.swift`），逐处判是否需同步。

- [ ] **Step 3: build 双绿**

Run: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar build CODE_SIGNING_ALLOWED=NO` 及 `build-for-testing` 同参数。
Expected: 双 `** BUILD SUCCEEDED **`；`grep '\.swift:[0-9]+:[0-9]+: warning:'` 零行（appintents 噪音行除外）。

- [ ] **Step 4: localization 门复核（零改动预期）**

Run: `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings`
Expected: `OK: 182`（本任务不触 xcstrings；若 git diff 显示 xcstrings 有变动 = 异常，须还原）。

- [ ] **Step 5: 全量回归（安静窗口协议）**

Run: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO`（后台，不带显式短 timeout；settle ≥240s 后启动，启动后零产出）。
Expected: **284 executed / 1 skipped / 0 failures**（颜色不进单测——纯回归）。perf 门红 → 安静窗口 solo 重跑 perf 套件一次再定性（T1/T3 留档协议）。

- [ ] **Step 6: Commit**

```bash
git add Sources/HandyBar/MouseUtils/PointerRippleOverlayWindow.swift
git commit -F - <<'EOF'
feat(mouse-utils): 彩虹色系——三环各一色相+黑外描边移除（裁决② v1.1）

- buildRings 按环 index 取色板（#FF453A 红橙 / #34C759 绿 / #AF52DE 紫，
  固定 sRGB 值）；黑 2.5pt 外描边移除（owner GUI 验收反馈：过黑）。
- 白 1pt 内衬保留（深底高光）；几何/inset/cornerRadius/动画时序/穿透全不变。
- 类注释 + buildRings 注释同步（P6 描边色由裁决② v1.1 取代）。
- 门：build 双绿零 Swift warning；localization OK: 182 零改动；
  全量 284/1S/0F 回归。
EOF
```

**任务后（controller/owner 动作，非实施者）：** owner 复验设计 §9-2（彩虹目检 + 当前壁纸可读性判别；F1 回退候选）。