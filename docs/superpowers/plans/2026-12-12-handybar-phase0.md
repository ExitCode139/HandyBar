# HandyBar Phase 0（地基）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 构建 HandyBar 菜单栏壳 + 模块系统 + 设置 + Sparkle 更新骨架 + CI/测试骨架，收口在无签名、可运行、全部非 ML 测试绿的 .app，为 Phase 1 Core ML 放大器锁定接口与 fixture。

**Architecture:** xcodegen 生成 Xcode 工程，四 target：`HandyBar`（MenuBarExtra 壳，薄 UI）、`HandyBarKit`（模块系统/设置/引擎协议，可单测）、`HandyBarKitTests`、`HandyBarUITests`。业务逻辑全在 Kit；唯一第三方依赖 Sparkle；String Catalog 中英双语；CI 在 GitHub Actions `macos-14`（arm64）跑 build + 单测。

**Tech Stack:** Swift 5.10+、macOS 14+、SwiftUI MenuBarExtra、xcodegen、Sparkle 2（SPM）、XCTest/XCUITest、Python 3（stdlib-only 脚本）。

**Spec:** `docs/superpowers/specs/2026-12-12-handybar-design.md`（§4 架构、§5.3 命名规则、§5.5 Phase 0、§5.6 UI 标准、§6 测试、§9 决策）

## Global Constraints

- 仅 Apple Silicon、macOS 14.0+（`MACOSX_DEPLOYMENT_TARGET=14.0`，`ARCHS=arm64`）。
- 许可 MIT：仓库根 `LICENSE` 为 MIT 全文；第三方依赖 Phase 0 仅 Sparkle。
- Bundle ID `com.exitcode139.handybar`；输出文件名前缀 `_handybar_`（本阶段锁定，Phase 1 使用）。
- Phase 0 不签名：CI 用 `CODE_SIGNING_ALLOWED=NO`；签名+公证为独立后补里程碑。
- Day 1 中英双语：`Localizable.xcstrings` 含 en + zh-Hans；UI 不硬编码字符串；CI 跑 key 对等检查。
- TDD：每任务 写失败测试 → 实现 → 绿 → commit；commit 小步。

## File Structure

```
HandyBar/
├── project.yml                    # xcodegen 单一事实源（targets/依赖/签名设置）
├── LICENSE                        # MIT
├── .github/workflows/ci.yml
├── scripts/check_localization.py  # en/zh key 对等检查（CI 步骤）
├── scripts/make-fixtures.py       # 合成 fixture（stdlib-only，许可干净）
├── Sources/HandyBar/              # app 壳（薄 UI）
│   ├── App/HandyBarApp.swift      # @main + MenuBarExtra
│   ├── App/HandyBarPanelView.swift# 主面板（模块列表）
│   ├── App/SettingsView.swift     # 设置窗口
│   └── Resources/Localizable.xcstrings
├── Sources/HandyBarKit/
│   ├── Modules/ToolModule.swift       # 协议 + 枚举
│   ├── Modules/ModuleRegistry.swift   # 注册/分组/查询
│   ├── Modules/BuiltInModules.swift   # 内置模块清单
│   ├── Settings/SettingsStore.swift   # ObservableObject + UserDefaults
│   ├── Updates/UpdateChecking.swift   # 可注入更新协议（Sparkle 缝）
│   ├── Upscale/UpscaleEngine.swift    # 引擎协议
│   ├── Upscale/OutputNaming.swift     # _handybar_ 命名规则
│   └── Upscale/MockUpscaleEngine.swift# Core Image 确定性放大（ML 前基线）
├── Tests/HandyBarKitTests/        # 单测
└── UITests/HandyBarUITests/       # UI 冒烟
```

## Review Focus

1. 计划中模块（availability=.planned）点击无响应或显示空白 → 必须渲染为置灰 + 阶段标签（钉在 T2）。
2. zh-Hans 漏译静默回退 en，用户无感知 → CI 脚本对等两语言 key 集（钉在 T1/T2）。
3. 设置改完重启丢失（UserDefaults suite 配错）→ 持久化测试（钉在 T3）。
4. 无签名构建下 Sparkle 自动更新弹错误框 → `autoUpdate` 默认 false，骨架不主动检查（钉在 T4）。
5. CI 跑在 x86_64 runner 掩盖 arm64-only 问题 → workflow 钉 `runs-on: macos-14`（arm64）+ 构建设置锁 ARCHS（钉在 T1）。

