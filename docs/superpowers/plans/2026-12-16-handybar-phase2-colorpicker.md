# ColorPicker 取色器 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 上线第二个 A 级 PowerToys 模块「取色器」——全局热键 `⌥⇧C` → 准星 + loupe → 点击取色 → `#RRGGBB`（原始像素值）入剪贴板 + 32 条历史调色板（独立窗口，去重置顶、可清空、持久化）；部署目标随模块提到 macOS 15.0；首个 TCC（屏幕录制）模块，权限拦截走 NSAlert 诚实引导。

**Architecture:** 沿 awake 全套先例——Kit 协议缝（`ColorCaptureEngine` + Mock，区域捕获）+ @MainActor 控制器状态机 + 独立窗口视图；真捕获 `SCScreenshot`、Carbon 热键、覆盖窗留在 app target。Kit 零 App 依赖可单测。

**Tech Stack:** Swift/SwiftUI + ScreenCaptureKit（SCScreenshot，macOS 15.0+）+ Carbon RegisterEventHotKey + UserDefaults。

**Spec:** `docs/superpowers/specs/2026-12-16-handybar-phase2-colorpicker-design.md`（owner 批准，`69f77e2`）

## Global Constraints

- 双语硬门：`scripts/check_localization.py` 全绿；本计划新增 7 键（84 → 91，清单逐字见 Task 6）。
- Kit（`Sources/HandyBarKit/`）零 App/AppKit 依赖进入纯逻辑（RGBA/CapturedRegion/ColorHex/Store/Controller 全部可单测）；NSColor/NSImage 等只在 app target。
- 零外涉：Upscale/perf/SettingsStore/Sparkle/注册表其他条目零触碰。
- 部署目标 14.0 → **15.0**（owner 拍板）：`project.yml` 两处 + `xcodegen generate` 重生成；**每次新增 Swift 文件后必须重生成再 build**（xcodeproj 不入库）。
- 分支 `phase2-colorpicker`（HEAD `69f77e2`）就地实施；勿切分支、勿 push、勿合并。
- A1：权限被拒不进覆盖层、不伪造色值；`⌥⇧C` 注册失败诚实日志不静默。
- xcstrings 提交前必须处于干净基线（重提取噪音 `git checkout --` 还原后仅加新键）。

## Review Focus

1. **坐标系翻转**：CG 截屏缓冲 y 向下、SwiftUI/AppKit 窗口 y 向上——loupe 取样与点击像素换算是最易错位处；钉死 `CapturedRegion` 原点语义（CG 屏幕坐标，y 向下）+ 派生函数以行主序索引，UI 层换算单点集中。
2. **SCScreenshot API 实态**：计划给的是草图；实现时必须按 awake T2 先例查 SDK 头文件核实真名/签名再写（`macOS 15` SCScreenshot 系列），不符以 SDK 为准并记录偏差。
3. **热键冲突**：`RegisterEventHotKey` 失败（返回事件被吞/err）→ 日志如实记录，不崩溃不静默换键（键位固定是设计裁决）。
4. **历史去重置顶**：同色重复取 → 移除旧位插最前 + 持久化；32 上限截断；重启（新实例读同一 UserDefaults）保留。
5. **权限流三分支**：authorized → 进覆盖层；denied → NSAlert（去系统设置/取消），覆盖层不出现；授权后未重启 → 系统仍视 denied（如实，重启提示已覆盖）。
6. **覆盖窗焦点**：不抢 Key window（非激活面板级别/样式），ESC/右键/点击后窗口全部销毁不漏屏。

---

### Task 1: 部署目标提到 15.0

**Files:**
- Modify: `project.yml`（`deploymentTarget` + `MACOSX_DEPLOYMENT_TARGET` 两处 14.0 → 15.0）
- Regenerate: `HandyBar.xcodeproj`（xcodegen，不入库）

**Interfaces:** 无接口变化；纯工程配置。

- [ ] **Step 1:** `project.yml` 两处 `14.0` → `15.0`（含注释注明 owner 拍板日期与理由：SCScreenshot 15.0+ API）。
- [ ] **Step 2:** `xcodegen generate` → `xcodebuild build -scheme HandyBar CODE_SIGNING_ALLOWED=NO` → SUCCEEDED。
- [ ] **Step 3:** 提交：`chore: 部署目标 14.0 → 15.0（ColorPicker SCScreenshot 15.0+ API，owner 拍板）`

