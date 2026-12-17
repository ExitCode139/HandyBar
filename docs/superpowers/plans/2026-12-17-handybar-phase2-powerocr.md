# PowerOCR 屏幕文字识别 Implementation Plan

**Goal:** 上线第三个 A 级 PowerToys 模块「PowerOCR」——全局热键 `⌥⇧O` → 全屏框选覆盖窗 → **拖拽框选** → 识别中态（轻提示）→ Vision 端上识别 → 文本入剪贴板 + 32 条文本历史（独立窗口，去重置顶、点击重复制、可清空）；ESC/右键取消；零新增权限（录屏 TCC 已随 ColorPicker 引入）。

**Architecture:** 沿 ColorPicker 全套先例（approach A 独立框选覆盖窗 + 模式复用）——Kit 协议缝（`OCREngine` + Mock + `cgImage` 纯函数 + `TextHistoryStore` + @MainActor 控制器状态机）+ app target Vision 真识别 / NSPanel 框选覆盖窗 / 文本历史窗口；捕获引擎 `ColorCaptureEngine` + `SCScreenCaptureEngine` **零改动复用**；唯一共享文件改动 = `HotKeyRegistrar` 泛化（设计 D6）。Kit 零 App 依赖可单测。

**Tech Stack:** Swift/SwiftUI + Vision（`VNRecognizeTextRequest`，zh-Hans+en）+ ScreenCaptureKit（复用）+ Carbon RegisterEventHotKey（泛化实例）+ UserDefaults。

**Spec:** `docs/superpowers/specs/2026-12-17-handybar-phase2-powerocr-design.md`（owner 批准，`f20f096`）

## Global Constraints

- 双语硬门：`scripts/check_localization.py` 全绿；本计划新增 **5 键（91 → 96，清单逐字见 Task 6）**；权限引导复用 `colorpicker.error.permission.*` 三键（设计 §9 键数最省裁决——命名债务如实注释）。
- Kit（`Sources/HandyBarKit/`）零 App/AppKit 依赖进入纯逻辑（OCREngine/Mock/OCRImage/Store/Controller 全部可单测）；Kit 新增 `import CoreGraphics`（系统框架，零 App 依赖）；Vision/NSPanel/NSPasteboard 只在 app target。
- 零外涉：ColorPicker/Awake/Upscaler 行为**一行不动**——唯一例外 = `HotKeyRegistrar` 泛化（D6，Task 1 隔离提交）。Upscale/perf/SettingsStore/Sparkle/注册表其他条目零触碰。
- 分支 `phase2-powerocr`（HEAD `f20f096`，设计文档已提交）就地实施；勿切分支、勿 push、勿合并。部署目标 15.0 不再动。
- A1 诚实：捕获失败/无文本/识别失败 → Logger 如实记录 + 关窗，**绝不伪造文本、绝不写空串进剪贴板**；热键注册失败诚实日志不静默。
- xcstrings 提交前必须处于干净基线（重提取噪音 `git checkout --` 还原后仅加新键）。
- **每次新增 Swift 文件后必须 `xcodegen generate` 再 build**（xcodeproj 不入库）。
- 命令基线：build = `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug build`；定向测试 = `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS' -only-testing:HandyBarKitTests/<类名>`；全量 KitTests 仅收口跑（~20 min，TileProcessorMemoryTests 门）；localization = `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings`；脚本单测 = `python3 -m unittest discover -s Tests/Scripts`（103 条）。
- owner GUI 验收范围：热键/拖框/Vision 实感（中英各一段)/多屏/自捕获排除实证（D2）；CI 只覆盖 Kit 单测 + build + 双语 + 脚本。

## Review Focus

