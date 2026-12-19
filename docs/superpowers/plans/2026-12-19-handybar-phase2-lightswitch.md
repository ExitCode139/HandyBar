# HandyBar Phase 2 · 地基⑨ LightSwitch 实施计划

> 上游：设计 `docs/superpowers/specs/2026-12-19-handybar-phase2-lightswitch-design.md`（owner 批准 2026-12-19）。
> 结构沿地基⑧ ImageResizer 计划；模块更小，收为 **3 任务**（T1 Kit / T2 窗口 UI / T3 接线收口）。

## Global Constraints

- Kit 层（HandyBarKit）零 AppKit/SwiftUI；`NSAppleScript`/`UserDefaults` 属 Foundation 框架，合规（先例：IOPMAwakeEngine 用 IOKit）。
- 模块互不依赖；macOS 15.0；无新 SPM 依赖。
- A1 诚实：读不到 → nil 如实呈现；写失败 → 抛错 + 控制器置 error，绝不伪造成功。
- 本地化门：`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` 必须 `OK: N`。
- commit 惯例 `feat(lightswitch): 中文描述`（heredoc `git commit -F -`）。
- 全量套件命令必须带 `-only-testing:HandyBarKitTests`（漏带会误含 UI runner 引导崩溃 → 假 TEST FAILED，2026-12-18 先例）；安静窗口协议（settle ≥240s + 零主代理产出）。
- xcstrings 纯追加纪律：只加新键 + 一处既有键值修订（§0.2 钉值 N1），键序字母落位；提取器噪音（stale 误标/键序重排）语义判读后照例还原。

## Review Focus（spec 隐含、最可能咬人 → 钉到所属任务的测试）

1. 引擎读取映射三态（Dark/nil+auto 开关 → .dark/.light/.auto）→ T1 测试 10–12。
2. nil 读取诚实（引擎读不到 → currentMode nil，不伪造、不报错）→ T1 测试 4。
3. 写失败错误传播（-1743 → .tccDenied；其余 → .appleScriptFailed）→ T1 脚本/错误测试。
4. 写路径脚本文本与 defaults 键名钉值 → T1 纯函数测试。
5. flip 测试正确性（planned 清零 + light-switch available 双钉）→ T3。

## 0. 全局钉值

### 0.1 已核实的先例事实（2026-12-19 主代理核实，builder 不必重查）

- `BuiltInModules.LightSwitchModule` 已存在：id `light-switch`，titleKey `module.light-switch.title`，category `.utilities`，roadmapPhase 2，availability **`.planned`**（BuiltInModules.swift:67–73）。
- `ModuleRegistryTests.test_planned_modules_marked` 遍历 `["light-switch"]` 断言 `.planned`（ModuleRegistryTests.swift:29–32）——T3 flip 对象。
- 面板路由字典 `moduleWindowRouting`（HandyBarPanelView.swift:86–93，6 条）；planned 行走 `plannedGroups` 渲染灰色 + `Phase N` 尾标。
- `HandyBarApp`：6 个 Window scene（upscaler/awake/color-picker/power-ocr/power-rename/image-resizer，:99–154）；`@StateObject` 控制器 :12–25；launch 钩子模式 `HANDBAR_OPEN_IMAGERESIZER`（:239–243，含头部注释 :184–194 同步义务）。
- `project.yml`：`GENERATE_INFOPLIST_FILE: YES` + `INFOPLIST_KEY_LSUIElement: YES`（:12/:31）——`INFOPLIST_KEY_*` 先例在案；CI 三个 job 均 `xcodegen generate`。
- `AwakeController` 先例：`@MainActor public final class ... ObservableObject`，`@Published public private(set)`，init 注入引擎（AwakeController.swift:23+）。
- `AwakeWindowView` 先例：`@EnvironmentObject` 控制器、pickerSelection 本地枚举 + sync 回来、`minWidth: 320` 量级小窗。
- xcstrings 现 **145 键**；`module.light-switch.title` 已存在：en "Light Switch" / zh-Hans "快捷开关"（extractionState stale = 已知噪音签名）。
- 基线套件：**219 executed / 1 skipped / 0 failures**。
- System Events `dark mode` 属性可读可写（AppleScript）；**无 auto 属性**（2026-12-19 核实）。
- 本机当前外观：Dark（`defaults read -g AppleInterfaceStyle` → "Dark"）。

