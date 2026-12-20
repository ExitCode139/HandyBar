# HandyBar Phase 3 · ⑪ MouseUtils（查找鼠标）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 面板按钮 + ⌥⇧M 全局热键触发光标处三环涟漪高亮（pass-through 覆盖层，~1.4s 自动消失）。

**Architecture:** Kit 层一个纯几何函数（居中 + 边缘 clamp，可测）；App 层 SwiftUI 窗口视图 + NSPanel pass-through 涟漪窗 + presenter；接线沿 8 模块管线（注册 TDD flip / scene / 路由 / 钩子 / Carbon 热键第三实例 / xcstrings 追加 / 冒烟）。

**Tech Stack:** Swift 5 / SwiftUI / AppKit（NSPanel + CALayer 动画）/ Carbon RegisterEventHotKey（复用 HotKeyRegistrar）/ XCTest。

**Spec:** `docs/superpowers/specs/2026-12-19-handybar-phase3-mouseutils-design.md`（owner 2026-12-20 批准）

## Global Constraints

- macOS 15.0 起步；无签名（`CODE_SIGNING_ALLOWED=NO`）；**零新权限**——无 TCC、无 Info.plist usage description、无 entitlements、**无 project.yml 改动**。
- Kit 层（`Sources/HandyBarKit/`）零 AppKit/SwiftUI——CoreGraphics 类型（CGRect/CGPoint）合规（ImageResizer Kit import CoreGraphics/ImageIO 先例）。
- 双语 en + zh-Hans；本地化门：`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` 必须 `OK: N`（注意：脚本**必须带路径参数**）。
- 全量测试命令必须含 `-only-testing:HandyBarKitTests`；安静窗口协议（settle ≥240s + 前台低产出 + 不带显式 timeout）；perf 门红 → 安静窗口单独重跑一次再定性。
- xcstrings 提取器噪音协议：build 后语义 diff；纯噪音（零值变动）→ 还原 HEAD；实质变动才保留。
- commit 约定：`feat(scope): 中文描述`，heredoc `git commit -F -`；scope = `mouse-utils`。
- `.planning/` 保持未跟踪，**绝不入库**。
- 每任务收口 = build（+ build-for-testing）SUCCEEDED 零 warning；T1/T3 另加测试门。

## Review Focus（spec 隐含、最可能咬人 → 钉到所属任务的测试/门）

1. **屏幕边缘/角落触发** → 涟漪完整可见不被裁切——T1 几何 clamp 测试 #2–#6 钉死；GUI 验收项 5。
2. **涟漪显示期间点击** → 点击穿透到下层 app（不吞点击，builder check 裁决①）——T2 钉 `ignoresMouseEvents = true`；App 层不可自动化 → GUI 验收项 4。
3. **重复触发**（连按 ⌥⇧M / 连点按钮）→ 不叠窗、不泄漏、旧窗关闭不误伤新窗——T2 presenter 先关旧窗 + stale-closure 守卫钉死；GUI 验收。
4. **多显示器** → 各屏触发涟漪出现在光标所在屏——T2 屏幕选择 first-match 钉死（Kit 几何屏相对不变性由 T1 #6 非零原点测试钉）；GUI 验收项 6。
5. **⌥⇧M 被其他 app 占用** → 注册失败诚实日志（OSStatus），按钮/钩子路径不受影响、不 crash——T3 session 沿 install() 既有诚实降级（返回 false + Logger.error，不重复日志）；GUI 验收项 3 变体。

---

## 0. 全局钉值

### 0.1 已核实的先例事实（2026-12-20 主代理核实，builder 不必重查）

