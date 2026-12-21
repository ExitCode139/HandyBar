# HandyBar Phase 3 · ⑬ ZoomIt（屏幕放大 + 标注）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 面板按钮 + ⌥⇧Z 全局热键触发：隐藏自己窗口 → 全屏冻结捕获（光标所在屏）→ 全屏覆盖层**入场即朝光标放大 2x**；滚轮缩放/空格+拖拽平移/拖拽标注（画笔/箭头/矩形）；C 清除、⌘C 复制剪贴板、Esc 退出即丢弃。

**Architecture:** Kit 层纯几何（zoom clamp / 朝光标缩放 / pan clamp / 视图↔图像坐标变换，可测）+ 标注纯值模型；App 层 SCScreenshotManager 双路径捕获 + 全屏 consume NSPanel 覆盖窗（交互/绘制/提示条）+ session 编排（热键第四实例 / TCC 预检 / hide-capture-show-restore / 剪贴板）；接线沿 9 模块管线（注册 TDD flip / scene / 路由 / 钩子 / xcstrings 追加 / 冒烟）。

**Tech Stack:** Swift 5 / SwiftUI / AppKit（NSPanel + NSBezierPath 绘制）/ ScreenCaptureKit（SCScreenshotManager）/ Carbon RegisterEventHotKey（复用 HotKeyRegistrar）/ XCTest。

**Spec:** `docs/superpowers/specs/2026-12-21-handybar-phase3-zoomit-design.md`（owner 2026-12-21 批准，builder check 3 问裁决并入）

## Global Constraints

- macOS 15.0 起步；无签名（`CODE_SIGNING_ALLOWED=NO`）；**零新 TCC 面**——屏幕录制权限 = ColorPicker/PowerOCR 既有流（**非零权限模块，诚实披露 L1**）；无 Info.plist 改动（屏幕录制无 usage description 键）、无 entitlements、**无 project.yml 改动**。
- Kit 层（`Sources/HandyBarKit/`）零 AppKit/SwiftUI——CoreGraphics 类型（CGRect/CGPoint/CGSize/CGColor）合规（MouseRippleGeometry 先例）。
- 双语 en + zh-Hans；本地化门：`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` 必须 `OK: 192`（注意：脚本**必须带路径参数**）。
- 全量测试命令必须含 `-only-testing:HandyBarKitTests`；安静窗口协议（settle ≥240s + 前台低产出 + 不带显式 timeout）；perf 门红 → 安静窗口单独重跑一次再定性（WARN-CONTAMINATED ≠ FAIL-REGRESSION）。
- 每新增 Swift 文件后必须 `xcodegen generate`（xcodeproj 不在 repo，.gitignore:28）。
- xcstrings 提取器噪音协议：build 后语义 diff；纯噪音（键序重排/stale 误标/comment 回写）→ 还原 HEAD；实质变动才保留。**headless build 不会重写 xcstrings**（噪音只发生于 Xcode GUI 会话）。
- commit 约定：`feat(zoomit): 中文描述`，heredoc `git commit -F -`；scope = `zoomit`。
- `.planning/` 与 `.superpowers/` 保持未跟踪，**绝不入库**。
- 每任务收口 = build（+ build-for-testing）SUCCEEDED **零新增 warning**（既有基线 2 条 = PowerRename `RenamePlanner.swift:13` / ImageResizer `ResizePlanner.swift:15` non-Sendable `fileManager`——任务开始先实跑记录基线，判读以差值为准；`appintentsmetadataprocessor warning:` 行 = 既有项目噪音，排除）；T1/T3 另加测试门。

## Review Focus（spec 隐含、最可能咬人 → 钉到所属任务的测试/门）

1. **标注坐标 y 翻转/双翻转**（头号风险——OverlayCoordinates 注释原文「坐标翻转是头号风险」）→ Kit `viewToImage`/`imageToView` round-trip + 角点语义测试（T1 #8）钉死映射；app 层图像走 ctx 变换、标注走 imageToView 逐点——**两套独立、不得再叠第二次翻转**；GUI 验收项 2/4。
2. **自捕获排除** → hide/restore（P5）为唯一路径（`sharingType = .none` 经 SDK 核实 macOS 15.x 不尊重，先例 4）；一个 runloop turn 无 WindowServer 硬保证（已知限制，先例 5 如实记录）→ GUI 验收项 2（HandyBar 自身窗口不入镜）。
3. **TCC 首跑** → preflight + request + 覆盖层不出现（P6/L6）；授权后需二次触发；GUI 验收项 8。
4. **缩放边界** → scale clamp [1, 8]（T1 #3/#4）+ visibleRect clamp（T1 #5）+ pan clamp（T1 #7）全部钉死；朝光标缩放保点语义（T1 #6）；GUI 验收项 3。
5. **重复触发**（覆盖层期间再按 ⌥⇧Z / 连点按钮 / 捕获在途窗口期）→ `isBusy` + `overlayWindow == nil` 双守卫（P2）；isBusy 释放须覆盖全部 early-return 路径；GUI 验收。
6. **多显示器** → 覆盖层只在光标所在屏、非目标屏保持完全可交互（P15）；GUI 验收项 9。
7. **⌥⇧Z 被其他 app 占用** → 注册失败诚实日志（OSStatus），按钮/钩子路径不受影响、不 crash（L2，沿 HotKeyRegistrar 既有降级）。
8. **⌘C 复制语义** → 整幅图像分辨率（非可见区域）+ 带标注（P11）；复制后停留不退出（提示条「已复制」1.5s）；GUI 验收项 5。

---

## 0. 全局钉值

### 0.1 已核实的先例事实（2026-12-21 主代理核实，builder 不必重查）