### 0.2 本计划钉死的值

- **N1 · 命名统一**：`module.light-switch.title` zh-Hans 值 `快捷开关` → **`深浅色切换`**（en "Light Switch" 不变）；新键 `window.light-switch.title` 同值对（深浅色切换 / Light Switch）。理由：窗口内是深/浅/自动三态，「快捷开关」过泛；设计 §9 验收文案用「深浅色切换」。owner 验收时可改。
- **N2 · 控制器语义**：`selectedMode` 初值 `.dark`（owner 拍板默认「深色」= 仅 UI 默认选中，**不代用户写入**）；`currentMode` 来自引擎读取（`refresh()` 于窗口 onAppear + 每次 setMode 成功后回读）；`lastError` 成功即清。
- **N3 · 引擎读取键名钉值**（UserDefaults 域）：`AppleInterfaceStyle`（值 "Dark" = 深色；键不存在 = 浅色）+ `AppleInterfaceStyleSwitchesAutomatically`（Bool，true → `.auto` 优先于基值）。
- **N4 · 写路径钉值**：深/浅 = `NSAppleScript`，脚本 `tell application "System Events" to tell appearance preferences to set dark mode to <true|false>`；自动 = defaults 写入 N3 两键（值以 spike 裁决为准，§Task 1 S1）。
- **N5 · 错误钉值**：NSAppleScript 错误码 **-1743**（errAEEventNotPermitted）→ `.tccDenied`；其余 → `.appleScriptFailed(String)`（携带 `errorMessage` 描述）。
- **N6 · 可测性注入**：`SystemAppearanceEngine(defaults: UserDefaults = .standard)`——测试注入 `UserDefaults(suiteName:)` 隔离域，不碰真实域。**勘误（T1 评审 2026-12-19）**：suite 读取会 fall-through 至 NSGlobalDomain，「两键皆缺」无法在隔离域构造——T1 测试 9/10 以影子值钉同一引擎分支（覆盖等价，确定性成立）；后续任务勿再依赖「真缺省」构造。
- **N7 · 测试数预期**：T1 后 **232** executed（219+13）；T3 后 **233**（flip −1 +2）；全绿预期 **233 executed / 1 skipped / 0 failures**。
- **N8 · scene/钩子/路由钉值**：window id `light-switch`；钩子 `HANDBAR_OPEN_LIGHTSWITCH`；路由 `"light-switch": "light-switch"`；scene 尺寸 `.defaultSize(width: 320, height: 200)`（小窗，沿 awake 量级）。

### 0.3 本地化键清单（**9 键定稿，145 → 154**；J1 两态分支经 T2 评审期裁决追加 `lightswitch.mode.auto`——写路径回退不豁免显示路径诚实，A1）

| key | en | zh-Hans |
|---|---|---|
| `window.light-switch.title` | Light Switch | 深浅色切换 |
| `lightswitch.mode.dark` | Dark | 深色 |
| `lightswitch.mode.light` | Light | 浅色 |
| `lightswitch.mode.auto` | Auto | 自动（仅状态行显示用；picker 不渲染） |
| `lightswitch.status.current.format` | Current: %@ | 当前：%1$@ |
| `lightswitch.status.unknown` | Unknown | 未知 |
| `lightswitch.error.apply` | Couldn't change the appearance. Try again. | 无法切换外观，请重试。 |
| `lightswitch.error.tcc` | HandyBar needs permission to control System Events. | HandyBar 需要「控制 System Events」的授权。 |
| `lightswitch.hint.tcc` | Enable it in System Settings → Privacy & Security → Automation. | 请到 系统设置 → 隐私与安全性 → 自动化 中开启。 |