### Task 2: Kit 协议层——RGBA / CapturedRegion / ColorHex / 引擎协议 + Mock（TDD）

**Files:**
- Create: `Sources/HandyBarKit/ColorPicker/ColorCaptureEngine.swift`
- Create: `Sources/HandyBarKit/ColorPicker/MockColorCaptureEngine.swift`
- Test: `Tests/HandyBarKitTests/ColorHexTests.swift`、`Tests/HandyBarKitTests/CapturedRegionTests.swift`

**Interfaces（钉死，全部 public）:**

```swift
public struct RGBA: Hashable, Sendable { public let r, g, b, a: UInt8 }
// 值语义；不做色彩管理（设计 §7.5 原始值裁决），无转换函数。

public enum ColorPickerError: Error, Equatable { case captureFailed, permissionDenied }

public struct CapturedRegion: Sendable {
    public let pixels: [RGBA]   // 行主序，count == width*height；CG 语义 y 向下
    public let width: Int
    public let height: Int
    public let originX: Int     // 区域左上角在所在屏幕的 CG 像素坐标
    public let originY: Int
    public func pixel(x: Int, y: Int) -> RGBA?  // 越界 → nil；index = y*width+x
}

public enum ColorHex {
    public static func string(from rgba: RGBA) -> String  // "#RRGGBB" 大写，# 前缀
}

public protocol ColorCaptureEngine {
    var isAuthorized: Bool { get }                       // CGPreflightScreenCaptureAccess 语义
    func captureRect(x: Int, y: Int, width: Int, height: Int, screen: Int) -> CapturedRegion?
    // 屏幕坐标（CG，y 向下）矩形；失败/越界 → nil。screen = NSScreen 索引（0 起）。
}
```

- [ ] **Step 1（RED）:** 写 `ColorHexTests`（`#FF8800`/`#000000`/`#FFFFFF`/alpha 不参与/大写）与 `CapturedRegionTests`（合法索引、四边越界 nil、count≠width*height 的构造由 Mock 侧防御）→ `xcodebuild test` 看红。
- [ ] **Step 2（GREEN）:** 实现上述四件 + `MockColorCaptureEngine`（可配置 `authorized`、可配置返回区域/nil；记录最近一次 captureRect 参数供断言）→ 全绿。
- [ ] **Step 3:** `xcodegen generate` → 全量 `HandyBarKitTests` 绿。
- [ ] **Step 4:** 提交：`feat(kit): ColorPicker 协议层——RGBA/CapturedRegion/ColorHex/引擎协议 + Mock（TDD）`

### Task 3: Kit——ColorHistoryStore（TDD）

**Files:**
- Create: `Sources/HandyBarKit/ColorPicker/ColorHistoryStore.swift`
- Test: `Tests/HandyBarKitTests/ColorHistoryStoreTests.swift`

**Interfaces（钉死）:**

```swift
@MainActor public final class ColorHistoryStore: ObservableObject {
    public static let maxEntries = 32
    @Published public private(set) var entries: [RGBA]  // 最新在前
    public init(userDefaults: UserDefaults = .standard) // 读 key "colorpicker.history"
    public func add(_ rgba: RGBA)   // 同值去重置顶（按 RGBA 相等）；截断至 32；立即持久化
    public func clear()             // 清空 + 持久化；空时调用安全（幂等）
}
```

持久化编码：`["#RRGGBB", ...]` 字符串数组（JSON，`UserDefaults` key `colorpicker.history`）。

- [ ] **Step 1（RED）:** `ColorHistoryStoreTests`——空态；add 最新在前；同值去重置顶；第 33 条截断最旧；clear 幂等；**新实例读同一 suite UserDefaults 保留**（重启语义）→ 看红。
- [ ] **Step 2（GREEN）:** 实现 → 全绿。
- [ ] **Step 3:** 提交：`feat(kit): ColorHistoryStore——32 上限/去重置顶/清空/UserDefaults 持久化（TDD）`

### Task 4: Kit——ColorPickerController 状态机（TDD）

