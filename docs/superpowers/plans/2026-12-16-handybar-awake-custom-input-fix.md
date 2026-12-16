# awake 自定义输入修复 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 修复 owner GUI 验收发现的 awake 自定义输入可发现性问题（加「按回车生效」提示行）并消灭输入框卡死两类变体（`showCustomInput` 派生化）。

**Architecture:** 单文件 UI 修复 + 1 个本地化键。`showCustomInput` 从独立 `@State` 改为 `pickerSelection == .custom` 的派生计算属性，使「picker 显示自定义 ⇔ 输入框可见」成为不变量；提示行为输入框下方常驻灰色小字。控制器/引擎/路由零触碰。

**Tech Stack:** Swift / SwiftUI（app target）+ xcstrings 手工键（双语门禁脚本把关）。

**Spec:** `docs/superpowers/specs/2026-12-16-handybar-awake-custom-input-fix-design.md`（owner 批准，`5757826`）

## Global Constraints

- 双语硬门：`scripts/check_localization.py` 必须输出 `OK: 84 key(s), all have en, zh-Hans`（83→84）。
- 零 Kit 改动：`Sources/HandyBarKit/` 任何文件不得出现在 diff。
- 零外涉：路由/图标/钩子/Upscale/perf/设置/注册表/UI 测试零触碰。
- xcodeproj 不入库；xcstrings 提交前必须处于「还原噪音后 + 仅新增 1 键」状态（设计 §1.4 / §3 步骤 1）。
- 分支 `phase2-awake`（HEAD `5757826`）就地实施；勿切分支、勿 push、勿合并。
- 键值逐字（设计 D-F1）：en `Press Return to apply.` / zh-Hans `按回车生效` / comment `Hint below the custom duration field: the value applies on Return.`

## Review Focus

本修复无新增单测（SwiftUI 视图状态，项目惯例 UI = owner GUI 验收；验证循环 = build + 门禁 + Kit 回归 + GUI 清单）。最可能咬人的失败模式及钉死方式：

1. **关窗重开**持自定义分钟时开窗 → 输入框必须自动展开并带出当前值（派生不变量的核心场景）→ owner GUI 清单第 ④ 项 + 评审核对 `syncPickerSelection` → `pickerSelection = .custom` → 派生可见路径。
2. **回声循环**：sync 回写 `pickerSelection = .custom` 触发 `onChange` → `handlePickerChange(.custom)` 不得调用 `selectDuration`（该分支必须为 no-op/break）→ 评审核对 + owner GUI 第 ② 项（激活中提交后倒计时正常走）。
3. **激活中提交的归一化重写**（"045"→"45" 经 sync 写回 `customMinutes`）不得造成输入抖动或二次回声 → 评审核对 sync 只在 `activeDuration` 变化时触发、同值写入 no-op。
4. **非法输入**（0/9999/abc 回车）→ 红字错误、时长不变、输入框不消失 → 既有 `commitCustom` 行为保持 + owner GUI 第 ⑤ 项。
5. **提示键双语缺失/错位** → V2 门禁脚本钉死（逐字值见 Global Constraints）。

---

### Task 1: 提示行 + 派生化修复（单提交）

**Files:**
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（先还原噪音，再插 1 键）
- Modify: `Sources/HandyBar/Awake/AwakeWindowView.swift`（唯一代码文件）

**Interfaces:**
- Consumes: 既有 `AwakeController` 公开面（`selectDuration`/`selectedDuration`/`activeDuration`，零变化）；Task 4 键族 `awake.duration.custom.*`。
- Produces: 新键 `awake.duration.custom.hint`（无代码消费方之外溢）；`AwakeWindowView` 内部私有成员（无外部消费方）。

- [ ] **Step 1: 还原 xcstrings 重提取噪音**

```bash
git checkout -- Sources/HandyBar/Resources/Localizable.xcstrings
git status --short   # xcstrings 不再出现；只允许 ?? .planning/ 与新设计文档已提交
```

- [ ] **Step 2: 插入提示键（字典序：`.error` 之后、`.placeholder` 之前）**

在 `Localizable.xcstrings` 的 `awake.duration.custom.error` 条目结束后插入（沿 Task 4 手工条目模板，Xcode 式 `" : "` 空格 + 2 空格缩进）：

```json
    "awake.duration.custom.hint" : {
      "comment" : "Hint below the custom duration field: the value applies on Return.",
      "extractionState" : "manual",
      "localizations" : {
        "en" : {
          "stringUnit" : {
            "state" : "translated",
            "value" : "Press Return to apply."
          }
        },
        "zh-Hans" : {
          "stringUnit" : {
            "state" : "translated",
            "value" : "按回车生效"
          }
        }
      }
    },
```