另（不计 xcstrings 门）：`INFOPLIST_KEY_NSAppleEventsUsageDescription`（project.yml，en 本体）+ zh-Hans 本地化机制（T3 spike，回退 = en-only 记 known-limitation）：
`HandyBar switches your macOS appearance (dark/light/auto) by controlling System Events.`

## Task 1 · Kit：引擎 + 控制器 + 单测（含 R1 spike）

**文件**：新建 `Sources/HandyBarKit/LightSwitch/`（4 文件）+ `Tests/HandyBarKitTests/LightSwitchControllerTests.swift` + `Tests/HandyBarKitTests/SystemAppearanceEngineTests.swift`。

### Step 0 · R1 spike（先于代码，裁决 N4 自动态写路径）

在**本机**执行（先记录原值，结束后**精确还原**）：

1. `defaults read -g AppleInterfaceStyle` / `defaults read -g AppleInterfaceStyleSwitchesAutomatically`（记录；后者可能 absent）。
2. 变体 A：`defaults write -g AppleInterfaceStyleSwitchesAutomatically -bool true` → 观察 ≤10s 内系统外观是否进入自动（菜单/面板变化、或 `defaults read -g AppleInterfaceStyle` 行为变化）。**不重启、不重登录**。
3. 若 A 不生效，变体 B：补 `defaults write -g AppleInterfaceStyle Dark`（auto 开启时的基值）→ 再观察。
4. 还原第 1 步原值。
5. **裁决**：A 或 B 任一即时生效 → 三态保留（引擎按生效变体实现）；都不生效 → **J1 回退**：v1 收两态（深/浅），`AppearanceMode.auto` 保留在枚举但 UI 不渲染（T2/T3 按两态），known-limitation 记「自动态经 defaults 写入不即时生效，留待后续」。

spike 结论写入报告（生效变体 + 观察证据 + 还原确认）。

### Step 1 · 协议 + 枚举 + 错误（RED 前置：先写测试文件）

```swift
public enum AppearanceMode: Hashable, Sendable { case dark, light, auto }

public enum LightSwitchError: Error, Equatable {
    case appleScriptFailed(String)   // errorMessage = NSAppleScript 描述
    case tccDenied                   // -1743
}

public protocol LightSwitchEngine {
    var currentMode: AppearanceMode? { get }      // nil = 读不到（诚实）
    func setMode(_ mode: AppearanceMode) throws    // 失败抛错（A1）
}
```

Sendable 注记沿 `AwakeEngine` 先例（协议不标 Sendable，值类型自标）。

### Step 2 · 真实引擎 `SystemAppearanceEngine`

- 读：N3 键映射（auto=true → `.auto`；否则 AppleInterfaceStyle=="Dark" → `.dark`；否则 → `.light`）。
- 写 `.dark`/`.light`：N4 脚本，`NSAppleScript.executeAndReturnError`；-1743 → `.tccDenied`，其余 → `.appleScriptFailed(errorMessage)`。
- 写 `.auto`：按 spike 裁决的生效变体实现（N4）；J1 分支下 `setMode(.auto)` 抛 `LightSwitchError.appleScriptFailed("auto mode unavailable")`（防御，UI 不会调到）。
- 纯函数可测面：`static func darkModeScript(_ enabled: Bool) -> String`（脚本文本）+ auto 写入键值对（若 spike 走 defaults）。

### Step 3 · `MockLightSwitchEngine`（测试用）

可变 `mode: AppearanceMode?` + `setMode` 记录调用；支持注入 `throws` 失败（测试 6/7 用）。

### Step 4 · `LightSwitchController`（@MainActor，沿 AwakeController 形态）