1. **坐标链**：拖拽矩形（视图坐标 y 向上）→ 归一化 → CG 全局点（y 向下）→ `captureRect`；钳制到**起点所在屏幕** CG frame；跨屏选区只取起点屏（设计 §7.1）。最易错位处——换算单点集中，复用 `OverlayCoordinates`（同模块，零改动）。
2. **自捕获排除（D2 正确性问题，非视觉调优）**：覆盖窗压暗/选区渲染绝不能进入它触发的捕获。主路径 `NSWindow.sharingType = .none`（SDK 头文件核实 SCScreenshotManager/SCStream 是否尊重）；不可行 → 捕前隐藏/捕后恢复 fallback（builder 设计接线并记录）；`excludingWindows` 路径**排除**（需改捕获引擎 = 违反 approach A）。owner GUI 最终实证。
3. **Vision SDK 实态**：`VNRecognizeTextRequest` 属性名（recognitionLanguages/recognitionLevel/usesLanguageCorrection）、async perform 可用性、`topCandidates(1)` ——**头文件为准，不凭记忆**（SCScreenshot 15.2+ 教训）；核实记录写进代码注释。
4. **CGImage 字节语义**：8bpc RGBA、32bpp、alpha last **非预乘**；字节精确往返测试为仲裁（Task 2）。
5. **识别中态 + 代令牌**：重入全程拦截；ESC/取消 → 代令牌作废 → 迟到结果丢弃（不复制不入册）；无文本路径关窗零副作用。
6. **热键泛化字节级不变**：ColorPicker 实例同组合（⌥⇧C/"HBPK"/id 1）同 handler 语义；OCR 新实例 ⌥⇧O/"HBOC"/id 2；主线程安装/卸载、`uninstall()` 幂等、失败诚实日志。
7. **重复制单一写入路径**：`PowerOCRSession.copyToPasteboard`（控制器 copy 闭包与历史窗口点击共用——沿 ColorPickerSession 先例）。

---

### Task 1: HotKeyRegistrar 泛化（D6，唯一共享改动）

**Files:**
- Modify: `Sources/HandyBar/ColorPicker/HotKeyRegistrar.swift`（文件留在 ColorPicker 目录——设计 §4 裁决）
- Modify: `Sources/HandyBar/App/HandyBarApp.swift`（仅 ColorPickerSession 构造调用点一行）

**Interfaces（钉死）:**

```swift
init(keyCode: Int, modifiers: Int, signature: UInt32, id: UInt32)
```

- 实例存储 `hotKeyID: EventHotKeyID` / `keyCode` / `modifiers`；`install`/`uninstall` 语义不变（重复安装告警 no-op、失败回滚、幂等 uninstall、C handler 无捕获）。
- **C 闭包 id 校验改实例化**：现闭包引用静态 `HotKeyRegistrar.hotKeyID`——泛化后 `HandlerBox` 携带 `signature`/`id`，C 闭包经 box 校验（保持无捕获）。
- Logger category `"ColorPicker"` → `"HotKey"`（logger 随泛化改名）；失败日志参数化（带 signature/id，不再硬编码 "⌥⇧C" 文案）。
- 调用点钉值：
  - ColorPickerSession：`HotKeyRegistrar(keyCode: kVK_ANSI_C, modifiers: optionKey | shiftKey, signature: 0x4842504b /* "HBPK" */, id: 1)`——行为字节级不变。
  - PowerOCR（Task 5/6 消费）：`HotKeyRegistrar(keyCode: kVK_ANSI_O /* 0x1F */, modifiers: optionKey | shiftKey, signature: 0x48424F43 /* "HBOC" */, id: 2)`。

- [ ] **Step 1:** 泛化改动（init 参数化 + box 携 id + 日志参数化）。
- [ ] **Step 2:** ColorPickerSession 调用点改显式参数（唯一 ColorPicker 侧触碰）。
- [ ] **Step 3:** build SUCCEEDED + `git diff` 仅这两个文件 + xcstrings 无变化（守卫）。⌥⇧O 系统冲突核对 = builder 注记（无系统默认冲突；注册失败路径本就诚实日志——运行时实证归 Task 6 owner 验收）。

### Task 2: Kit 协议层——OCRError / OCREngine / OCRImage / Mock（TDD）