**Files:**
- Create: `Sources/HandyBarKit/ColorPicker/ColorPickerController.swift`
- Test: `Tests/HandyBarKitTests/ColorPickerControllerTests.swift`

**Interfaces（钉死）:**

```swift
@MainActor public final class ColorPickerController: ObservableObject {
    public enum PickResult: Equatable { case entering, permissionDenied }
    @Published public private(set) var isPicking = false
    public let history: ColorHistoryStore

    public init(engine: ColorCaptureEngine, history: ColorHistoryStore,
                copy: @escaping (String) -> Void)
    public static func live() -> ColorPickerController  // SCScreenCaptureEngine + 标准 Pasteboard（app 侧工厂，见 Task 6 接线注记）

    public func requestPicking() -> PickResult
    // .permissionDenied：isPicking 保持 false、无历史/复制副作用（D1 preflight 拦截）；
    // .entering：isPicking = true；重入（isPicking 时再调）→ no-op 返回 .entering。

    public func commit(_ rgba: RGBA)   // 仅 isPicking 时生效：copy(ColorHex) + history.add + isPicking=false
    public func cancel()               // isPicking=false，无副作用；非 picking 调用安全
}
```

`live()` 工厂放 app target（依赖 SCScreenCaptureEngine/NSPasteboard）——Kit 侧 `live()` 不存在，控制器 init 注入。

- [ ] **Step 1（RED）:** `ColorPickerControllerTests`（Mock 引擎 + 记录用 copy 闭包）——denied → `.permissionDenied` 且无副作用；authorized → `.entering` + isPicking；picking 中 commit → copy 调用值 = `"#RRGGBB"` + 历史入册 + isPicking=false；非 picking commit/cancel → 安全 no-op；重入防护；cancel 不入册 → 看红。
- [ ] **Step 2（GREEN）:** 实现 → 全绿。
- [ ] **Step 3:** 提交：`feat(kit): ColorPickerController——preflight 拦截/取色提交/取消状态机（TDD）`

### Task 5: App——真捕获 + 热键 + 覆盖窗（loupe）

**Files:**
- Create: `Sources/HandyBar/ColorPicker/SCScreenCaptureEngine.swift`
- Create: `Sources/HandyBar/ColorPicker/HotKeyRegistrar.swift`
- Create: `Sources/HandyBar/ColorPicker/PickerOverlayWindow.swift`

**Interfaces:**
- `SCScreenCaptureEngine: ColorCaptureEngine`——**实现前按 awake T2 先例查 SDK 头文件核实 SCScreenshot 真名/签名**（草图：`SCScreenshot` 相关 capture API，区域截图 → CGImage → 像素缓冲 → `CapturedRegion`，CG y 向下语义直通）；`isAuthorized` = `CGPreflightScreenCaptureAccess()`。
- `HotKeyRegistrar`——Carbon `RegisterEventHotKey(keyCode: 8 /*kVK_ANSI_C*/, modifiers: option+shift)`；handler 回调闭包注入；注册失败 → `Logger` 错误级日志（Review Focus 3）；`uninstall()` 幂等。
- `PickerOverlayWindow`——每屏一个透明 borderless NSWindow（`.screenSaver` 级、非激活、不抢 Key window）；系统准星光标；`mouseMoved` → 光标周围小区域（builder 定尺寸，草图 21×21pt）经引擎捕获 → loupe 放大绘制 + hex 实时文本（键 `colorpicker.mode.hint` 一行提示）；左键 → 中心像素经 `controller.commit`；ESC/右键 → `controller.cancel`；退出即销毁全部窗口。

- [ ] **Step 1:** SDK 头文件核实记录（真名/签名写进代码注释，仿 IOPMAwakeEngine 先例）。
- [ ] **Step 2:** 三件实现 → `xcodegen generate` → build SUCCEEDED。
- [ ] **Step 3:** 提交：`feat(app): SCScreenCaptureEngine + Carbon 热键 ⌥⇧C + 准星覆盖窗（loupe）`

### Task 6: 接线——调色板窗口 + 路由/钩子/模块 available + 本地化 + UI 冒烟