---

### Task 1: 工程脚手架 + CI + 许可 + 本地化基建

**Files:**
- Create: `project.yml`、`LICENSE`、`.github/workflows/ci.yml`、`scripts/check_localization.py`、`Sources/HandyBar/Resources/Localizable.xcstrings`

**Interfaces:**
- Produces: Xcode 工程（scheme `HandyBar`/`HandyBarKit`）；`scripts/check_localization.py`（CI 步骤）；xcstrings catalog（en + zh-Hans）。

- [ ] **Step 1: 写 `project.yml`（xcodegen 单一事实源）**

```yaml
name: HandyBar
options:
  bundleIdPrefix: com.exitcode139
  deploymentTarget: { macOS: "14.0" }
settings:
  base:
    ARCHS: arm64
    MACOSX_DEPLOYMENT_TARGET: "14.0"
    CODE_SIGNING_ALLOWED: NO
targets:
  HandyBar:
    type: application
    platform: macOS
    sources: [Sources/HandyBar]
    settings: { base: { PRODUCT_BUNDLE_ID: com.exitcode139.handybar } }
  HandyBarKit:
    type: framework
    platform: macOS
    sources: [Sources/HandyBarKit]
  HandyBarKitTests:
    type: bundle.unit-test
    platform: macOS
    sources: [Tests/HandyBarKitTests]
    dependencies: [{ target: HandyBarKit }]
```

UI tests target 在 T6 追加。

- [ ] **Step 2: `xcodegen generate` + 构建冒烟**

Run: `xcodegen generate && xcodebuild -project HandyBar.xcodeproj -scheme HandyBar build CODE_SIGNING_ALLOWED=NO`
Expected: BUILD SUCCEEDED（空 target 可先加 `@main` 占位 app）。

- [ ] **Step 3: `LICENSE`** = MIT 全文，版权行 `Copyright (c) 2026 HandyBar Contributors`。

- [ ] **Step 4: `Localizable.xcstrings`** seed：key `app.name`，en=`HandyBar`、zh-Hans=`HandyBar`。后续任务只通过 catalog 加 key，不硬编码。

- [ ] **Step 5: `scripts/check_localization.py`**

签名：`python3 scripts/check_localization.py <xcstrings路径>`；解析 JSON `strings`，对每个 key 要求 `localizations` 同时含 `en` 与 `zh-Hans`；缺失即打印缺译 key 并 `exit 1`。

- [ ] **Step 6: `.github/workflows/ci.yml`**

```yaml
name: CI
on: [push, pull_request]
jobs:
  build-test:
    runs-on: macos-14   # arm64
    steps:
      - uses: actions/checkout@v4
      - run: brew install xcodegen
      - run: xcodegen generate
      - run: xcodebuild -project HandyBar.xcodeproj -scheme HandyBar build CODE_SIGNING_ALLOWED=NO
      - run: xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO
      - run: python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings
```

- [ ] **Step 7: 本地跑 Step 2 + Step 5 验证，commit**：`git commit -m "chore: scaffold xcodegen project, MIT license, CI, localization infra"`

---

### Task 2: 模块系统 + 主面板（TDD）

**Files:**
- Create: `Sources/HandyBarKit/Modules/ToolModule.swift`、`ModuleRegistry.swift`、`BuiltInModules.swift`
- Create: `Sources/HandyBar/App/HandyBarApp.swift`、`HandyBarPanelView.swift`
- Test: `Tests/HandyBarKitTests/ModuleRegistryTests.swift`

**Interfaces:**
- Produces（后续任务依赖的精确签名）：