**Files:**
- Create: `Sources/HandyBarKit/PowerOCR/OCREngine.swift`
- Create: `Sources/HandyBarKit/PowerOCR/MockOCREngine.swift`
- Create: `Tests/HandyBarKitTests/OCREngineTests.swift`
- Create: `Tests/HandyBarKitTests/CapturedRegionToCGImageTests.swift`

**Interfaces（钉死，全部 public）:**

```swift
import CoreGraphics

public enum OCRError: Error, Equatable {
    case captureFailed        // 捕获/CGImage 转换失败（控制器侧判定）
    case recognitionFailed    // 识别失败（引擎抛错/控制器映射，A1 诚实错误）
}

// 识别引擎测试缝（沿 ColorCaptureEngine 先例；无 Sendable 约束——控制器
// MainActor Task 内调用，Vision async perform 自身不阻塞调用方；并发形态
// 如 Swift 6 严格检查报错按错最小处理并记录偏差）。
public protocol OCREngine {
    func recognize(_ image: CGImage) async throws -> String
}

// CapturedRegion（行主序 RGBA，CG y 向下）→ CGImage 纯函数。
// 构造语义（草图，SDK 头文件核实后定稿并记录注释——Review Focus 4）：
// 8bpc RGBA / 32bpp / bytesPerRow = width*4 / bitmapInfo = alpha last
// **非预乘**；CGBitmapContextCreate（或 CGImageCreate）+ makeImage。
// width/height ≤ 0 → nil。字节精确往返测试为仲裁。
public enum OCRImage {
    public static func cgImage(from region: CapturedRegion) -> CGImage?
}

// Mock 测试缝（沿 MockColorCaptureEngine 先例）：
public final class MockOCREngine: OCREngine {
    public var result: String = ""        // 成功返回的识别文本
    public var error: Error? = nil        // 非 nil → recognize 抛出
    public var delay: Duration? = nil     // 模拟慢识别（识别中态/取消丢弃测试）
    public private(set) var lastImage: CGImage?  // 最近一次 recognize 入参
    public init() {}
}
```

- [ ] **Step 1（RED）:** 写 `OCREngineTests`（mock 行为）+ `CapturedRegionToCGImageTests`：
  - mock：默认 result 空串；配置 result 原样返回；配置 error 抛出；`lastImage` 记录且尺寸 = 捕获区域宽高。
  - `cgImage`：尺寸匹配（2×3 区域 → width 2 height 3）；**字节精确往返**（已知像素图案 → cgImage → 同布局 CGBitmapContext 画回 → 逐字节相等——仲裁测试）；空区域（width/height ≤ 0）→ nil；alpha 保留（a=0 像素往返仍 a=0，RGB 不被预乘清零）。
  - 运行定向测试 → 失败（类型不存在）。
- [ ] **Step 2（GREEN）:** 实现 OCRError/OCREngine/OCRImage/MockOCREngine → `xcodegen generate` → 定向测试全绿。
- [ ] **Step 3:** SDK 核实记录写进 `OCRImage.cgImage` 注释（构造 API 真名/签名/bitmapInfo 常量）；提交 `feat(powerocr): Kit 识别协议缝——OCREngine/Mock/OCRImage 纯函数（TDD）`。

### Task 3: Kit——TextHistoryStore（TDD）

**Files:**
- Create: `Sources/HandyBarKit/PowerOCR/TextHistoryStore.swift`
- Create: `Tests/HandyBarKitTests/TextHistoryStoreTests.swift`

**Interfaces（钉死——镜像 ColorHistoryStore 全套语义）:**

```swift
@MainActor public final class TextHistoryStore: ObservableObject {
    public static let maxEntries = 32
    @Published public private(set) var entries: [String] = []   // 最新在前，无重复
    public init(userDefaults: UserDefaults = .standard)          // init 即读取（重启语义）
    public func add(_ text: String)    // 精确字符串去重置顶 + 截断 + 立即持久化
    public func clear()                // 清空 + 持久化；幂等
}
```