1. `BuiltInModules.all` 现 **9 模块**，`MouseUtilsModule` 在末尾（BuiltInModules.swift:9–19）；头部注释 :5–8 现文「…`mouse-utils` joins the roster (phase 3) — Phase 3 opens (9 modules, all available).」需同步；模块 struct 形态 :86–92（id/titleKey/category/roadmapPhase/availability 五属性）。
2. `MouseUtilsSession` 形态（MouseUtilsSession.swift:13–39）：`@MainActor final class ... ObservableObject`、**无 @Published**；`hotKey = HotKeyRegistrar(keyCode:modifiers:signature:id:)` 为存储属性；init 内 `hotKey.install { [weak self] in MainActor.assumeIsolated { self?.presenter.show() } }`——weak self 防环 + assumeIsolated 诚实桥接；install 返回 false 不处理（registrar 已诚实日志）。
3. `HotKeyRegistrar`（ColorPicker/HotKeyRegistrar.swift）：`init(keyCode: Int, modifiers: Int, signature: UInt32, id: UInt32)`；`install(handler:) -> Bool`（@discardableResult，失败 → Logger.error 带 OSStatus 返回 false，绝不 crash）；`uninstall()` 幂等。已占用 id 1（⌥⇧C "HBPK"）/ 2（⌥⇧O "HBOC"）/ 3（⌥⇧M "HBMS"）→ **id 4 空闲**。
4. 键码（MacOSX26.2 SDK `HIToolbox.framework/.../Events.h`，2026-12-21 grep 实证）：`kVK_ANSI_Z = 0x06`（:203）/ `kVK_ANSI_C = 0x08`（:205）/ `kVK_ANSI_1 = 0x12`（:214）/ `kVK_ANSI_2 = 0x13`（:215）/ `kVK_ANSI_3 = 0x14`（:216）/ `kVK_Space = 0x31`（:268）/ `kVK_Escape = 0x35`（:270）。视图层避免 import Carbon → 钉字面值（RegionSelectOverlayView :152–158 先例：`event.keyCode == 53`）。
5. 签名构造先例：**"HBZI" = 0x48425A49**（H=0x48 B=0x42 Z=0x5A I=0x49，沿 "HBPK"=0x4842504b / "HBOC"=0x48424f43 / "HBMS"=0x48424d53 构造式）。
6. 覆盖窗配置先例（RegionSelectOverlayWindow.swift:340–393 show() + :42–54 窗类）：`NSPanel(contentRect:styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)`；`level = .screenSaver`；`isOpaque = false`；`backgroundColor = .clear`；`hasShadow = false`；`ignoresMouseEvents = false`（收鼠标）；`collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]`；`isReleasedWhenClosed = false`；`canBecomeKey = true` / `canBecomeMain = false` / `hidesOnDeactivate = false`（类级 override，:45–53，「必须 false」注释逐字）；展示 `orderFrontRegardless()` → 光标所在面板 `makeKeyAndOrderFront(nil)` → `makeFirstResponder(view)`；**不 NSApp.activate**（非激活面板收 keyDown 不依赖 app 激活，PickerOverlayWindow :53–60 定案注释）。
7. **sharingType 不设**（保持默认 `.readOnly`）：SDK 核实记录（RegionSelectOverlayWindow.swift:6–31）——macOS 15.x `SCScreenshotManager` **不尊重** `sharingType = .none`（Apple DTS 792152 + 文档「legacy constant」），自捕获排除唯一路径 = 捕前隐藏/捕后恢复。
8. hide/restore 先例（RegionSelectOverlayWindow.swift:395–425 submitRegion）：`orderOut` 全部窗口 → `DispatchQueue.main.async`（一个 runloop turn）→ 捕获 → 恢复 `orderFrontRegardless()` + 光标所在面板重申 key/firstResponder。**一个 turn 无硬保证**如实记录（:28–31）；升级手段 = 加大等待/多次 yield，不改捕获引擎。
9. dismiss 先例（RegionSelectOverlayWindow.swift:454–474）：**幂等**；先摘 `contentView = nil`（释视图闭包，防环）→ `orderOut` → `close` → 清数组。注入闭包**不得强捕获**控制器/session（:64–65 契约）。
10. 捕获引擎双路径（SCScreenCaptureEngine.swift:66–171）：`captureImage(in: CGRect)` = **15.2+**（CG 全局点坐标，y 向下）→ `if #available(macOS 15.2, *)` 守卫；15.0/15.1 回退 = `SCShareableContent.current`（async 静态属性，Task + 信号量桥）→ `SCDisplay(displayID:)` 匹配（displayID = `deviceDescription["NSScreenNumber"]`，:232–234）→ `SCContentFilter(display:excludingWindows: [])` + `SCStreamConfiguration`（`sourceRect` = CG 点 / `width`/`height` = 像素 = 点 × backingScaleFactor 四舍五入 / `showsCursor = false`）。同步桥 = `DispatchSemaphore` + **5s 超时**（:48/:96）→ 如实 nil + Logger.error（A1：不伪造）。
11. `OverlayCoordinates`（ColorPicker/PickerOverlayWindow.swift:15–44）：`cgFrame(of: NSScreen) -> CGRect`（AppKit 全局 → CG 全局 y 向下）/ `cgPoint(fromAppKitGlobal:)`——**AppKit↔CG 换算单一权威**；app target 共享 util（ColorPicker + PowerOCR 两处在用）——与 HotKeyRegistrar/ModuleWindow 同共享地位，ZoomIt 复用合规（设计 §4 模块独立 = 无跨**模块**依赖，共享 util 除外）。
12. 光标所在屏选择先例（PointerRipplePresenter.swift:22–25）：`NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first`。
13. 接线管线先例：scene（HandyBarApp.swift:191–198 mouse-utils `Window` + `.defaultSize(width: 360, height: 220)` + `.environmentObject`）；`@StateObject` 区 :37–39；钩子块 :291–294（`HANDBAR_OPEN_MOUSE_UTILS` + logger 行 + `ModuleWindow.open(id:via:)`）；头部注释钩子清单 :228–241；路由表 `moduleWindowRouting`（HandyBarPanelView.swift:86–96，现 9 条）。
14. xcstrings 现 **182 键**、文件按字母序（2026-12-21 实证 sorted == file order）；手工键形态（b9e2177 diff 实证）= `"comment"` + `"extractionState": "manual"` + en/zh-Hans 双 `translated`，Xcode 格式（`"key" : {`、2 空格缩进、文件尾换行）。**落位锚点**：`module.zoomit.title` 落 `module.power-rename.title` 与 `mouseutils.action.find` 之间（mod < mou）；`window.zoomit.title` + `zoomit.*`（8 键）落 `window.upscaler.title` 之后 = **文件末尾**（z > w；zoomit.* 内部排序 action.start < copied < description < hint.bar < hint.hotkey < tool.arrow < tool.pen < tool.rect）。现有键零 `zoomit` 冲突。
15. 测试基线：**284 executed / 1 skipped / 0 failures**；`ModuleRegistryTests` 现 11 条（9 模块 + `test_no_planned_modules_remain` :41–46 + `test_grouped_covers_every_module` :47–50）——zoomit 为 `.available` → 两条不变量测试保持绿。
16. 冒烟先例（SmokeUITests.swift:314–334）：`launchEnvironment["AppleLanguages"] = "(en)"` + `HANDBAR_OPEN_*` 钩子 + 签名按钮 en/zh 双形态 `waitAnyExistence` + 窗口标题双谓词；**只写不跑**（owner GUI 会话人工验收）。
17. 主按钮样式先例：`.controlSize(.large)` + `.buttonStyle(.borderedProminent)`（MouseUtilsWindowView :19–23）；窗口视图三行形态（描述 `.font(.body)` → 按钮 → 热键提示 `.font(.caption)` + `.foregroundStyle(.secondary)`）+ `.padding(16)`（MouseUtils 计划 P13）。
18. 提示条绘制先例（RegionSelectOverlayWindow.swift:281–294 drawLabel）：黑 0.72 圆角底（radius 6）+ 白 `monospacedSystemFont(ofSize: 13)` 居中；时序常量 = 视图 static（:69–72 `minSubmitPoints`/`recognizingLabelDelay` 先例）+ `DispatchQueue.main.asyncAfter` + weak self。