```swift
@Published public private(set) var currentMode: AppearanceMode?   // 初值 nil（未读）
@Published public private(set) var selectedMode: AppearanceMode   // 初值 .dark（N2）
@Published public private(set) var lastError: LightSwitchError?
public func refresh()            // currentMode = engine.currentMode（nil 如实）
public func setMode(_ mode: AppearanceMode)  // selectedMode = mode; engine.setMode 成功 → lastError=nil + refresh()；抛错 → lastError = 映射（A1）
```

### Step 5 · 测试（13 条，钉值如下）

`LightSwitchControllerTests`（Mock 驱动，8 条）：
1. `test_initial_selected_mode_is_dark`（N2）
2. `test_initial_current_mode_is_nil`（未读不伪造）
3. `test_refresh_maps_dark` / 4. `test_refresh_maps_auto`（Mock 报 `.auto`）
5. `test_refresh_nil_is_honest`（Mock 报 nil → currentMode nil、lastError nil）
6. `test_set_mode_success_refreshes_and_clears_error`（先注入失败置 error，成功后 error 清空 + currentMode 回读更新）
7. `test_set_mode_failure_sets_error_and_keeps_mode`（currentMode 不变；selectedMode 已更新 = UI 意图记录）
8. `test_set_mode_passes_selected_mode_to_engine`（Mock 收到的参数钉值）

`SystemAppearanceEngineTests`（注入隔离 suite，5 条）：
9. `test_read_mode_dark`（suite 写 AppleInterfaceStyle="Dark"，auto 缺省 → `.dark`）
10. `test_read_mode_light`（两键皆缺 → `.light`）
11. `test_read_mode_auto`（auto=true → `.auto`，即使 AppleInterfaceStyle 存在）
12. `test_dark_mode_script_text`（脚本含 `tell application "System Events"` + `set dark mode to true` / `false` 两分支）
13. `test_tcc_error_code_mapping`（错误码 -1743 构造路径 → `.tccDenied`；若映射逻辑在引擎内不可单测，则钉纯函数化，builder 裁决并报告）

**门**：`xcodebuild build-for-testing` SUCCEEDED + 定向 `xcodebuild test -only-testing:HandyBarKitTests/LightSwitchControllerTests -only-testing:HandyBarKitTests/SystemAppearanceEngineTests` 全绿 + 全量 KitTests 无回归（预期 232/1S/0F——安静协议，或至少定向 + 定向套件外抽验）。
**Commit**：`feat(lightswitch): Kit 层——引擎协议/真实引擎/Mock/控制器 + 13 条单测`

## Task 2 · App：LightSwitchWindowView

**文件**：新建 `Sources/HandyBar/LightSwitch/LightSwitchWindowView.swift`（1 文件）。

- 形态沿 `AwakeWindowView`：`@EnvironmentObject lightSwitch: LightSwitchController`。
- **三态**（spike 三态分支）：`Picker(selection:)` segmented（深色/浅色/自动，键 `lightswitch.mode.*`）；**J1 两态分支**：只渲染深/浅两项（controller 裁决随 dispatch 下发）。
- picker 绑 `selectedMode`；变更即 `setMode`（无确认——切换本身即反馈，与系统设置一致）。
- 状态行（底部次要色小字）：`lightswitch.status.current.format` + 当前模式名（`currentMode` nil → `lightswitch.status.unknown`）。
- 错误区：`lastError` 非 nil → `.tccDenied` 显 `lightswitch.error.tcc` + `lightswitch.hint.tcc`；其余显 `lightswitch.error.apply`（A1，不伪造）。
- `.onAppear { lightSwitch.refresh() }`；容器 `.frame(minWidth: 320)` 量级（N8 由 scene defaultSize 承担）。
- **无自动化测试**（SwiftUI 不可钉，沿面板/冒烟先例）；门 = `xcodebuild build` SUCCEEDED 零 warning + localization 门（此任务无新键，应仍 OK: 145——若 T3 先行则按当时数）。
- **Commit**：`feat(lightswitch): 专属窗口 UI（三态/两态按 spike 裁决）`