- 持久化：JSON `[String]`，UserDefaults key **`powerocr.history`**。防御解码沿先例：缺失/非 JSON → 空，绝不 crash；解码时同步去重 + 截断。**store 不做内容校验**（文本域无 hex 式合法性——空白守卫在控制器，设计 D2）。
- [ ] **Step 1（RED）:** `TextHistoryStoreTests`（每测试唯一 suite UserDefaults，沿 ColorHistoryStoreTests 先例）：上限 32 截断；最新在前；同文本去重置顶；清空幂等；重启（新实例同 suite）保留；防御解码（垃圾数据 → 空；含重复/超限数据解码后去重+截断）。运行 → 失败。
- [ ] **Step 2（GREEN）:** 实现 → 定向测试全绿 → 提交 `feat(powerocr): TextHistoryStore——32 上限/去重置顶/清空/持久化（TDD）`。

### Task 4: Kit——OCRPickerController 状态机（TDD）

**Files:**
- Create: `Sources/HandyBarKit/PowerOCR/OCRPickerController.swift`
- Create: `Tests/HandyBarKitTests/OCRPickerControllerTests.swift`

**Interfaces（钉死）:**

```swift
@MainActor public final class OCRPickerController: ObservableObject {
    public enum PickResult: Equatable { case entering, permissionDenied }
    @Published public private(set) var isPicking = false
    @Published public private(set) var isRecognizing = false      // 识别中态（设计 D1.6）
    public let history: TextHistoryStore

    public init(captureEngine: ColorCaptureEngine, ocrEngine: OCREngine,
                history: TextHistoryStore, copy: @escaping (String) -> Void)

    public func requestPicking() -> PickResult
    // preflight 沿 ColorPicker：guard !isPicking && !isRecognizing → no-op 返回
    // .entering（重入全程拦截，识别中态同样拦截——D1.6）；引擎 isAuthorized 假
    // → .permissionDenied（零副作用，A1）；否则 isPicking = true → .entering。

    public func submit(x: Int, y: Int, width: Int, height: Int, screen: Int)
    // guard isPicking && !isRecognizing else return
    // ① 同步捕获（主线程先例）：captureEngine.captureRect → nil →
    //    Logger(captureFailed) + isPicking = false（关窗，零副作用）
    // ② OCRImage.cgImage(from:) → nil → 同①
    // ③ isRecognizing = true；recognitionGeneration += 1；Task { @MainActor:
    //    try await ocrEngine.recognize(image) → apply(generation:…) }
    //    （识别经引擎 async 路径挂起，不阻塞主线程——Review Focus 5）
    // apply：guard generation == recognitionGeneration else return（取消作废——
    //   迟到结果丢弃）；成功且 trimmed 为空 → Logger(noText) + 双 false（不复制
    //   不入册——A1）；成功非空 → copy(**原始未 trim 文本**) + history.add(原文)
    //   + 双 false；抛错 → Logger(recognitionFailed) + 双 false（A1 不伪造）。

    public func cancel()
    // 双 false + recognitionGeneration += 1（作废迟到结果）；零副作用；空闲调用安全
}
```

- 失败日志：Kit 内 `Logger(subsystem: "com.exitcode139.handybar", category: "PowerOCR")`（os 框架，零 App 依赖）。
- [ ] **Step 1（RED）:** `OCRPickerControllerTests`（沿 ColorPickerControllerTests 结构：suite defaults + MockColorCaptureEngine + MockOCREngine + 记录型 copy 闭包；异步等待 = XCTestExpectation + `$isPicking` sink——摘要钉的确定性模式）：
  1. preflight 拒绝 → `.permissionDenied` + isPicking false + 零副作用 + `lastImage` nil（引擎从未被调用）；
  2. 授权 → `.entering` + isPicking true + 零副作用；
  3. picking 中重入 → no-op；
  4. happy path：requestPicking → mock 区域 + result "Hello 世界" → submit → 等待 isPicking false → copied == ["Hello 世界"] + history 入册 + isRecognizing false；
  5. **复制原文未 trim**：result "  Hello\nWorld  " → copied/history 逐字含空白（空白判定仅 trimmed）；
  6. 纯空白 result（"  \n  "）→ 零复制零入册 + 关窗；
  7. 空串 result → 同上；
  8. 捕获失败（mock result nil）→ submit → isPicking false + 零副作用；
  9. 识别抛错 → 双 false + 零副作用；
  10. **识别中取消丢弃**：mock delay 0.5s + result "late" → submit → 立即 cancel() → 双 false → 等过 delay → copied/history 仍空（代令牌丢弃迟到结果）；
  11. 识别中重入拦截：delay mock → submit → requestPicking → no-op（isRecognizing 保持 true）→ 完成后双 false；
  12. submit 非 picking 态 no-op；cancel 空闲调用安全。
  - 运行定向测试 → 失败。
