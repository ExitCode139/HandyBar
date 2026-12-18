# 图片模块命名重定位 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 ImageResizer 中文显示名从 `图片缩放` 改为 `图片缩小`，消除与 Upscaler（图片放大器）的「第一眼重叠」。

**Architecture:** 纯本地化值改名 + 冒烟断言同步。零代码逻辑、零新增键、零 Kit 层改动。并入当前 `phase2-imageresizer` 分支（方案一），其后定向 re-review。

**Tech Stack:** Swift String Catalogs (xcstrings) · XCTest（UI 冒烟，只写）· `scripts/check_localization.py` 门

**Spec:** `docs/superpowers/specs/2026-12-18-handybar-image-naming-repositioning-design.md`

## Global Constraints

- macOS 15.0；本任务零 Kit 层改动（Kit 零 AppKit/SwiftUI 纪律不受触）。
- 中英双语，`scripts/check_localization.py` 守护——**键数 145 不变**（仅值改，不增删键）。
- commit 约定：`feat(imageresizer): 中文描述`（heredoc `git commit -F -`）。
- xcstrings 提取器噪音三形态（键序/stale 误标/comment 回写）每次 build 可能复现：**commit 前语义 diff（剥离 extractionState/comment）确认仅 2 处值改；若现噪音 → 还原噪音、只留值改**（惯例，不修提取器）。
- 模块 ID `image-resizer`、英文名 `Image Resizer`、Upscaler 名一律不动。

## Review Focus

（spec 暗示、无任务测试直接覆盖、最可能咬人的失败模式——各路由到拥有它的验证步骤：）
- **只改了一个键**：模块行与窗口标题必须同步为 `图片缩小` → Step 4 grep 计数钉死（`图片缩放` == 0；`图片缩小` == 恰 3 处：2 xcstrings + 1 冒烟）。
- **冒烟断言漏改**：窗口标题 predicate 必须同步 → Step 4 同一 grep + Step 5 编译验证。
- **本地化门破**：键数必须仍 145 → Step 3 `check_localization.py` 输出 `OK: 145`。
- **提取器噪音混入 commit**：xcstrings diff 必须纯值改 → Step 6 语义 diff。

---

### Task 1: 命名重定位——图片缩放 → 图片缩小

**Files:**
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（2 处 zh 值：`module.image-resizer.title` ~L1000、`window.image-resizer.title` ~L2530）
- Modify: `UITests/HandyBarUITests/SmokeUITests.swift:240`（窗口标题断言）

**Interfaces:**
- Consumes: 无（纯值改动）。
- Produces: 显示名 `图片缩小`（面板模块行 + 窗口标题）；无代码接口变化。

**诚实 TDD 说明**：本任务是纯本地化值改名，**无可运行的单元测试钉字符串值**（钉值会让未来改名变难，YAGNI）；冒烟断言只写（UI runner 环境阻塞）。故验证 = 本地化门 + 编译 + grep 计数 + 语义 diff + owner GUI 目视复核，而非 RED/GREEN TDD。

- [ ] **Step 1: 改 xcstrings 两处 zh 值**

`Sources/HandyBar/Resources/Localizable.xcstrings`：用 edit `replaceAll` 把 `"value" : "图片缩放"` → `"value" : "图片缩小"`（恰命中 2 处 = `module.image-resizer.title` + `window.image-resizer.title`）。**不动** en 值（`Image Resizer`）、`extractionState`、`comment`、键序。

- [ ] **Step 2: 改冒烟断言**

`UITests/HandyBarUITests/SmokeUITests.swift:240`：`title == '图片缩放'` → `title == '图片缩小'`（en `'Image Resizer'` 不变）。仅改 NSPredicate 内 zh 字面量。

- [ ] **Step 3: 跑本地化门**

Run: `python3 scripts/check_localization.py`
Expected: `OK: 145 key(s), all have en, zh-Hans`（键数不变 = 值改未增删键）

- [ ] **Step 4: grep 计数验证**

Run: `grep -rn '图片缩放' Sources UITests; echo '---'; grep -rn '图片缩小' Sources UITests`
Expected: 第一条**空**（旧名 0 命中）；第二条**恰 3 行**（xcstrings ×2 + SmokeUITests ×1）。

- [ ] **Step 5: 编译验证（含 UITests target）**

Run: `xcodebuild build-for-testing -scheme HandyBar -destination 'platform=macOS' -quiet`
Expected: `** BUILD SUCCEEDED **`（xcstrings JSON 合法 + 冒烟断言字符串字面量编译通过）。**注意**：build 可能触发提取器重写 xcstrings（噪音三形态）——下一步清理。

- [ ] **Step 6: 语义 diff 噪音检查 + 清理**

`git diff Sources/HandyBar/Resources/Localizable.xcstrings`，语义比对（剥离 `extractionState`/`comment`/键序）→ 确认**仅 2 处 zh 值改动**。若 build 引入键序重排/stale 误标/comment 回写 → **还原这些噪音，只保留 2 处值改**（惯例：不修提取器）。清理后复跑 Step 3 门确认仍 `OK: 145`。

- [ ] **Step 7: Commit**

```bash
git add Sources/HandyBar/Resources/Localizable.xcstrings UITests/HandyBarUITests/SmokeUITests.swift
git commit -F - << 'EOF'
feat(imageresizer): 命名重定位——图片缩放 → 图片缩小

消除与 Upscaler（图片放大器）的第一眼重叠：模块只缩小不放大
（ImageResizer 设计 G2），中文名改为方向明确的「图片缩小」。
模块行 + 窗口标题 2 键同步，冒烟断言同步。零代码逻辑、键数 145 不变。
EOF
```

---

## 执行顺序与依赖

单任务，无依赖。并入当前 `phase2-imageresizer` 分支（HEAD `f829eb7`，ImageResizer 本体已过终审），在其上追加改名 commit。

## 定向 re-review + 收口（方案一，owner 拍板 2026-12-18）

改名 commit 后派 fresh reviewer 做**定向 re-review**（仅改名 diff：2 文件 +3/−3 级），确认：零外涉（恰 2 文件）/ 键数 145 不变 / zh 值正确（`图片缩小`）/ 冒烟断言同步 / 无提取器噪音混入。通过后 → owner GUI 验收（9 项清单，第 9 项「中文界面全键覆盖」复核新名）→ 合并/push 停止点（owner 拍板）。

## 后续迭代候选（递延，见 spec §6）

B（hub 入口归并）/ C（共享窗口模式切换）记录递延，**不在本计划**，评估触发时另起 brainstorm → 设计 → 计划。