# HandyBar Phase 2 · LightSwitch（深浅色切换）设计

> 上游决策：roadmap「A 级模块逐个上线」（主设计文档 §5.2 Phase 2 表：awake → ColorPicker → PowerOCR → PowerRename → ImageResizer → **LightSwitch** → Hosts；④–⑧ 已按此表落地，本文 = ⑨）。
> 可行性评估分级（§3.2）：**A 级，<1 周，NSApp.effectiveAppearance / AppleScript，纯用户态公开 API**。
> 状态：**owner 已批准**（2026-12-19；交互形态方案 A + 默认「深色」口头拍板同日）。实施计划：`docs/superpowers/plans/2026-12-19-handybar-phase2-lightswitch.md`。

## 1. 意图与为什么

LightSwitch 是路线图 Phase 2 表的第六个 A 级模块（macOS 等价物：PowerToys LightSwitch /
系统「设置 → 外观」的快捷切换）。HandyBar 定位（沿可行性评估 §3.3）：**把深浅色切换收进
统一菜单栏工具箱**，一键在深色/浅色（/自动）间切换，不与系统设置面板竞争——系统设置
能做同样的事，但要点三层；菜单栏一次点击直达。

完成后：面板里唯一的 planned 行（LightSwitch，Phase 2 标签）翻为 available，Phase 2 表
7 模块中 6 个落地（仅剩 Hosts）。

## 2. Owner 决策记录

- **交互形态 = 方案 A**（brainstorming 会话 2026-12-19）：面板行 → 专属小窗口，
  三态 segmented（深色/浅色/自动）+ 状态行。与保持唤醒/取色等「面板行 → 专属窗口」
  既有模式一致；方案 B（面板行直接切换）因行为不一致 + 放不下「自动」被否。
- **默认段 = 「深色」**：首次打开窗口（或引擎读不到状态时）UI 选中深色。
  注意：这是 **UI 默认选中**，不是「自动替用户写入深色」——绝不伪造用户意图。

## 3. 目标 / 非目标

**目标**
- G1：面板「深浅色切换」行 planned → available，点击打开专属窗口。
- G2：三态切换：深色 / 浅色 / 自动（自动 = macOS 原生「自动外观」，跟随日落）。
- G3：状态诚实（A1）：窗口实时显示系统当前外观；切换失败如实报错，绝不伪造成功。
- G4：本地化中英双语，门 `OK: N`（145 + 新增键）全绿。

**非目标**
- N1：定时切换（如「22:00 自动深色」）——「自动」态已覆盖日落场景。
- N2：按 app 覆盖外观（macOS 无公开 per-app API）。
- N3：菜单栏图标随外观变化（留后续迭代候选，§6）。
- N4：Hosts 模块（独立一轮，不在本文）。

## 4. 约束

- Kit 层零 AppKit/SwiftUI（§5.2 纪律）：读取走 `UserDefaults`（Foundation）；
  写入走 `NSAppleScript`（Foundation 框架，合规——与 IOPMAwakeEngine 用 IOKit 同构）。
- 模块互不依赖；macOS 15.0；commit 惯例 `feat(lightswitch): 中文描述`。
- **TCC 新 surface**：NSAppleScript 控制 System Events 首次执行弹系统授权框
  （「HandyBar 想要控制 System Events」）。需在 `project.yml` 增
  `INFOPLIST_KEY_NSAppleEventsUsageDescription`（XcodeGen 生成 Info.plist，
  LSUIElement 先例在案）+ 该文案的中英双语（Info.plist 本地化惯例：en 为本体，
  zh-Hans 走 `.lproj`——具体机制 plan 阶段定，先例核实点）。
- 本地化门 `scripts/check_localization.py` 必须保持全绿。

## 5. 方案（已定）

**A · 面板行 → 专属窗口（owner 拍板）**：见 §2。
**B · 面板行直接切换（否）**：面板所有其他行都是「打开某物」，直接切换行为不一致；
放不下「自动」三态；将来扩展（定时切换等）没地方长。

## 6. 架构

### Kit 层（HandyBarKit/LightSwitch/）

```
LightSwitchEngine.swift    协议 + AppearanceMode 枚举 + 错误枚举
SystemAppearanceEngine.swift  真实实现
MockLightSwitchEngine.swift   测试实现
LightSwitchController.swift   状态机（@MainActor，沿 AwakeController 先例）
```

- **`AppearanceMode`**：`.dark` / `.light` / `.auto`（Hashable, Sendable）。
- **`LightSwitchEngine` 协议**：
  - `var currentMode: AppearanceMode? { get }`——读系统当前外观；nil = 读不到（诚实）。
  - `func setMode(_ mode: AppearanceMode) throws`——切换；失败抛错（A1）。