- [ ] **Step 2（GREEN）:** 实现控制器 → 定向测试全绿 → 提交 `feat(powerocr): OCRPickerController 状态机——preflight/框选提交/识别中态/代令牌取消（TDD）`。

### Task 5: App——VisionOCREngine + RegionSelectOverlayWindow（SDK 核实先行）

**Files:**
- Create: `Sources/HandyBar/PowerOCR/VisionOCREngine.swift`
- Create: `Sources/HandyBar/PowerOCR/RegionSelectOverlayWindow.swift`

**Interfaces:**
- `VisionOCREngine: OCREngine`（app target，非隔离类）——`VNRecognizeTextRequest`：`recognitionLanguages = ["zh-Hans", "en"]`、`recognitionLevel = .accurate`、`usesLanguageCorrection = true`；结果按 Vision 返回顺序逐行 `topCandidates(1).first?.string`，行间 `\n` 合并（设计 D2——合并职责在引擎）。**Step 1 强制：SDK 头文件核实属性真名/async perform 签名/观察结果取法，核实记录写进代码注释（SCScreenshot 15.2+ 教训：头文件为准）。**
- `RegionSelectOverlayWindow: NSPanel`——**全套镜像 PickerOverlayWindow**（owner 验收定案形态）：`.nonactivatingPanel` + `canBecomeKey = true` + `hidesOnDeactivate = false` + `.screenSaver` 级 + 透明 borderless、每屏一个、`collectionBehavior` 同款、`isReleasedWhenClosed = false`。**新增：`sharingType = .none`（D2 自捕获排除主路径——Step 1 SDK 核实 SCScreenshotManager/SCStream 尊重性；不尊重 → 捕前隐藏/捕后恢复 fallback，builder 设计接线并记录；`excludingWindows` 排除——改捕获引擎违反 approach A）。** 光标 = `NSCursor.crosshair`（设计 D1.2）。
- `RegionSelectOverlayView`——拖拽框选（无 loupe/hex，比取色覆盖窗简）：
  - mouseDown 记起点 → mouseDragged 更新选区矩形 → mouseUp：归一化（视图坐标 y 向上 → minX/minY/w/h）→ **低于最小阈值 8pt（钉值；builder 按手感微调须记录）→ 重置回 idle（不识别不退出——builder 决策，设计 D1.5「视为误触」）**；否则 → 进入识别中视觉态 + 经注入闭包 `onSubmit(x, y, width, height, screen)` 调控制器（`MainActor.assumeIsolated` 桥接，沿 onPick 先例）。
  - 坐标换算单点集中：视图点 → window.frame → AppKit 全局 → `OverlayCoordinates.cgPoint`（复用，零改动）；矩形钳制到**起点所在屏幕** CG frame（`OverlayCoordinates.cgFrame(of:)`；跨屏取起点屏——设计 D1.7/§7.1）；Int 取整 + 钳制沿 ColorPicker performCapture 先例。
  - 识别中视觉态：mouseUp 后鼠标事件忽略（含右键——同走取消）；选区矩形保持绘制；**延迟 0.3s（钉值）才画「识别中…」提示**（键 `powerocr.recognizing`，drawLabel 模式；避免快识别一闪——owner 拍板 B 的延迟语义）。关窗由会话 isPicking 观察驱动（识别完即走）。
  - ESC（视图 keyDown + 双 monitor 全套镜像）/ 右键 → `requestCancel`（= onCancel + dismiss，沿 cancelPicking 路径）。