### 0.2 本计划钉死的值

- **P1 入场缩放**：`initialScale = 2.0`（owner 裁决 A：入场即朝光标放大）；scale clamp **[1.0, 8.0]**（1x = 还原整屏，允许滚轮回到底）；滚轮 = **每 scrollWheel 事件一步**（direction = `sign(scrollingDeltaY)`，> 0 = 放大），步长因子 `1.1`（`zoomScale = clamp(current × 1.1^delta, min, max)`）；缩放朝光标（光标处图像点保持在新可见 rect 内的相对位置）。方向若 owner 机体感相反 → GUI 反馈一行改（风险节留档）。
- **P2 热键**：`HotKeyRegistrar(keyCode: kVK_ANSI_Z /* 0x06 */, modifiers: optionKey | shiftKey, signature: 0x48425A49 /* "HBZI" */, id: 4)`；install 失败沿 registrar 诚实日志（session 不重复日志、不 alert——L2）；handler 沿先例 2 形态（weak self + assumeIsolated → `startZoom()`）。**重复触发 = 忽略**：`guard !isBusy, overlayWindow == nil`（覆盖层激活期间与捕获在途窗口期均不重启/不叠加，设计 §11 钉值）；**isBusy 释放须覆盖全部路径**（捕获失败/无屏/TCC 拒绝/正常展示后——否则后续触发永久忽略）。
- **P3 标注外观**：面色 **#FF453A**（sRGB，沿 MouseUtils 彩虹环一红）+ 黑底描边（沿双描边先例 6 语义：黑底压面、深浅底均可读）；线宽 = **6 图像像素**（放大坐标系恒定——标注随 zoom 同比缩放，「画多宽看多宽」；2x Retina 1x 下 = 3 屏幕 pt）；底描边 = **8 图像像素**（= 6 + 2，1x 下两侧各 1 px 黑边）。
- **P4 捕获**：目标屏**整屏** CG frame（`OverlayCoordinates.cgFrame(of: screen)`，先例 11）；`showsCursor = false`；双路径（15.2+ `captureImage(in:)` / 15.0–15.1 filter+sourceRect 回退，先例 10 全套含 5s 信号量超时）；返回 **CGImage**（非 CapturedRegion——不建 CapturedRegion→CGImage 中转，直接持有图像）；nil/超时 → Logger.error + 失败路径（P6）。**模块独立**：新文件 `ZoomIt/ZoomItCapture.swift` 自含双路径，不 import ColorPicker 引擎（设计 §4；与 SCScreenCaptureEngine 的代码重复为模块独立代价，如实记录）。
- **P5 捕获时序（builder check Q2 裁决）**：`startZoom()` → `isBusy = true` → 光标所在屏（P15 式）→ TCC 预检（P6）→ **`NSApp.windows.filter { $0.isVisible }` 全部 `orderOut(nil)`**（含已开模块窗/MenuBarExtra 面板/Settings）→ `DispatchQueue.main.async`（一个 runloop turn，先例 8）→ 捕获 → **建覆盖窗 + `orderFrontRegardless` + `makeKeyAndOrderFront` + `makeFirstResponder`** → **恢复隐藏窗口**（`orderFrontRegardless()`，先例 8 :414）→ `isBusy = false`。覆盖窗 `.screenSaver` 级盖在恢复窗口之上；一个 turn 无硬保证 = 已知限制（GUI 验收项 2 实证）。
- **P6 TCC 预检（builder check Q3 裁决）**：`CGPreflightScreenCaptureAccess()` false → `CGRequestScreenCaptureAccess()`（系统登记——preflight 只检查不注册，HandyBarApp :375–381 先例）；request 返回 true（期间已授权竞态）→ 继续；false → Logger.error「未授权，覆盖层不出现，授权后再触发」+ `isBusy = false` + return（**无空白层**）。已授权但捕获 nil/超时 → 同失败路径（恢复隐藏窗 + 不出现）。
- **P7 覆盖窗**：**单窗**（仅光标所在屏，contentRect = `screen.frame`；非目标屏完全可交互，设计 §11 钉值）；配置全套镜像先例 6（含 `hidesOnDeactivate = false` 类级 override + `sharingType` 不设，先例 7）；**不 NSApp.activate**；键盘路径 = 视图 `keyDown` 唯一入口（**不装 ESC monitor**——偏差记录：覆盖层全屏 key 面板收全部输入，先例 6 已证 keyDown 不依赖 app 激活；若 GUI 验收发现 Esc 失灵 → 升级 PowerOCR 双 monitor 先例 :427–444，风险节留档）。
- **P8 交互**：左键 mouseDown = 空格按住时**开始平移**（记起点），否则**开始标注**（pen 追加首点 / arrow·rect 记起点）；mouseDragged 同态更新；mouseUp 定稿——arrow/rect 对角 < **2 图像像素** = 误触丢弃，pen 单点 = 圆点（双描边同笔迹）；scrollWheel = 朝光标缩放（P1）；keyDown：`53` = Esc 退出 / `8` + `.command` = ⌘C 复制 / `8`（无 command）= 清除全部 / `0x12`/`0x13`/`0x14` = 工具 pen/arrow/rect / `0x31`（空格）= 平移模式置位；keyUp `0x31` = 平移模式解除（空格 repeat 幂等置位无副作用）。平移公式：`imageDx = dx / bounds.width × visibleRect.width`；`imageDy_down = −dy / bounds.height × visibleRect.height`（视图 y 向上 → 图像 y 向下翻转）；内容跟手 = `visibleRect.origin −= (imageDx, imageDy_down)` 后 `clampedOrigin` 钳制。**光标**：`resetCursorRects` → `.crosshair`（先例 :161–163）；平移模式光标变体 = builder 自裁（非钉值）。
- **P9 提示条**：底部居中；drawLabel 先例 18 形态；文本 = `"<工具名> · <hint.bar>"`（工具名 = `zoomit.tool.*` 当前值）；入场显示 → **4.0s** 自动隐藏；切工具 → 重现 **2.0s**；⌘C → 文本换 `zoomit.copied` 显示 **1.5s** 后隐藏。时序 = 视图 static（先例 18）+ `asyncAfter` weak self + stale 守卫（显示任务 token 比对，防旧任务关新提示）。
- **P10 标注模型（Kit 纯值）**：`ZoomItAnnotationTool: Int, CaseIterable { case pen = 1, arrow = 2, rectangle = 3 }`（rawValue = 数字键）；`ZoomItAnnotation { tool, points: [CGPoint] }`——**图像像素坐标（y 向下）**，pen = 折线（n 点），arrow/rect = 2 点（起/终或两角）。渲染（app 层）：笔迹 = 逐点 `imageToView` → NSBezierPath（round cap/join）；箭头 = 线段 + 头部两短线（自终点沿反方向 ±25°，长 **3×线宽**，图像像素）；矩形 = 两角归一化 rect；全部双描边（P3）。**无撤销/无橡皮**，C = 清除全部（设计 §2）。
- **P11 复制**：渲染**整幅图像分辨率**（`NSImage(size: 图像像素尺寸)`——非可见区域）：冻结图全幅 + 标注按图像坐标绘制（线宽 = 6 图像像素，不乘缩放因子）→ `NSPasteboard.general.clearContents()` + `writeObjects([nsImage])`；**复制后停留不退出**（Esc 才是退场，设计 §11）+ 提示条「已复制」1.5s（P9）。
- **P12 模块注册**：`ZoomItModule`：id `"zoomit"` / titleKey `"module.zoomit.title"` / category `.utilities` / roadmapPhase `3` / `.available`；入 `BuiltInModules.all` 第 10 位（MouseUtilsModule 之后）；头部注释同步为「…`mouse-utils` and `zoomit` join the roster (phase 3) — (10 modules, all available).」。
- **P13 窗口视图**：`ZoomItWindowView`：`@EnvironmentObject private var zoomIt: ZoomItSession`（先例 17 三行形态逐字镜像 MouseUtilsWindowView）；按钮 action = `zoomIt.startZoom()`（View.body @MainActor，无桥接）；scene：`Window(LocalizedStringKey("window.zoomit.title"), id: "zoomit") { ZoomItWindowView().environmentObject(zoomIt) }` + `.defaultSize(width: 360, height: 220)`（与 mouse-utils 同量级）；`@StateObject private var zoomIt = ZoomItSession()`（:39 mouseUtils 之后同区）。
- **P14 session**：`@MainActor final class ZoomItSession: ObservableObject`——无 @Published（先例 2）；持有 `hotKey`（第四实例）+ `overlayWindow` + `hiddenWindows` + `isBusy`；公开 `startZoom()`（按钮 + 热键同一路径）/ `dismiss()`（幂等，先例 9）/ `copyToPasteboard(_ image: NSImage)`（先例 11 式单一写入路径）。**文件落位 = `Sources/HandyBar/ZoomIt/ZoomItSession.swift`**（MouseUtils P11 偏差理由同款：纯 app 层 glue 落模块目录自含）。
- **P15 多屏**：覆盖层只在光标所在屏（P7 单窗）；屏幕选择 = 先例 12 first-match 链；捕获 = 该屏整屏（P4）。
- **P16 文件落位**：Kit 2 文件（`Sources/HandyBarKit/ZoomIt/ZoomItGeometry.swift` + `ZoomItAnnotation.swift`）；app 4 文件（`Sources/HandyBar/ZoomIt/ZoomItCapture.swift` + `ZoomItOverlayWindow.swift` + `ZoomItSession.swift` + `ZoomItWindowView.swift`）；测试 1 文件（`Tests/HandyBarKitTests/ZoomItGeometryTests.swift`）；每批新文件后 `xcodegen generate`。
- **P17 测试计数**：T1 +8（ZoomItGeometryTests）→ 全量 **292 / 1S / 0F**；T3 +1（ModuleRegistryTests `test_zoomit_is_available_phase3`）→ 全量 **293 / 1S / 0F**；T3 后 ModuleRegistryTests = 12 条。
- **P18 本地化**：182 → **192 键**（10 新键，§0.3 逐字表）。