```swift
public protocol ToolModule: Sendable {
  var id: String { get }            // "image-upscaler" / "awake" / ...
  var titleKey: String { get }      // "module.<id>.title"
  var category: ModuleCategory { get }
  var roadmapPhase: Int { get }     // 1 = v1 锚点；2..4 = 路线图
  var availability: ModuleAvailability { get }
}
public enum ModuleCategory: String, CaseIterable, Sendable { case productivity, utilities, system }
public enum ModuleAvailability: Equatable, Sendable { case available, planned }
public struct ModuleRegistry: Sendable {
  public init(modules: [ToolModule])
  public var all: [ToolModule] { get }
  public func module(id: String) -> ToolModule?
  public func grouped() -> [(category: ModuleCategory, modules: [ToolModule])]
}
public enum BuiltInModules { public static let all: [ToolModule] }
```

`BuiltInModules.all` = `image-upscaler`（.available, phase 1, category utilities，面板置顶高亮）+ 6 个 planned（phase 2）：`awake`、`color-picker`、`power-rename`、`image-resizer`（productivity）、`power-ocr`、`light-switch`（utilities）。

- [ ] **Step 1: 写失败测试 `ModuleRegistryTests.swift`**

```swift
final class ModuleRegistryTests: XCTestCase {
  func test_upscaler_is_available_phase1() {
    let u = ModuleRegistry(modules: BuiltInModules.all).module(id: "image-upscaler")
    XCTAssertEqual(u?.availability, .available); XCTAssertEqual(u?.roadmapPhase, 1)
  }
  func test_planned_modules_marked() {
    let reg = ModuleRegistry(modules: BuiltInModules.all)
    for id in ["awake", "color-picker", "power-rename", "image-resizer", "power-ocr", "light-switch"] {
      XCTAssertEqual(reg.module(id: id)?.availability, .planned, id)
      XCTAssertGreaterThanOrEqual(reg.module(id: id)?.roadmapPhase ?? 0, 2)
    }
  }
  func test_grouped_covers_every_module() {
    let reg = ModuleRegistry(modules: BuiltInModules.all)
    XCTAssertEqual(reg.grouped().reduce(0) { $0 + $1.modules.count }, BuiltInModules.all.count)
  }
}
```

- [ ] **Step 2: 跑测试验证 FAIL**：`xcodebuild test ... -only-testing:HandyBarKitTests/ModuleRegistryTests` → expected: cannot find type 'ToolModule'。

- [ ] **Step 3: 实现三个 Kit 文件**（签名如上；`grouped()` 按 `ModuleCategory.allCases` 顺序，跳过空组）。

- [ ] **Step 4: 跑测试验证 PASS。**

- [ ] **Step 5: 壳 UI**：`HandyBarApp` = `MenuBarExtra("HandyBar", systemImage: "sparkles")` + `HandyBarPanelView`：按 `grouped()` 渲染分组；`.planned` 行置灰 + 尾标 `Phase N`（交互稿屏 1）；标题 `Text(LocalizedStringKey(titleKey))`；xcstrings 补 7 个 `module.*.title` key（en+zh）。

- [ ] **Step 6: 构建冒烟 + `check_localization.py` 绿 + commit**：`feat: module system with registry and menu bar panel`

---

### Task 3: 设置存储 + 设置窗口（TDD）

**Files:**
- Create: `Sources/HandyBarKit/Settings/SettingsStore.swift`、`Sources/HandyBar/App/SettingsView.swift`
- Test: `Tests/HandyBarKitTests/SettingsStoreTests.swift`

**Interfaces:**
- Produces:

```swift
public final class SettingsStore: ObservableObject {
  public init(userDefaults: UserDefaults = .standard)
  @Published public var launchAtLogin: Bool    // 默认 false
  @Published public var showMenuBarIcon: Bool  // 默认 true
  @Published public var autoUpdate: Bool       // 默认 false（无签名构建）
}
```

UserDefaults keys：`settings.launchAtLogin` / `settings.showMenuBarIcon` / `settings.autoUpdate`。

- [ ] **Step 1: 写失败测试 `SettingsStoreTests.swift`**

```swift
final class SettingsStoreTests: XCTestCase {
  func test_defaults() {
    let d = UserDefaults(suiteName: "test.defaults.\(UUID().uuidString)")!
    let s = SettingsStore(userDefaults: d)
    XCTAssertFalse(s.launchAtLogin); XCTAssertTrue(s.showMenuBarIcon); XCTAssertFalse(s.autoUpdate)
  }
  func test_persistence_across_instances() {
    let name = "test.persist.\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    SettingsStore(userDefaults: d).showMenuBarIcon = false
    XCTAssertFalse(SettingsStore(userDefaults: d).showMenuBarIcon)
    d.removePersistentDomain(forName: name)
  }
}
```