- `RegionSelectOverlayController`——镜像 PickerOverlayController：`init(onSubmit:onCancel:)`（无 engine——覆盖窗不捕获，捕获在控制器）；`show()` 幂等（`guard !isShowing`）+ 逐屏建窗 + 光标所在面板 `makeKeyAndOrderFront` + firstResponder 重申 + **不 NSApp.activate**（owner 四轮定案）+ ESC 双 monitor；`dismiss()` 幂等 + 摘 monitor + 释放视图。无 seedInitialCapture（无 loupe）。

- [ ] **Step 1:** 双 SDK 核实记录（Vision 属性/async perform；sharingType 尊重性）写进代码注释；若 sharingType 不可行 → fallback 接线方案定稿并记录。
- [ ] **Step 2:** 两件实现 → `xcodegen generate` → build SUCCEEDED。
- [ ] **Step 3:** 提交 `feat(powerocr): Vision 真识别 + 框选覆盖窗（拖拽选区/识别中提示/自捕获排除）`。（无单测缝——Carbon/NSPanel/Vision 均 app target，沿 ColorPicker Task 5 先例：build + owner GUI 实证。）

### Task 6: 接线——文本历史窗口 + 路由/钩子/模块 available + 本地化 5 键 + UI 冒烟（TDD flip）