### 0.3 本地化键清单（**10 键定稿，182 → 192**；纯追加字母序落位，锚点见 0.1-14）

| key | comment | en | zh-Hans |
|---|---|---|---|
| `module.zoomit.title` | Title of the ZoomIt module row in the main panel. | ZoomIt | ZoomIt |
| `window.zoomit.title` | Title of the standalone ZoomIt window. | ZoomIt | ZoomIt |
| `zoomit.description` | One-line description of what the module does. | Freeze the screen, zoom in on your cursor, and annotate. | 冻结屏幕，放大光标区域并就地标注。 |
| `zoomit.action.start` | Button that starts the zoom overlay. | Start zoom | 开始放大 |
| `zoomit.hint.hotkey` | Hint that the global hotkey can also start the zoom. | You can also press ⌥⇧Z anywhere. | 也可以随时按 ⌥⇧Z 放大。 |
| `zoomit.tool.pen` | Name of the pen annotation tool. | Pen | 画笔 |
| `zoomit.tool.arrow` | Name of the arrow annotation tool. | Arrow | 箭头 |
| `zoomit.tool.rect` | Name of the rectangle annotation tool. | Rectangle | 矩形 |
| `zoomit.hint.bar` | Hint bar text listing the available controls. | Scroll to zoom · Space+drag to pan · 1/2/3 tool · C clear · ⌘C copy · Esc exit | 滚轮缩放 · 空格+拖拽平移 · 1/2/3 切换工具 · C 清除 · ⌘C 复制 · Esc 退出 |
| `zoomit.copied` | Feedback shown after copying the annotated screen to the clipboard. | Copied to clipboard | 已复制到剪贴板 |