1. `kVK_ANSI_M = 0x2E`——MacOSX26.2 SDK `HIToolbox.framework/.../Events.h:241`（grep 实证）。
2. signature 构造先例：`0x4842504b /* "HBPK" */`（HandyBarApp :299）/ `0x48424F43 /* "HBOC" */`（:411）→ **"HBMS" = 0x48424D53**（H=0x48 B=0x42 M=0x4D S=0x53）。
3. `HotKeyRegistrar`（Sources/HandyBar/ColorPicker/HotKeyRegistrar.swift）：`init(keyCode: Int, modifiers: Int, signature: UInt32, id: UInt32)`；`install(handler: @escaping () -> Void) -> Bool`（@discardableResult，主线程；失败 → Logger.error 带 OSStatus 返回 false，**绝不 crash**，内部已回滚不留半套）；`uninstall()` 幂等。id 1/2 已占用 → **id 3 空闲**。
4. install 调用先例（HandyBarApp :334–338）：`hotKey.install { [weak self] in MainActor.assumeIsolated { self?.handleHotKey() } }`——weak self 防环 + assumeIsolated 诚实桥接。
5. 覆盖窗配置先例（PickerOverlayWindow :476–487）：`NSPanel(styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)`；`level = .screenSaver`；`isOpaque = false`；`backgroundColor = .clear`；`hasShadow = false`；`collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]`；`isReleasedWhenClosed = false`；展示 `orderFrontRegardless()`（:497，不抢焦点）。**差异点**：先例 `ignoresMouseEvents = false`（需点取色）；本模块裁决① = **true**（pass-through）。
6. 双描边先例：RegionSelectOverlayWindow :248「黑 2.5pt 底 + 白 1pt 面，沿 drawTargetMarker 先例」。
7. 接线管线先例：light-switch scene（HandyBarApp :171–176，320×200 小窗）；钩子块 :266–275（`HANDBAR_OPEN_*` + logger 行 + `ModuleWindow.open`）；头部注释钩子清单 :216–223；路由表 `moduleWindowRouting`（HandyBarPanelView :86–95，8 条）。
8. xcstrings 现 177 键；字母序锚点：`module.mouse-utils.title` 落 `module.light-switch.title` 与 `module.power-ocr.title` 之间；`window.mouse-utils.title` 落 `window.light-switch.title` 与 `window.power-ocr.title` 之间；`mouseutils.*`（3 键内部排序 action.find < description < hint.hotkey）落 `module.power-rename.title` 与 `panel.check-for-updates` 之间（**终审勘误 2026-12-20**：原文「落 `panel.quit` 与 `powerocr.history.clear` 之间」有误——m < p，该区间在 panel.* 之后会破坏排序不变量；实施已落真实 codepoint 位，全表 sorted 校验 OK）；**现有键零 `mouse` 冲突**（grep 实证）。
9. 测试基线：**275 executed / 1 skipped / 0 failures**；`ModuleRegistryTests` 现 10 条（8 模块 + no_planned + grouped）。
10. 冒烟先例：`UITests/HandyBarUITests/SmokeUITests.swift` :252–274（light-switch：launchEnvironment 钩子 + 签名元素 en/zh 双形态 + 窗口标题双谓词；**只写不跑**）。
11. 主按钮样式先例：`.buttonStyle(.borderedProminent)`（ImageResizerWindow :243）。
12. session 形态先例：`ColorPickerSession`/`PowerOCRSession` = `@MainActor final class ... ObservableObject`，**无 @Published**（纯接线/生命周期持有者），定义于 HandyBarApp.swift。
13. `roadmapPhase` 是 `Int`——Phase 3 = `3`，无需改枚举；`BuiltInModules.all` 现 8 条，头部注释现文「Phase 2 ships complete (8 modules, all available)」。

### 0.2 本计划钉死的值