- [ ] **Step 2: 跑测试验证 FAIL（cannot find type 'SettingsStore'）。**
- [ ] **Step 3: 实现 `SettingsStore`**（didSet 写回 UserDefaults；init 读取，缺省用默认值）。
- [ ] **Step 4: 跑测试验证 PASS。**
- [ ] **Step 5: 设置窗口 UI**：`SettingsView`（`Settings` scene 或 toolbar 按钮开窗，交互稿屏 3 三组）；`MenuBarExtra` 用 `isInserted:` 绑定 `showMenuBarIcon`；`launchAtLogin` 变更时 `SMAppService.mainApp.register()/unregister()`（try? 忽略，失败仅日志）；xcstrings 补 key（en+zh）。
- [ ] **Step 6: 构建冒烟 + commit**：`feat: settings store and settings window`

---

### Task 4: Sparkle 更新骨架（可注入缝）

**Files:**
- Modify: `project.yml`（SPM 依赖 `https://github.com/sparkle-project/Sparkle`，`from: "2.6.0"`）
- Create: `Sources/HandyBarKit/Updates/UpdateChecking.swift`、`Sources/HandyBar/Updates/SparkleUpdater.swift`
- Test: `Tests/HandyBarKitTests/UpdateControllerTests.swift`

**Interfaces:**
- Produces:

```swift
public protocol UpdateChecking: Sendable { func checkForUpdates() }
public final class UpdateController: ObservableObject {
  public init(checker: UpdateChecking)
  public func checkNow()   // 透传 checker.checkForUpdates()
}
// app target:
final class SparkleUpdater: UpdateChecking { func checkForUpdates() /* SUUpdater.shared().checkForUpdates(nil) */ }
```

骨架约束（Review Focus #4）：Info.plist **不写** `SUEnableAutomaticChecks`；`autoUpdate` 开关仅持久化；Sparkle 真正启用（appcast+签名）留到签名里程碑。

- [ ] **Step 1: 写失败测试 `UpdateControllerTests.swift`**：`FinalChecker` 记录调用次数；断言 `UpdateController(checker: final)` 构造后调用数仍为 0（骨架不主动检查，钉 Review Focus #4）；`checkNow()` → 记录 +1。
- [ ] **Step 2: 跑测试验证 FAIL。**
- [ ] **Step 3: 实现 `UpdateChecking` + `UpdateController`。**
- [ ] **Step 4: 跑测试验证 PASS。**
- [ ] **Step 5: 接线**：`project.yml` 加 Sparkle 依赖 → `xcodegen generate`；`SparkleUpdater` 实现协议；主面板 footer「检查更新…」与设置页同一行均调 `UpdateController.checkNow()`（注入点：`HandyBarApp.init` 构造 `SparkleUpdater()`）。
- [ ] **Step 6: 构建冒烟（Sparkle 编译进 app）+ commit**：`feat: sparkle update skeleton behind injectable seam`

---

### Task 5: UpscaleEngine 协议 + MockUpscaleEngine + 输出命名 + 合成 fixture（TDD）

**Files:**
- Create: `Sources/HandyBarKit/Upscale/UpscaleEngine.swift`、`OutputNaming.swift`、`MockUpscaleEngine.swift`、`scripts/make-fixtures.py`、`Fixtures/gradient_64.png`
- Test: `Tests/HandyBarKitTests/OutputNamingTests.swift`、`MockUpscaleEngineTests.swift`

**Interfaces:**
- Produces（Phase 1 Core ML 引擎将实现同一协议）：

```swift
public enum UpscaleError: Error { case unsupportedFormat(URL) }
public protocol UpscaleEngine: Sendable {
  var id: String { get }   // "mock" / Phase 1: "coreml-x4plus" 等
  func upscale(input: URL, scale: Int, modelID: String, output: URL) async throws -> URL
}
public enum OutputNaming {
  // /tmp/photo.png, 4, "x4plus", "png" → /tmp/photo_handybar_4x_x4plus.png
  public static func outputURL(for input: URL, scale: Int, modelID: String, targetFormat: String) -> URL
}
public struct MockUpscaleEngine: UpscaleEngine { public init() }
// 实现：ImageIO 解码（不支持格式抛 .unsupportedFormat）→ Core Image CILanczosScaleTransform → 按 targetFormat 写出
```