**Files:**
- Create: `Sources/HandyBar/PowerOCR/TextHistoryWindow.swift`
- Modify: `Sources/HandyBarKit/Modules/BuiltInModules.swift`（PowerOCRModule → `.available`）
- Modify: `Tests/HandyBarKitTests/ModuleRegistryTests.swift`（flip 钉）
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`（路由 +1）
- Modify: `Sources/HandyBar/App/HandyBarApp.swift`（@StateObject ×2 + Window scene + 钩子）
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（+5 键）
- Modify: `UITests/HandyBarUITests/SmokeUITests.swift`（冒烟用例只写不跑）

**钉值与语义:**
- `TextHistoryWindow`——镜像 ColorPaletteWindow：@EnvironmentObject TextHistoryStore；ScrollView 列表（最新在前）；行 = plain button，截断预览 `.lineLimit(2)`，**点击 = 重复制完整原文**（`PowerOCRSession.copyToPasteboard` 单一写入路径）+ 高亮确认（@State `recopied: String?`——镜像调色板 recopied 高亮语义，去重保证文本唯一可作身份）；清空按钮仅有条目时出现（无确认——沿 owner 裁决）；空态文案键。窗口 360×480（钉值：调色板同宽、文本行略高——设计 D3 builder 定）。
- `PowerOCRSession`（镜像 ColorPickerSession）：`init(controller: OCRPickerController)`（覆盖窗不捕获——无需 engine 参数）；`onSubmit/onCancel` 闭包 `MainActor.assumeIsolated` + weak 捕获（无环先例）；`controller.$isPicking` sink → `overlay.dismiss()`；热键 ⌥⇧O 实例（Task 1 参数）+ `handleHotKey`（.entering → show()；.permissionDenied → `showPermissionAlert`——**复用 `colorpicker.error.permission.*` 三键** + `CGRequestScreenCaptureAccess` 登记 + Privacy_ScreenCapture URL，全套镜像 ColorPickerSession；注释如实记录键复用 = 命名债务）；`nonisolated static func copyToPasteboard(_:)`（4 行镜像——commit 路径与历史窗口共用）。
- App 接线：`let ocrVision = VisionOCREngine()` + `let ocrHistory = TextHistoryStore()` + `OCRPickerController(captureEngine: colorEngine /* 复用同一 SCScreenCaptureEngine 实例——无状态捕获引擎，ColorPicker 先例 */, ocrEngine: ocrVision, history: ocrHistory, copy: { PowerOCRSession.copyToPasteboard($0) })` + `PowerOCRSession(controller:)`；`Window(id: "power-ocr")` scene + `.defaultSize(width: 360, height: 480)`；`HANDBAR_OPEN_POWEROCR=1` 钩子（镜像 COLORPICKER 钩子：openWindow + NSApp.activate）。
- 路由：`moduleWindowRouting["power-ocr"] = "power-ocr"`。
- **本地化 5 键（91 → 96，全部 `extractionState: "manual"`，注释仿调色板键）：**

| 键 | en | zh-Hans |
|---|---|---|
| `window.power-ocr.title` | Power OCR | 文字识别 |
| `powerocr.history.empty` | No text yet. Press ⌥⇧O anywhere to capture some. | 还没有识别文本。随时按 ⌥⇧O 框选识别。 |
| `powerocr.history.clear` | Clear | 清空 |
| `powerocr.mode.hint` | Drag to select text · Esc to cancel | 拖拽框选文字 · Esc 取消 |
| `powerocr.recognizing` | Recognizing… | 识别中… |

（设计 D5 估 ~8 键定稿收窄 = 权限 3 键复用 + `module.power-ocr.title` 已存在——键数最省裁决。）

- [ ] **Step 1（RED）:** ModuleRegistryTests 加 `test_powerocr_is_available_phase2`（.available + phase 2）+ planned 列表移除 "power-ocr" → 定向运行 → 失败。
- [ ] **Step 2（GREEN）:** BuiltInModules 翻 `.available` → 定向测试 5/5 绿（沿 ColorPicker T6 flip 先例）。
- [ ] **Step 3:** TextHistoryWindow + PowerOCRSession + App 接线 + 路由 + 钩子 + xcstrings 5 键（干净基线核验：先 `git checkout --` 还原重提取噪音再仅加新键）+ 冒烟用例（`HANDBAR_OPEN_POWEROCR=1` + 空态/Clear 签名元素，镜像 COLORPICKER 用例——只写不跑，owner GUI 会话人工验收）。
- [ ] **Step 4:** `xcodegen generate` → build SUCCEEDED → localization 96 键全绿 → 脚本单测 103 OK → 提交 `feat(powerocr): 接线——文本历史窗口/路由/钩子/模块 available/本地化 5 键/UI 冒烟`。

---

## 收尾（控制器职责）

- 逐任务 review（requesting-code-review）→ 全分支终审（fresh reviewer）→ fix wave + 定向 re-review → owner GUI 验收清单（收口时出：⌥⇧O 热键实感、拖框识别中英各一段、识别中提示、ESC/右键取消、历史重复制/清空/重启保留、多屏各框一次、**自捕获排除实证**）→ 合并/push（owner 停止点，沿 ①②③④⑤ 模式）。
- 递延对账：`ColorCaptureEngine` 命名债务（设计 §7.6，改名递延不触碰）；最小阈值/提示延迟/窗口尺寸若 builder 微调 → 实施记录如实记载。

## Self-Review 记录

- 规格覆盖：G1（T4/T5）、G2（T3/T6）、G3（T4 preflight + T6 alert 复用）、G4（T6）；D1-D6 全落点；§9 builder 决策已在计划内钉值（阈值 8pt/延迟 0.3s/窗口 360×480/共享 sharingType 主路径/权限键复用/⌥⇧O 核对归注记）；测试策略表 §5 逐行对应 T2-T4/T6。无缺口。
- 类型一致：`submit(x:y:width:height:screen:)` ↔ 覆盖窗 onSubmit 闭包 ↔ `captureRect` 坐标契约（CG 点 y 向下）；copy 原文未 trim ↔ 空白判定 trimmed ↔ 历史完整原文（§7.5）；5 键表与 D5 估数差异 = 定稿收窄（权限复用 + module 键已存在）。
- 比例：6 任务与 ColorPicker（6 任务）/awake 体量对齐；T1 共享改动独立小任务隔离提交（易 review，D6 唯一例外可见性）。