品牌名 ZoomIt 双语同形（沿 PowerToys 惯例；其余键值沿设计 §6 候选键定稿）。每键带 `comment` + `extractionState: manual` + en/zh-Hans 双 `translated`（先例 14 形态）。

---

## Task 1 · Kit：ZoomItGeometry 纯几何 + 标注模型 + 8 条单测（TDD）

**Files:**
- Create: `Tests/HandyBarKitTests/ZoomItGeometryTests.swift`
- Create: `Sources/HandyBarKit/ZoomIt/ZoomItGeometry.swift`
- Create: `Sources/HandyBarKit/ZoomIt/ZoomItAnnotation.swift`

**Interfaces:**
- Consumes：无（首个任务；CoreGraphics 类型合规，MouseRippleGeometry 先例）。
- Produces（T2/T3 消费）：
  ```swift
  public enum ZoomItGeometry {
      public static let initialScale: CGFloat          // 2.0（P1）
      public static let minScale: CGFloat             // 1.0
      public static let maxScale: CGFloat             // 8.0
      public static let zoomStepFactor: CGFloat       // 1.1
      public static let annotationLineWidth: CGFloat        // 6（P3，图像像素）
      public static let annotationUnderlayLineWidth: CGFloat // 8
      public static let annotationColor: CGColor      // #FF453A sRGB
      public static let annotationUnderlayColor: CGColor // black
      public static func zoomScale(current: CGFloat, delta: CGFloat) -> CGFloat
      public static func visibleRect(cursor: CGPoint, imageSize: CGSize, scale: CGFloat) -> CGRect
      public static func zoomedVisibleRect(current: CGRect, cursor: CGPoint, imageSize: CGSize, newScale: CGFloat) -> CGRect
      public static func clampedOrigin(desired: CGPoint, imageSize: CGSize, visibleSize: CGSize) -> CGPoint
      public static func viewToImage(viewPoint: CGPoint, viewSize: CGSize, visibleRect: CGRect) -> CGPoint
      public static func imageToView(imagePoint: CGPoint, viewSize: CGSize, visibleRect: CGRect) -> CGPoint
  }
  public enum ZoomItAnnotationTool: Int, CaseIterable { case pen = 1, arrow = 2, rectangle = 3 }
  public struct ZoomItAnnotation { public let tool: ZoomItAnnotationTool; public let points: [CGPoint] }
  ```
- 语义钉死（实现契约）：全部函数纯值零 AppKit/SwiftUI；`visibleRect` size = `imageSize / scale` 逐维、origin = clamp(cursor − size/2, (0,0), imageSize − size)（前置 scale ≥ 1）；`zoomedVisibleRect` 保光标图像点在新 rect 内相对位置 t = (cursor − current.min) / current.size，desired origin = cursor − t × newVisibleSize，再 clamp；`viewToImage`：imageX = vis.minX + (viewPoint.x / viewSize.width) × vis.width，imageY = vis.maxY − (viewPoint.y / viewSize.height) × vis.height（**y 翻转唯一出处**）；`imageToView` 为其逆：viewX = (imagePoint.x − vis.minX) / vis.width × viewSize.width，viewY = (vis.maxY − imagePoint.y) / vis.height × viewSize.height。`ZoomItAnnotation` 为纯值存储（无行为 → 无专属测试，A1 如实）。