**Files:**
- Create: `Sources/HandyBar/ColorPicker/ColorPaletteWindow.swift`
- Modify: `Sources/HandyBar/App/HandyBarApp.swift`（Scene `Window(id: "color-picker")` + `@StateObject colorPicker` + 热键注册于 app 启动 + `HANDBAR_OPEN_COLORPICKER` 钩子）
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`（路由字典 + `"color-picker": "color-picker"`）
- Modify: `Sources/HandyBarKit/Modules/BuiltInModules.swift`（planned → available）
- Modify: `Tests/HandyBarKitTests/ModuleRegistryTests.swift`（available 钉）
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（+7 键）
- Modify: `UITests/HandyBarUITests/SmokeUITests.swift`（冒烟用例，只写不跑）
- Modify: 设计文档回填（实施记录节）

**本地化 7 键（逐字，字典序插入）:**

| key | en | zh-Hans |
|---|---|---|
| `colorpicker.error.permission.cancel` | `Cancel` | `取消` |
| `colorpicker.error.permission.message` | `HandyBar needs Screen Recording permission to read pixels from the screen. Grant it in System Settings, then restart HandyBar.` | `HandyBar 需要「屏幕录制」权限才能读取屏幕像素。请在系统设置中授权，然后重启 HandyBar。` |
| `colorpicker.error.permission.openSettings` | `Open System Settings` | `去系统设置` |
| `colorpicker.mode.hint` | `Click to copy · Esc to cancel` | `点击复制 · Esc 取消` |
| `colorpicker.palette.clear` | `Clear` | `清空` |
| `colorpicker.palette.empty` | `No colors yet. Press ⌥⇧C anywhere to pick one.` | `还没有取色。随时按 ⌥⇧C 取一个。` |
| `window.color-picker.title` | `Color Picker` | `取色器` |

comment 沿仓库惯例（英文一句）。`module.color-picker.title` 已存在，不动。

- [ ] **Step 1（TDD）:** `ModuleRegistryTests` 改钉 color-picker available → 看红 → `BuiltInModules` 改 → 绿。
- [ ] **Step 2:** xcstrings 干净基线还原 → 插 7 键 → `check_localization.py` → `OK: 91 key(s)`。
- [ ] **Step 3:** `ColorPaletteWindow`（色块网格 builder 定列数；点击 = copy 重放 + 高亮闪烁；清空按钮；空态文案）+ app 接线全套（controller 注入 `live` 依赖、热键注册、路由、钩子、`NSApp.activate` 沿 awake 先例）。权限 denied 路径：热键回调 → `.permissionDenied` → NSAlert（message/openSettings/cancel 三键；openSettings → `NSWorkspace.shared.open` 屏幕录制隐私面板 URL）。
- [ ] **Step 4:** UI 冒烟用例 `test_launch_hook_opens_colorpicker_window`（`HANDBAR_OPEN_COLORPICKER=1` → 面板/窗口断言沿 awake 用例形状）。
- [ ] **Step 5:** `xcodegen generate` → build + 全量 `HandyBarKitTests` + `scripts` 全绿 → git status 守卫 → 提交：`feat: ColorPicker 接线——调色板窗口/路由/钩子/模块 available/本地化 7 键/UI 冒烟`
- [ ] **Step 6（控制器职责）:** owner GUI 验收（清单在收口时出：热键实感、TCC 引导全链路、loupe、历史去重/重启保留、多屏）。

---

## 收尾（控制器职责）

- 全分支终审（fresh reviewer）→ owner GUI 验收 → 合并/push（owner 停止点，沿 ①②③④ 模式）。
- 递延对账：PowerOCR 复用本模块的 TCC 引导 + SCScreenshot 基建（设计时引用，不预做）。

## Self-Review 记录

- 规格覆盖：G1（T5/T6）、G2（T3/T6）、G3（T4 preflight + T6 NSAlert）、G4（T6）；D1-D5 全落点；§9 builder 决策全部留在计划内 builder 层（loupe 尺寸/网格列数/hex 大写已定）。无缺口。
- 类型一致：`commit(_ rgba:)` 与覆盖窗中心像素派生对接；`ColorHex.string` 单一出处（commit 与调色板点击共用）；键表 7 键与 D5 估数（~12）差异 = 定稿收窄（module 键已存在 + 清空确认取消 + 无 toast）。
- 比例：6 任务与 awake（6 任务）体量对齐；T1 独立小任务因影响全工程构建，单独提交隔离。