## Task 3 · 接线收口（flip + scene + 路由 + 钩子 + 本地化 + 冒烟 + Info.plist）

**文件**（7 处，沿 ImageResizer T5 先例）：

1. `HandyBarApp.swift`：`@StateObject private var lightSwitch = LightSwitchController(engine: SystemAppearanceEngine())`；Window scene id `light-switch`（N8 尺寸）；`MenuBarLabelView` 钩子 `HANDBAR_OPEN_LIGHTSWITCH`（含 logger 行 + 头部注释同步 :184–194）。
2. `HandyBarPanelView.swift`：`moduleWindowRouting` +1 `"light-switch": "light-switch"`。
3. `BuiltInModules.swift`：`LightSwitchModule.availability` → `.available`。
4. `ModuleRegistryTests.swift`（TDD flip，先 RED）：删 `test_planned_modules_marked`，新增 `test_lightswitch_is_available_phase2`（available + phase 2 双断言）+ `test_no_planned_modules_remain`（BuiltInModules.all 全部 available——钉 Phase 2 收官态）。
5. `Localizable.xcstrings`：§0.3 键表纯追加（9 键定稿 → 门 154，见 §0.3 裁决记录）+ N1 值修订（module.light-switch.title zh）；键序字母落位；往返字节级核验。
6. `project.yml`：`INFOPLIST_KEY_NSAppleEventsUsageDescription`（HandyBar target settings）。
7. `SmokeUITests.swift`：+1 冒烟 `HANDBAR_OPEN_LIGHTSWITCH`（只写不跑，沿先例）。

**Info.plist zh-Hans spike**：构建后检查 .app bundle 是否含 `zh-Hans.lproj/InfoPlist.strings`——XcodeGen 对 sources 内 `.lproj` 目录的处理需实证；不过 → 回退 en-only + known-limitation（记 §7 候选）。

> 勘误（收口 2026-12-19，终审 Minor 4）：T3 实际改动 9 文件——除上述 7 处清单外，另含 `LightSwitchWindowView.swift`（modeName(.auto) 显示键跟进，ledger 裁决授权）与 `Sources/HandyBar/zh-Hans.lproj/InfoPlist.strings`（spike 产物，机制实证通过）。

**门（全绿才收）**：
- `xcodebuild build` + `build-for-testing` SUCCEEDED 零 warning
- `python3 scripts/check_localization.py ...` → **`OK: 154`**（9 键定稿，J1 裁决含 mode.auto 显示键）
- xcstrings 往返零漂移（除 N1 一处值修订）
- 全量 KitTests 安静协议 → **233 executed / 1 skipped / 0 failures**（N7）
- 脚本单测无涉及（无脚本改动）

**Commit**：`feat(lightswitch): 接线收口——flip/scene/路由/钩子/本地化/冒烟/Info.plist`

## 执行顺序与依赖

T1 →（controller 读 T1 报告裁决三态/J1，随 dispatch 下发）→ T2 → T3 → 全分支终审。
T2/T3 不并行（同 App target）。

## 风险与已知坑

- **R1 spike 不确定**（defaults 自动态）：已定 J1 回退路径，不阻塞。
- **TCC 首次弹框**：owner 验收项（设计 §9 第 4 条）；被拒路径 = UI 引导文案，不伪造。
- **Info.plist 本地化机制**：XcodeGen `.lproj` 处理未实证 → T3 spike + en-only 回退。
- **perf 门**：全量跑须安静窗口协议（settle ≥240s + 前台低产出 + **不带显式 timeout**——600s 显式 timeout 会 SIGTERM，PowerOCR 先例）。
- **xcstrings 提取器噪音**：owner Xcode 会话可能触发 stale 误标/键序重排 → 语义判读后照例还原。
- **`NSAppleScript` 执行线程**：控制器 @MainActor 下同步执行可接受（毫秒级）；不做异步化（YAGNI）。