- [ ] **Step 1 · 写测试（RED 预备）**：`ZoomItGeometryTests.swift` 8 条（屏图像 = 2880×1800 px，1440×900 pt @2x）：
  1. `test_constants`——initialScale 2 / min 1 / max 8 / step 1.1 / annotationLineWidth 6 / underlay 8（XCTAssertEqual 精度 1e-9）。
  2. `test_zoom_scale_step`——(current: 2, delta: 1) ≈ 2.2；(current: 2, delta: −1) ≈ 1.818181…；(current: 2, delta: 0) == 2。
  3. `test_zoom_scale_clamps_max`——(7.5, +5) == 8（7.5×1.1⁵≈12.08）；(7.5, +100) == 8。
  4. `test_zoom_scale_clamps_min`——(1.2, −5) == 1（1.2/1.1⁵≈0.745）。
  5. `test_visible_rect_centers_and_clamps`——scale 2：cursor (1000, 900) → rect (280, 450, 1440, 900)；cursor (100, 100) → (0, 0, 1440, 900)；cursor (2800, 1750) → (1440, 900, 1440, 900)。
  6. `test_zoomed_visible_rect_preserves_cursor_point`——current (280, 450, 1440, 900)、cursor (1000, 900)、newScale 4 → (640, 675, 720, 450)（t = 0.5/0.5，验证光标图像点相对位置保持）；edge：current (0, 0, 1440, 900)、cursor (100, 100)、newScale 4 → (50, 50, 720, 450)。
  7. `test_pan_clamp`——desired (−100, −50) → (0, 0)；(2000, 1500) → (1440, 900)；(500, 400) → 原样。
  8. `test_view_image_round_trip`——viewSize (1440, 900)、visibleRect (280, 450, 1440, 900)：viewToImage 中心 (720, 450) → (1000, 900)；view (0, 0)（左下）→ (280, 1350)（图像左下，y 翻转钉值）；view (0, 900)（左上）→ (280, 450)；imageToView∘viewToImage round-trip：(800, 700) → view (520, 650) → (800, 700)。
- [ ] **Step 2 · 验证 RED**：`xcodegen generate` → `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests/ZoomItGeometryTests CODE_SIGNING_ALLOWED=NO` → 预期编译失败（`cannot find 'ZoomItGeometry' in scope`）。
- [ ] **Step 3 · 实现**：`ZoomItGeometry.swift`（上述签名 + 语义契约逐字实现；CGColor 常量 = `CGColor(red:green:blue:alpha:)` sRGB #FF453A → (1.0, 0.271, 0.227, 1.0)；black）+ `ZoomItAnnotation.swift`（纯值）。
- [ ] **Step 4 · 验证 GREEN**：`xcodegen generate` → 同 Step 2 命令 → **8/8 通过**。
- [ ] **Step 5 · 全量回归**：`xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO`（安静协议）→ **292 executed / 1 skipped / 0 failures**（P17；perf 门红 → 安静窗口单独重跑再定性）。
- [ ] **Step 6 · commit**：`feat(zoomit): Kit 层 ZoomItGeometry 纯几何 + 标注模型（TDD 8 测）`（heredoc `git commit -F -`；只含本任务 3 文件）。

## Task 2 · App：捕获 + 覆盖窗/视图 + session + 窗口视图（build 双绿，无单测）

**Files:**
- Create: `Sources/HandyBar/ZoomIt/ZoomItCapture.swift`
- Create: `Sources/HandyBar/ZoomIt/ZoomItOverlayWindow.swift`
- Create: `Sources/HandyBar/ZoomIt/ZoomItSession.swift`
- Create: `Sources/HandyBar/ZoomIt/ZoomItWindowView.swift`

**Interfaces:**
- Consumes：T1 `ZoomItGeometry`（全部常量 + 函数）/ `ZoomItAnnotation(Tool)`；`HotKeyRegistrar`（既有，先例 2/3）；`OverlayCoordinates.cgFrame(of:)`（先例 11，app target 共享 util）；`SCScreenshotManager`（先例 10 双路径）。
- Produces（T3 消费）：
  ```swift
  @MainActor final class ZoomItSession: ObservableObject { func startZoom(); func dismiss(); func copyToPasteboard(_ image: NSImage) }  // P14
  struct ZoomItWindowView: View  // P13（@EnvironmentObject ZoomItSession）
  ```