- [ ] **Step 3: 门禁验证键**

Run: `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings`
Expected: `OK: 84 key(s), all have en, zh-Hans`

- [ ] **Step 4: `AwakeWindowView.swift` 派生化改造（5 处编辑）**

4a. `@State private var showCustomInput = false` 及其文档注释（约 29-31 行）整体替换为：

```swift
    /// 输入框可见性 = picker 显示「自定义」⇔ 输入框可见（不变量，修复设计 D-F2）：
    /// 提交后不收起（值留存即反馈）；关窗重开经 onAppear 同步自动展开并带出当前值。
    private var showCustomInput: Bool { pickerSelection == .custom }
```

4b. `durationSection`（约 86-95 行）：TextField 之后、`if customError` 之前插入提示行：

```swift
                Text(LocalizedStringKey("awake.duration.custom.hint"))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
```

4c. `handlePickerChange`：删 `.indefinite` 分支的 `showCustomInput = false`；`.custom` 分支删 `showCustomInput = true`，改为 no-op + 注记：

```swift
        case .custom:
            // 输入框可见性由 pickerSelection 派生（D-F2），此处无需动作；
            // 重选同值场景（onChange 不触发）由派生值天然覆盖——卡死消失。
            break
```

4d. `applyPreset`：删首行 `showCustomInput = false`（派生后冗余）。

4e. `commitCustom`：删成功路径末尾 `showCustomInput = false`，文档注释更新为「……→ selectDuration + 清错误；输入框保持可见（D-F2，值留存即反馈）；否则行内红色错误，不生效」。

连带注释同步（评审面）：`syncPickerSelection` 尾注「不主动收起输入框（收起只发生在用户交互路径……）」改为「只写 pickerSelection / customMinutes；输入框可见性由 pickerSelection 派生（D-F2），同步无需管理收起」。文件头注若提及收起语义一并核对。

- [ ] **Step 5: 构建验证**

Run: `xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar CODE_SIGNING_ALLOWED=NO`
Expected: `** BUILD SUCCEEDED **`，`AwakeWindowView.swift` 零 warning/error（编译错误常见源：计算属性与赋值残留——Step 4 已删净四处赋值）。无新文件，免 xcodegen。

- [ ] **Step 6: Kit 回归定向子集（防意外，Kit 应零改动）**

Run: `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarKitTests/AwakeControllerTests -only-testing:HandyBarKitTests/IOPMAwakeEngineTests -only-testing:HandyBarKitTests/ModuleRegistryTests CODE_SIGNING_ALLOWED=NO`
Expected: 18/18 绿。

- [ ] **Step 7: git status 守卫 + 提交**

构建若触碰 xcstrings/xcodeproj → `git checkout -- <file>` 还原后重查（既知重提取噪声模式）。确认 diff 仅 2 文件后：

```bash
git add Sources/HandyBar/Resources/Localizable.xcstrings Sources/HandyBar/Awake/AwakeWindowView.swift
git commit -m "fix: awake 自定义输入提示行 + 输入框展开派生化（修卡死边角）"
```

- [ ] **Step 8: owner GUI 复验（控制器转呈，非实施者步骤）**

设计 §3 V5 六项：① 选自定义见灰色提示「按回车生效」② 输入 45 回车生效（激活中剩余行 45:00）③ 提交后输入框仍可见 ④ 关窗重开自动展开带出 45 ⑤ 非法输入红字不生效 ⑥ 提交瞬间 ViewBridge 报错是否复现（观察项记录）。

---

## 收尾（控制器职责，非本计划任务）

- 合并/push：owner 停止点（GUI 复验通过后，沿 ①②③④ 模式 fast-forward 到 main）。
- 递延项对账：T5#1（本计划修复，关闭）、N1 设计文档键数 docs pass（仍递延）、ViewBridge 噪音（观察）。

## Self-Review 记录

- 规格覆盖：D-F1（Step 2/3/4b）、D-F2（Step 4a/4c/4d/4e + 注释同步）、D-F3 顺序（Step 1-8 一一对应）、§2 非目标（Global Constraints 零 Kit/零外涉钉死）。无缺口。
- 类型一致：`showCustomInput` 派生属性与既有 `if showCustomInput` 消费点（durationSection）兼容；键名/值与 Global Constraints 逐字一致。
- 比例：计划体量与改动相称（单文件 + 1 键）；代码块均为规格钉死的逐字内容。