- **P1 涟漪尺寸**：`defaultRippleSize: CGFloat = 120`（环最大直径，pt）。
- **P2 覆盖窗尺寸**：160×160 pt（= P1 + 2×20 margin——描边 2.5pt + 抗锯齿余量）。
- **P3 几何语义**：涟漪以光标为中心，origin = clamp(cursor − size/2, screenFrame.min, screenFrame.max − size)；**完全落在 screenFrame 内**；调用方传 `NSScreen.frame`（含菜单栏区——`.screenSaver` level 高于主菜单，涟漪可盖在菜单栏上，clamp 到全 frame 正确）。
- **P4 屏幕选择**：`NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first`（运行中 Mac screens 非空；几何兜底 clamp，永不 crash）。
- **P5 动画**：3 环；每环 duration 1.0s（scale 0.3→1.0 + opacity 1→0）；stagger 0.2s（beginTime 0 / 0.2 / 0.4）→ 总时长 **1.4s**；环基径 = P1（scale 1.0 时满径）。
- **P6 环外观**：每环 = 黑 2.5pt 描边 + 白 1pt 描边（白面压黑底，先例 6）；实现 = 每环一个容器 NSView（layer 黑 border 2.5pt + cornerRadius = 径/2）内嵌子 NSView（inset 0.75pt，白 border 1pt，同 cornerRadius）；缩放动画作用于容器 layer（子 view 随动，描边随 scale 视觉收窄——涟漪观感，可接受）。**勘误注记 2026-12-20**：描边色已由修订 v1.1 取代——三环各一色相（#FF453A/#34C759/#AF52DE）+ 黑外描边移除 + 白 1pt 内衬保留；见设计 §5 裁决② v1.1 与计划 `2026-12-20-handybar-phase3-mouseutils-rainbow.md`。本计划 T2 忠实实现当时 P6（执行记录不改）。
- **P7 自动消失**：presenter `DispatchQueue.main.asyncAfter(.now() + 1.4)` 关窗；**stale 守卫**：闭包捕获创建时的窗实例，`guard self.window === createdWindow else { return }` 才 close（防重复触发时旧闭包误关新窗）。
- **P8 重复触发**：`show()` 先 `window?.close()`（旧窗）再创建新窗；窗 `isReleasedWhenClosed = false`（先例 5）→ close 后 presenter 置 nil 重建。
- **P9 窗配置**：先例 5 全套 + `ignoresMouseEvents = true`（裁决①）+ `override var canBecomeKey: Bool { false }`（显式钉死，不依赖 borderless 默认）；展示 `orderFrontRegardless()`。**终审注记 2026-12-20**：P9 应读作「先例 5 配置块 + 先例类不变量」——`hidesOnDeactivate = false` 类级 override 虽不在 :476–487 配置块行段内，但为覆盖窗先例类不变量（PickerOverlayWindow :69 / RegionSelectOverlayWindow :50 逐字同款，注「必须 false」：恒非激活 app 的面板默认会被 WindowServer 丢弃/二次唤出即消失）；涟漪窗主场景恰为「他 app 前台热键唤出」，镜像该 override（T2 先行裁决，终审 APPROVE）。
- **P10 热键**：`HotKeyRegistrar(keyCode: kVK_ANSI_M, modifiers: optionKey | shiftKey, signature: 0x48424D53 /* "HBMS" */, id: 3)`；install 失败沿 registrar 诚实日志（session 不重复日志、不 alert——L1）；handler 沿先例 4 形态。
- **P11 session**：`MouseUtilsSession`：`@MainActor final class ... ObservableObject`，无 @Published（先例 12）；内部持有 `PointerRipplePresenter` + HotKeyRegistrar；公开 `showRipple()`。**文件落位 = `Sources/HandyBar/MouseUtils/MouseUtilsSession.swift`（T2 建）**——偏差理由（A1 诚实）：ColorPickerSession/PowerOCRSession 先例放 HandyBarApp.swift，但那两个 session  glue 的是 Kit controller + overlay 双件；本 session 是纯 app 层 glue，且视图经 @EnvironmentObject 消费其类型 → 落模块目录保持自含（同 target 可见）。
- **P12 scene**：`Window(LocalizedStringKey("window.mouse-utils.title"), id: "mouse-utils") { MouseUtilsWindowView().environmentObject(mouseUtils) }` + `.defaultSize(width: 360, height: 220)`；`@StateObject private var mouseUtils = MouseUtilsSession()`（与其余 session 同区）。**environmentObject 注入形态 = LightSwitch scene 先例（:171–176）**——否决「scene 闭包传 onFind」变体：闭包调 @MainActor 方法在本项目（SWIFT_VERSION = 5.0，无 strict-concurrency 设置）下隔离继承无先例、有编译歧义；environmentObject + View.body（@MainActor）路径零歧义（LightSwitchWindowView 同构先例）。
- **P13 视图**：`MouseUtilsWindowView`：`@EnvironmentObject private var mouseUtils: MouseUtilsSession`（先例 12 同构）；VStack(alignment: .leading, spacing: 12)：description（`.font(.body)`）→ 按钮（`mouseutils.action.find`，`.controlSize(.large)` + `.buttonStyle(.borderedProminent)`，先例 11；action = `{ mouseUtils.showRipple() }`——View.body @MainActor，无桥接）→ 热键提示（`.font(.caption)` + `.foregroundStyle(.secondary)`）；`.padding(16)`。
- **P14 测试计数**：T1 +8（MouseRippleGeometryTests）→ 全量 **283 / 1S / 0F**；T3 +1（ModuleRegistryTests）→ 全量 **284 / 1S / 0F**；T3 后 ModuleRegistryTests = 11 条。

### 0.3 本地化键清单（**5 键定稿，177 → 182**；纯追加字母序落位，锚点见 0.1-8）