- [ ] **Step 1 · 基线记录**：`xcodebuild -project HandyBar.xcodeproj -scheme HandyBar build CODE_SIGNING_ALLOWED=NO` 一次，记录既有 warning 计数（预期 2：PowerRename/ImageResizer fileManager Sendable——与实际不符则如实记录实值，判读以差值为准）。
- [ ] **Step 2 · `ZoomItCapture.swift`**：`enum ZoomItCapture { static func captureScreen(_ screen: NSScreen) -> CGImage? }`——先例 10 双路径逐字镜像（15.2+ `captureImage(in: OverlayCoordinates.cgFrame(of: screen))`；回退 `SCShareableContent.current` → displayID 匹配 → filter + sourceRect = 整屏 CG frame + width/height = 点 × backingScaleFactor 四舍五入 + `showsCursor = false`）；信号量 5s 超时；nil/超时 → Logger.error（category "ZoomIt"）如实返回 nil。**不 import ColorPicker 任何类型**（P4 模块独立）。
- [ ] **Step 3 · `ZoomItOverlayWindow.swift`**：同文件 `ZoomItOverlayWindow: NSPanel`（先例 6 类级 override 三件套：canBecomeKey true / canBecomeMain false / hidesOnDeactivate false；sharingType 不设）+ `ZoomItOverlayView: NSView`：
  - init 注入：`image: CGImage`、`screen: NSScreen`、`cursorAppKitGlobal: NSPoint`、`onDismiss: @escaping () -> Void`、`onCopy: @escaping (NSImage) -> Void`（**weak 闭包由 session 侧保证**，先例 9 契约）；`acceptsFirstResponder`/`acceptsFirstMouse` 均 true（先例 :100–104）。
  - 初始状态：`scale = ZoomItGeometry.initialScale`；`visibleRect = ZoomItGeometry.visibleRect(cursor: 光标图像点, imageSize: 图像像素尺寸, scale: initialScale)`——光标图像点 = `((cursor.x − screen.frame.minX) × backingScaleFactor, (screen.frame.maxY − cursor.y) × backingScaleFactor)`（app 层换算，图像像素 y 向下）。
  - 事件（P8 逐字）：mouseDown/mouseDragged/mouseUp（平移 vs 标注分态；误触阈值 2 图像像素；pen 单点 = 圆点）；scrollWheel（P1 朝光标缩放：`viewToImage(convert(event.locationInWindow, from: nil))` → `zoomedVisibleRect` → `scale = newScale`）；keyDown（53 → onDismiss；8+.command → 渲染整幅 NSImage（P11：`NSImage(size: 图像像素尺寸)` + lockFocus 全幅图 + 标注 imageToView 逐点绘制线宽 6 不乘因子）→ onCopy + 提示条 copied 1.5s；8 → 清空 annotations；0x12/13/14 → 切工具 + 提示条重现 2.0s；0x31 → isPanning = true）；keyUp（0x31 → isPanning = false）。
  - 绘制 `draw(_:)`（Review Focus 1 钉死）：① 冻结图——`NSGraphicsContext.current.cgContext` 变换 `translateBy(−vis.minX, −vis.maxY)` + `scaleBy(bounds.width/vis.width, −bounds.height/vis.height)` → `draw(image, in: CGRect(origin: .zero, size: imageSize))`（**公式即 imageToView 的 ctx 等价形式，T1 #8 已钉语义**；若倒置/镜像 = 变换错，修变换不修语义）；② 标注——逐点 `imageToView` → NSBezierPath，双描边（黑 8×factor + 面 #FF453A 6×factor，factor = bounds.width/vis.width；round cap/join；箭头头部 ±25° 长 3×线宽；矩形归一化）；③ 提示条（P9：drawLabel 先例 18 形态，底部居中，文本 = 工具名 · hint.bar / copied；asyncAfter + stale 守卫）。绘制顺序 ①→②→③。
  - `resetCursorRects` → `.crosshair`（先例 :161–163）。
  - 时序 static（先例 18 形态）：`hintAutoHideDelay = 4.0` / `toolSwitchRevealDelay = 2.0` / `copiedFeedbackDelay = 1.5`（P9）。
- [ ] **Step 4 · `ZoomItSession.swift`**（P14/P2/P5/P6 逐字）：`@MainActor final class ZoomItSession: ObservableObject`——无 @Published；`hotKey` 第四实例（P2，init 沿先例 2 形态 → `startZoom()`）；`startZoom()`：isBusy 双守卫 → 光标屏（先例 12）→ TCC 预检（P6：preflight false → request，false 则日志 + isBusy = false + return）→ 隐藏 `NSApp.windows.filter { $0.isVisible }` → `DispatchQueue.main.async` → `ZoomItCapture.captureScreen`（nil → 恢复 + 日志 + isBusy = false + return）→ 建覆盖窗（P7 配置全套 + contentView = 视图（onDismiss = `{ [weak self] in self?.dismiss() }`，onCopy = `{ [weak self] in guard let self, let image else ... ; self.copyToPasteboard(image) }`）→ `orderFrontRegardless` + `makeKeyAndOrderFront(nil)` + `makeFirstResponder(view)`）→ 恢复隐藏窗（orderFrontRegardless）→ isBusy = false；`dismiss()` 幂等（先例 9：contentView = nil → orderOut → close → 置 nil）；`copyToPasteboard(_:)` = `NSPasteboard.general.clearContents()` + `writeObjects([image])`。
- [ ] **Step 5 · `ZoomItWindowView.swift`**（P13：先例 17 三行形态逐字镜像 MouseUtilsWindowView——描述 `.font(.body)` → 按钮 `zoomit.action.start` `.controlSize(.large)` + `.borderedProminent` action `{ zoomIt.startZoom() }` → 热键提示 `.font(.caption)` + `.foregroundStyle(.secondary)` → `.padding(16)`）。
- [ ] **Step 6 · build 双绿门**：`xcodegen generate` → `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar build CODE_SIGNING_ALLOWED=NO` + `... build-for-testing ...` → 双 SUCCEEDED，**零新增 warning**（对 Step 1 基线差值 = 0；`appintentsmetadataprocessor warning:` 排除）。**无单测**（SwiftUI/AppKit/SCK 不可钉——LightSwitch T2 / Hosts T3 / MouseUtils T2 先例；行为由 T3 全量门 + GUI 验收覆盖）。
- [ ] **Step 7 · commit**：`feat(zoomit): app 层捕获 + 覆盖窗 + session + 窗口视图（build 双绿）`（heredoc；只含本任务 4 文件）。

## Task 3 · 接线收口（注册 TDD flip + scene/路由/钩子 + 本地化 + 冒烟）