命名规则（spec §5.3）：`<去扩展名原名>_handybar_<scale>x_<modelID>.<targetFormat>`，同目录。

- [ ] **Step 1: 写失败测试 `OutputNamingTests.swift`**

```swift
func test_output_naming() {
  let out = OutputNaming.outputURL(for: URL(fileURLWithPath: "/tmp/photo.png"), scale: 4, modelID: "x4plus", targetFormat: "png")
  XCTAssertEqual(out.lastPathComponent, "photo_handybar_4x_x4plus.png")
}
func test_output_naming_other_format() {
  let out = OutputNaming.outputURL(for: URL(fileURLWithPath: "/tmp/a.jpeg"), scale: 2, modelID: "x4v3", targetFormat: "webp")
  XCTAssertEqual(out.lastPathComponent, "a_handybar_2x_x4v3.webp")
}
```

- [ ] **Step 2: 跑测试验证 FAIL → 实现 `OutputNaming` → PASS。**
- [ ] **Step 3: 写失败测试 `MockUpscaleEngineTests.swift`**：内嵌一个自製 1×1 合法 PNG（base64 常量，许可干净）写入临时文件；`MockUpscaleEngine().upscale(input:scale:4)` → 输出 4×4（CGImageSource 读尺寸断言）；`.txt` 输入 → 抛 `.unsupportedFormat`。
- [ ] **Step 4: 跑测试验证 FAIL → 实现 `MockUpscaleEngine` → PASS。**
- [ ] **Step 5: `scripts/make-fixtures.py`**（stdlib-only PNG 写入器，签名 `python3 scripts/make-fixtures.py <outdir>`，生成 64×64 对角渐变 `gradient_64.png`）；运行生成并提交 `Fixtures/gradient_64.png`（Phase 1 parity/golden 用）。
- [ ] **Step 6: 构建冒烟 + commit**：`feat: upscale engine protocol, mock engine, output naming, fixtures`

---

### Task 6: UI 冒烟测试 + Phase 0 收口

**Files:**
- Create: `UITests/HandyBarUITests/SmokeUITests.swift`
- Modify: `project.yml`（追加 `HandyBarUITests` bundle.ui-testing target，依赖 `HandyBar`）

**Interfaces:** 消费 T2 面板（分组列表、置顶高亮 `图片放大器`、planned 尾标 `Phase 2`）。

- [ ] **Step 1: 写 UI 冒烟测试**：launch app → `app.menuBars` 找到标识为 HandyBar 的 status item → 点击 → 断言面板含 `图片放大器`（或 en `Image Upscaler`）与至少一个 `Phase 2` 尾标。
- [ ] **Step 2: `xcodegen generate` + 本地跑**：`xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarUITests CODE_SIGNING_ALLOWED=NO` → PASS。
- [ ] **Step 3: 收口验证（全绿清单，全过才算 Phase 0 完成）**：

```bash
xcodegen generate
xcodebuild -project HandyBar.xcodeproj -scheme HandyBar build CODE_SIGNING_ALLOWED=NO
xcodebuild test ... -only-testing:HandyBarKitTests
xcodebuild test ... -only-testing:HandyBarUITests
python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings
```

- [ ] **Step 4: commit**：`test: UI smoke test; phase 0 convergence green`

---

## Self-Review 记录

- 覆盖：壳（T2/T3）、模块系统（T2）、设置（T3）、Sparkle 骨架（T4）、CI/测试骨架（T1/T6）、Mock 引擎+fixture（T5）、本地化（T1）、MIT（T1）、无签名（Global Constraints）。无缺口。
- Review Focus 钉测试：#1→T2 registry 测试；#2→T1 脚本进 CI；#3→T3 持久化测试；#4→T4「init 不调用 checker」断言；#5→T1 workflow `runs-on: macos-14` + ARCHS 锁。