| key | comment | en | zh-Hans |
|---|---|---|---|
| `module.mouse-utils.title` | Title of the Mouse Utils module row in the main panel. | Mouse Utils | 鼠标工具 |
| `mouseutils.action.find` | Button that shows the ripple highlight at the current cursor position. | Find my mouse | 查找鼠标 |
| `mouseutils.description` | One-line description of what the module does. | Highlights your cursor when you've lost it. | 找不到鼠标时，一键高亮光标位置。 |
| `mouseutils.hint.hotkey` | Hint that the global hotkey can also trigger the highlight. | You can also press ⌥⇧M anywhere. | 也可以随时按 ⌥⇧M 查找鼠标。 |
| `window.mouse-utils.title` | Title of the standalone Mouse Utils window. | Mouse Utils | 鼠标工具 |

键值逐字取自设计 §6 表（owner 批准版）；每键带 `comment` + `extractionState: manual` + en/zh-Hans 双 `translated`（沿 hosts 键形态）。

---

## Task 1 · Kit：涟漪几何纯函数 + 8 条单测（TDD）

**Files:**
- Create: `Sources/HandyBarKit/MouseUtils/MouseRippleGeometry.swift`
- Test: `Tests/HandyBarKitTests/MouseRippleGeometryTests.swift`

**Interfaces:**
- Produces（T3 无消费；App 层 T2 消费）：
  ```swift
  public enum MouseRippleGeometry {
      public static let defaultRippleSize: CGFloat   // = 120（P1）
      public static func overlayFrame(cursor: CGPoint, screenFrame: CGRect, size: CGFloat) -> CGRect
  }
  ```

- [ ] **Step 1 · 写失败测试（TDD RED）**：`MouseRippleGeometryTests.swift`，8 条钉值（测试屏 frame = `(0, 0, 1440, 900)`，size 用 `MouseRippleGeometry.defaultRippleSize` = 120，P14）：

  1. `test_centered_on_cursor`——cursor (720, 450) → origin (660, 390)，size 120×120。
  2. `test_clamps_at_left_edge`——cursor (10, 450) → origin x = clamp(−50, 0, 1320) = 0 → (0, 390)。
  3. `test_clamps_at_right_edge`——cursor (1430, 450) → origin x = clamp(1370, 0, 1320) = 1320 → (1320, 390)。
  4. `test_clamps_at_top_edge`——cursor (720, 5) → origin y = clamp(−55, 0, 780) = 0 → (660, 0)。
  5. `test_clamps_at_bottom_edge`——cursor (720, 895) → origin y = clamp(835, 0, 780) = 780 → (660, 780)。
  6. `test_clamps_at_corner_on_secondary_screen`——**非零原点屏**（多屏平移不变性，Review Focus 4）：screenFrame = (1440, 0, 1920, 1080)，cursor (1440, 0)（左上角）→ origin (1440, 0)。
  7. `test_default_ripple_size_is_120`——`defaultRippleSize == 120`。
  8. `test_offscreen_cursor_falls_back_to_clamped_frame`——cursor (−50, −50) → (0, 0)；cursor (2000, 2000) → (1320, 780)（两断言一测试）。

- [ ] **Step 2 · 跑测试验证 RED**：`xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests/MouseRippleGeometryTests CODE_SIGNING_ALLOWED=NO` → 预期编译失败（`MouseRippleGeometry` 未定义）。

- [ ] **Step 3 · 实现 `MouseRippleGeometry`**：`import CoreGraphics`（零 AppKit/SwiftUI，Global Constraints）；`overlayFrame` = P3 clamp 语义（`min(max(cursor.x - size/2, screenFrame.minX), screenFrame.maxX - size)`，y 同理）；doc 注释注明前置条件 `size ≤ screenFrame 宽高`（真实屏幕恒满足；越界输入 = 调用方错误，不做防御——YAGNI）。

- [ ] **Step 4 · 跑测试验证 GREEN**：同 Step 2 命令 → **8/8 PASS**。

- [ ] **Step 5 · 全量回归**：`xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO`（安静协议）→ **283 executed / 1 skipped / 0 failures**（P14；perf 门红 → 安静窗口单独重跑再定性）。

- [ ] **Step 6 · Commit**：`git add Sources/HandyBarKit/MouseUtils/ Tests/HandyBarKitTests/MouseRippleGeometryTests.swift` + `git commit -F -`：`feat(mouse-utils): Kit——涟漪几何纯函数 + 8 条单测（TDD）`