**Files:**
- Modify: `Tests/HandyBarKitTests/ModuleRegistryTests.swift`（+1 测试）
- Modify: `Sources/HandyBarKit/Modules/BuiltInModules.swift`（+ZoomItModule + 头部注释）
- Modify: `Sources/HandyBar/App/HandyBarApp.swift`（@StateObject + scene + 钩子 + 头部注释）
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`（路由 +1）
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（+10 键）
- Modify: `UITests/HandyBarUITests/SmokeUITests.swift`（+1 钩子测试，只写不跑）

**Interfaces:**
- Consumes：T2 `ZoomItSession` / `ZoomItWindowView`；先例 13 接线管线全套。
- Produces：无（收口任务）。

- [ ] **Step 1 · TDD flip RED**：`ModuleRegistryTests.swift` 追加（mouseutils 测试之后）：
  ```swift
  func test_zoomit_is_available_phase3() {
      let z = ModuleRegistry(modules: BuiltInModules.all).module(id: "zoomit")
      XCTAssertEqual(z?.availability, .available); XCTAssertEqual(z?.roadmapPhase, 3)
  }
  ```
  本任务无新增文件（仅修改既有文件）→ 无需 xcodegen → `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests/ModuleRegistryTests CODE_SIGNING_ALLOWED=NO` → 预期 **1 失败**（`module(id: "zoomit")` = nil）。
- [ ] **Step 2 · flip GREEN**：`BuiltInModules.swift`——`ZoomItModule` struct（P12 五属性）+ `all` 数组追加 `ZoomItModule()`（MouseUtilsModule 之后）+ 头部注释同步（P12 措辞）→ 同 Step 1 测试命令 → ModuleRegistryTests 全绿（12 条）。
- [ ] **Step 3 · scene + session + 钩子**：`HandyBarApp.swift`——① `@StateObject private var zoomIt = ZoomItSession()`（:39 mouseUtils 之后，注释沿 P14 语义：app 生命周期持有者，关窗不断言）；② Window scene（mouse-utils scene :198 之后）：`Window(LocalizedStringKey("window.zoomit.title"), id: "zoomit") { ZoomItWindowView().environmentObject(zoomIt) }` + `.defaultSize(width: 360, height: 220)` + 注释（P13）；③ 钩子（:294 mouse-utils 钩子之后）：`HANDBAR_OPEN_ZOOMIT == "1"` → logger 行 + `ModuleWindow.open(id: "zoomit", via: openWindow)`；④ 头部注释钩子清单（:236 之后）补 `HANDBAR_OPEN_ZOOMIT=1`。
- [ ] **Step 4 · 路由**：`HandyBarPanelView.swift` `moduleWindowRouting`（:96 mouse-utils 条目之后）追加 `"zoomit": "zoomit",`。
- [ ] **Step 5 · 本地化 10 键**：`Localizable.xcstrings` 用 edit 工具按 §0.3 表 + 先例 14 锚点/Xcode 格式插入（`module.zoomit.title` 中段 1 处；`window.zoomit.title` + `zoomit.*` 8 键 = 文件末尾 9 处；`"comment"` + `"extractionState": "manual"` + 双 `translated`）→ `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` → **`OK: 192 key(s), all have en, zh-Hans`** → `git diff --stat` 核验**纯追加**（零既有键变动；若 Xcode 提取器噪音再现 → 语义 diff 判读后还原）。
- [ ] **Step 6 · 冒烟（只写不跑）**：`SmokeUITests.swift` mouse-utils 测试（:334）之后追加 `test_launch_hook_opens_zoomit_window`（先例 16 形态）：`HANDBAR_OPEN_ZOOMIT=1` + `AppleLanguages (en)` → 按钮 `app.buttons["Start zoom"]` / `app.buttons["开始放大"]` `waitAnyExistence(timeout: 15)` → 标题谓词 `title == 'ZoomIt'`（en/zh 同形单谓词）`waitForExistence(timeout: 5)`。**不执行**（执行环境 = owner GUI 会话人工验收，沿先例）。
- [ ] **Step 7 · 全量门**：build 双绿（build + build-for-testing，零新增 warning）→ 全量 `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO`（安静协议）→ **293 executed / 1 skipped / 0 failures**（P17；perf 门红 → 安静窗口单独重跑再定性）。
- [ ] **Step 8 · commit**：`feat(zoomit): 接线收口——注册 flip + scene/路由/钩子 + xcstrings 10 键 + 冒烟`（heredoc；含本任务 6 文件）。

---

## 执行顺序与依赖

T1 → T2 → T3 严格顺序（T2 消费 T1 几何常量/函数；T3 scene/钩子消费 T2 session/视图，flip 消费 BuiltInModules）。每任务独立 commit；T1/T3 带测试门，T2 带 build 双绿门。全部收口后 = owner GUI 验收（设计 §9 十项清单）→ finishing-a-development-branch（owner 停止点）。

## 风险与已知坑

- **一个 runloop turn 无 WindowServer 硬保证**（先例 8 如实记录）→ 自身窗口入镜实证不达标时升级手段 = 加大等待/多次 yield，**不改捕获引擎**（PowerOCR :31 先例）。
- **sharingType `.none` 不尊重**（先例 7 SDK 核实）→ hide/restore 为自捕获排除唯一路径，勿尝试设 `.none`。
- **TCC 首跑需二次触发**（L6）+ 未签名 app TCC 按构建漂移（L1）→ 诚实披露，GUI 验收项 8 覆盖。
- **Secure input 抑制热键投递**（L5）→ 密码框安全输入期间 ⌥⇧Z 可能无效，按钮不受影响；首次实跑校正。
- **滚轮方向**：钉 `scrollingDeltaY > 0 = 放大`——若 owner 机体感相反 → GUI 反馈，改一行符号。
- **坐标翻转是头号风险**（先例 11 注释原文）→ Kit round-trip 测试钉死语义；app 层两套绘制路径（ctx 变换 / imageToView 逐点）独立实现，禁止叠加第二次翻转。
- **闭包成环**：session → window → view → 闭包 → session 必须 weak self（先例 9 契约）；提示条 asyncAfter 同样 weak self + stale 守卫。
- **isBusy 释放路径**：捕获失败/无屏/TCC 拒绝/正常展示后全部释放——漏一条 = 后续触发永久忽略（P2）。
- **xcstrings 提取器噪音三形态**（键序重排/stale 误标/comment 回写）→ 语义 diff 后还原 HEAD；headless build 不重写（本计划全程 headless 插入，噪音预期不出现）。
- **perf 门负载敏感** → WARN-CONTAMINATED ≠ FAIL-REGRESSION，安静窗口单独重跑定性（既有留档教训：主代理消息生成 = 本地推理负载源，全量跑期间零产出）。
- **空格 keyDown repeat**：幂等置位 isPanning = true，无副作用；keyUp 解除。
- **既有 build warning 基线 2 条**（PowerRename/ImageResizer fileManager Sendable）→ 判读以差值为准（T2 Step 1 实跑记录）。