- **`SystemAppearanceEngine` 实现要点**：
  - **读**（纯 Foundation）：`AppleInterfaceStyle`（"Dark" / nil=浅色）+
    `AppleInterfaceStyleSwitchesAutomatically`（true → `.auto`）经 `UserDefaults.standard`。
  - **写深色/浅色**：`NSAppleScript` →
    `tell application "System Events" to tell appearance preferences to set dark mode to <bool>`
    （System Events 公开属性，唯一文档化公开写路径）。
  - **写自动**：System Events 无 auto 属性（2026-12-19 核实）→ 走 defaults 域
    （`AppleInterfaceStyleSwitchesAutomatically` + `AppleInterfaceStyle` 基值）。
    **R1 实证项**：defaults 路径是否即时生效不保证（cfprefsd 通知行为未 100% 确定，
    A1 诚实披露）——plan 含判别 spike；失败回退 = **J1：v1 收两态（深/浅），
    「自动」移出 UI 记 known-limitation**，或 owner 裁决接受「下次登录生效」语义。
  - **错误**：`LightSwitchError.appleScriptFailed(String)` / `.tccDenied`
    （-1743 错误码识别 = 授权被拒，UI 引导去 系统设置 → 隐私与安全性 → 自动化）。
- **`LightSwitchController`**：`currentMode`（引擎读，窗口 onAppear 刷新）+
  `setMode`（写 + 回读确认；失败置 error 状态，UI 如实呈现）。

### App 层（Sources/HandyBar/LightSwitch/）

- **`LightSwitchWindowView`**（沿 AwakeWindowView 结构）：
  - 三态 segmented control（深色/浅色/自动），选中绑控制器；
  - 状态行（底部次要色小字）：当前外观 + 错误信息（A1）；
  - TCC 被拒时显示引导文案（去系统设置授权）。
  - 尺寸沿 awake 先例 `minWidth: 320` 量级（小窗）。
- **接线**（沿 ImageResizer/PowerRename T5 先例，4 处）：
  1. `HandyBarApp`：`@StateObject lightSwitch` + window scene（id: "light-switch"）；
  2. `PanelView` 路由 +1（light-switch 行 → openWindow）；
  3. `MenuBarLabelView.onAppear` 钩子 `HANDBAR_OPEN_LIGHTSWITCH` + 头部注释同步；
  4. `BuiltInModules`：LightSwitchModule `availability` → `.available`（TDD flip：
     ModuleRegistryTests 先 RED）。

### 本地化（估算 ~10 键，145 → ~155）

`window.light-switch.title` / `lightswitch.mode.dark` / `lightswitch.mode.light` /
`lightswitch.mode.auto` / `lightswitch.status.current.format` / `lightswitch.error.apply` /
`lightswitch.error.tcc` / `lightswitch.hint.tcc`（引导）等——plan 阶段定稿键表。
另：`NSAppleEventsUsageDescription`（Info.plist，不计入 xcstrings 门，双语随 plan 定）。

## 7. 测试策略

- **TDD flip**：ModuleRegistryTests `light-switch` available 测试先 RED → flip → GREEN。
- **Kit 单测**（Mock 驱动，KitTests）：控制器状态机（当前模式读取映射三态 / setMode
  成功回读 / 失败置 error / nil 读取诚实）；引擎 defaults 键映射（用隔离 UserDefaults
  suite，不碰真实域）。
- **不可自动化面（诚实 TDD 说明，沿面板/冒烟先例）**：System Events AppleScript 真实
  执行 + TCC 弹框 + defaults 自动态生效 = owner Xcode 实证（R1）。

## 8. 已知限制（定稿 · 终审 2026-12-19）

- L1：「自动」态不可经 UI 设置（J1 定案）：R1 spike 三通道零反应证实 defaults
  写入不即时生效，picker 仅渲染深色/浅色；`setMode(.auto)` 为防御分支（抛错）。
  显示路径不豁免诚实（A1）：系统若处于自动外观，状态行回读并显示「自动」
  （键 `lightswitch.mode.auto`）。
- L2：TCC 授权被拒后恢复路径 = 引导去系统设置（无应用内直接重试；错误文案
  `lightswitch.hint.tcc` 如实指引）。
- L3：NSAppleScript 在 @MainActor 同步执行，首次 TCC 弹框期间主线程阻塞至用户
  响应或 AE 超时（系统弹框前台可交互，超时后如实报错，无挂死）；异步化留后续
  迭代候选。
- L4（已裁决 · owner 2026-12-19）：usage description 文案收窄为 "(dark/light)"——
  授权框如实描述 v1 写能力（J1 无 auto；读路径可显 auto 见 L1）。原文含 auto，
  en/zh 本体已同步收窄（收口 commit）。

## 9. Owner GUI 验收清单（合并前，沿先例）

1. 面板「深浅色切换」行已无 Phase 2 标签、可点 → 窗口打开（双语标题）。
2. 切「浅色」→ 系统立即变浅色；切「深色」→ 立即变深色；菜单/面板外观随动。
3. picker 仅「深色/浅色」两项（J1 定案：R1 不过，自动不可经 UI 设置；系统若处
   自动外观，状态行显「自动」）。
4. 首次切换弹 TCC 授权框（取消 → 窗口显示引导文案，不伪造成功；zh 界面下弹框
   文案应显中文——运行时实证项）。
5. 窗口状态行实时反映当前外观（手动在系统设置改外观后，重开窗口显示一致）。
6. 中文界面全键覆盖（切 zh-Hans 过一遍）；英文界面核对。

## 10. 留给 builder 的

- R1 spike：defaults 自动态即时生效判别（plan 内含）。
- Info.plist 中文 usage description 机制核实（`.lproj` 目录 vs 其他）。
- TCC 拒绝错误码（-1743）识别的实测确认。