## Task 2 · App：session + 窗口视图 + 涟漪 presenter + pass-through 覆盖窗

**Files:**
- Create: `Sources/HandyBar/MouseUtils/MouseUtilsSession.swift`
- Create: `Sources/HandyBar/MouseUtils/MouseUtilsWindowView.swift`
- Create: `Sources/HandyBar/MouseUtils/PointerRipplePresenter.swift`
- Create: `Sources/HandyBar/MouseUtils/PointerRippleOverlayWindow.swift`

**Interfaces:**
- Consumes：T1 `MouseRippleGeometry.overlayFrame(cursor:screenFrame:size:)` / `.defaultRippleSize`；`HotKeyRegistrar`（既有，先例 3/4）。
- Produces（T3 消费）：
  ```swift
  @MainActor final class MouseUtilsSession: ObservableObject { func showRipple() }  // P10/P11
  struct MouseUtilsWindowView: View                                                  // P13（@EnvironmentObject MouseUtilsSession）
  ```

- [ ] **Step 1 · `PointerRippleOverlayWindow.swift`**：`final class PointerRippleOverlayWindow: NSPanel`——`override var canBecomeKey: Bool { false }`（P9）；便利 init 按 P9/P2 配置窗（先例 5 全套 + `ignoresMouseEvents = true`）；同文件 `RippleRingContainerView: NSView`（wantsLayer；按 P6 建黑 2.5pt border 容器 + 白 1pt 子层；`startAnimation()` 按 P5 跑 3 环 staggered CABasicAnimation——scale 0.3→1.0 + opacity 1→0，duration 1.0s，beginTime = CACurrentMediaTime() + 0 / 0.2 / 0.4）。

- [ ] **Step 2 · `PointerRipplePresenter.swift`**：`@MainActor final class PointerRipplePresenter`——`show()`：P4 屏幕选择 → T1 几何（size = defaultRippleSize，窗 frame = 160×160 = P2，涟漪环居中绘制于窗内）→ P8 关旧窗 → 创建新窗 `orderFrontRegardless()`（P9）→ `startAnimation()` → P7 asyncAfter(1.4) 关窗 + stale 守卫。持 `private var window: PointerRippleOverlayWindow?`。

- [ ] **Step 3 · `MouseUtilsSession.swift`**：P11——`@MainActor final class MouseUtilsSession: ObservableObject`（无 @Published）；`private let presenter = PointerRipplePresenter()`；`private let hotKey = HotKeyRegistrar(keyCode: kVK_ANSI_M, modifiers: optionKey | shiftKey, signature: 0x48424D53 /* "HBMS" */, id: 3)`（P10）；init：`hotKey.install { [weak self] in MainActor.assumeIsolated { self?.presenter.show() } }`（先例 4 形态；install 返回 false 不处理——registrar 已诚实日志，L1）；`func showRipple() { presenter.show() }`。

- [ ] **Step 4 · `MouseUtilsWindowView.swift`**：P13 布局——description（`.font(.body)`）→ 按钮（P13 样式，action = `{ mouseUtils.showRipple() }`）→ 热键提示（`.font(.caption)` + `.foregroundStyle(.secondary)`）；`.padding(16)`；`@EnvironmentObject private var mouseUtils: MouseUtilsSession`。

- [ ] **Step 5 · build 双绿门**：`xcodebuild -project HandyBar.xcodeproj -scheme HandyBar build CODE_SIGNING_ALLOWED=NO` + `... build-for-testing ...` → 双 SUCCEEDED **零 warning**。**无单测**（SwiftUI/AppKit 不可钉，沿 LightSwitch T2 / Hosts T3 先例；行为由 T3 全量门 + GUI 验收覆盖）。

- [ ] **Step 6 · Commit**：`git add Sources/HandyBar/MouseUtils/` + `git commit -F -`：`feat(mouse-utils): app 层——session/窗口视图/涟漪 presenter/pass-through 覆盖窗`

## Task 3 · 接线收口（注册 TDD + session + scene + 路由 + 钩子 + 本地化 + 冒烟）

**Files:**（6 处，沿 Hosts T4 / LightSwitch T3 先例；**无 project.yml 改动**——零新权限）

1. `Tests/HandyBarKitTests/ModuleRegistryTests.swift`（**TDD 先 RED**）：+`test_mouseutils_is_available_phase3`（available + roadmapPhase 3 双断言，沿 :33–35 hosts 形态）；`test_no_planned_modules_remain` 注释同步（Phase 3 开篇——9 模块，不变量仍全 available）。
2. `Sources/HandyBarKit/Modules/BuiltInModules.swift`：+`MouseUtilsModule`（file-private struct：id `"mouse-utils"` / titleKey `"module.mouse-utils.title"` / category `.utilities` / roadmapPhase `3` / `.available`）+ `BuiltInModules.all` +1（第 9 条）+ 头部注释修订（Phase 2 收官 → Phase 3 开篇，mouse-utils 入册）。
3. `Sources/HandyBar/App/HandyBarApp.swift`：`@StateObject private var mouseUtils = MouseUtilsSession()`（P12，与其余 session 同区）；Window scene（P12 environmentObject 形态，360×220）；`HANDBAR_OPEN_MOUSE_UTILS` 钩子（:266–275 块尾 +1，logger 行 + `ModuleWindow.open(id: "mouse-utils", via: openWindow)`）；头部钩子注释清单（:216–223）追加 mouse-utils 条目。**session 类型本体在 T2 已建**（`Sources/HandyBar/MouseUtils/MouseUtilsSession.swift`，P11 落位理由）——本任务只接线。
4. `Sources/HandyBar/App/HandyBarPanelView.swift`：`moduleWindowRouting` +1 `"mouse-utils": "mouse-utils"`。
5. `Sources/HandyBar/Resources/Localizable.xcstrings`：0.3 键表纯追加（**5 键定稿 → 门 182**）；字母序落位（锚点 0.1-8）；往返字节级核验（零漂移）。
6. `UITests/HandyBarUITests/SmokeUITests.swift`：+`test_launch_hook_opens_mouseutils_window`（只写不跑，沿 :252–274 先例；签名元素 = en/zh 按钮 `Find my mouse`/`查找鼠标` + 窗口标题 `Mouse Utils`/`鼠标工具` 双谓词）。

**门（全绿才收）：**
- Step A · TDD flip：先改 1（RED：mouse-utils 未入册 → nil → FAIL）→ 跑 `ModuleRegistryTests` 定向确认 RED → 改 2 → GREEN **11/11**。
- Step B · build + build-for-testing 双 SUCCEEDED 零 warning。
- Step C · `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` → **`OK: 182`**。
- Step D · xcstrings 往返零漂移（build 后提取器噪音语义 diff；纯噪音还原 HEAD，惯例三形态留档）。
- Step E · 全量 KitTests 安静协议 → **284 executed / 1 skipped / 0 failures**（P14）。
- Step F · Commit：`feat(mouse-utils): 接线收口——注册/scene/路由/钩子/热键/本地化/冒烟`

---

## 执行顺序与依赖

T1（Kit，无依赖）→ T2（app 层 session/视图/覆盖窗，消费 T1 几何 + 既有 HotKeyRegistrar）→ T3（接线，消费 T2 session/视图 + flip 注册）。严格线性；每任务独立 commit + 独立评审（SDD：fresh implementer + fresh reviewer）。

## 风险与已知坑

- **xcstrings 提取器噪音**（惯例三形态：键序重排 / stale 误标 / comment 回写）：每次 build 复现——判别 = 语义 diff（键集合 + 值零变动 = 噪音 → 还原 HEAD）；本任务 5 键纯追加，若提取器对 `mouseutils.*` 重排键序属噪音形态。
- **perf 门负载敏感**：全量跑须安静窗口协议；红 → 单独重跑 perf 套件一次再定性（留档先例：WARN-CONTAMINATED ≠ FAIL-REGRESSION）。
- **Secure input（设计 L2）**：密码框安全输入期间 Carbon 热键投递可能被系统抑制——按钮不受影响；首次实跑校正，A1 诚实披露。
- **热键冲突（设计 L1）**：⌥⇧M 被占 → install false + 日志（registrar 既有行为）；窗内提示文案 `mouseutils.hint.hotkey` 仍显示 ⌥⇧M（轻微失真，known-limitation 候选，终审定）。
- **pass-through 窗在特定桌面配置**（Stage Manager / 全屏 app 上方）表现留首跑校正（设计 L4；collectionBehavior `.fullScreenAuxiliary` 已覆盖全屏辅助面）。
- **远程模型易感**：strata128 端点模型热替换 / strata256 超时先例（2026-12-19）——SDD 派发前探测，不可达回退本地 strata 并告知 owner。