# ⑮ KeyboardManager 实施计划（Phase 3 B 级压轴）

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 全局 key→key 键位重映射（CGEventTap active filter + Accessibility 权限引导 + Hosts 模式设置窗），BuiltInModules 11→12。

**Architecture:** Kit 层纯映射引擎（RemapRule/RemapTable/ReservedKeys/KeyName/RemapStore，headless XCTest 钉值）+ app 层薄 tap 会话（KeyboardManagerSession：session tap 生命周期/权限轮询/回调 re-enable）+ 设置窗视图（零业务逻辑）+ 标准接线（模块注册/图标/路由/scene/钩子/xcstrings）。

**Tech Stack:** Swift 5 / SwiftUI+AppKit / CGEventTap（CoreGraphics）/ AXIsProcessTrustedWithOptions（ApplicationServices）/ UserDefaults JSON / XCTest。

**Spec:** `docs/superpowers/specs/2026-12-24-handybar-phase3-keyboardmanager-design.md`（裁决 D1–D8 钉死；builder check 报告 `.superpowers/sdd/2026-12-24-handybar-phase3-keyboardmanager/builder-check.md` 含 SDK 行号引用）

## Global Constraints

- 构建全程 `CODE_SIGNING_ALLOWED=NO`（无签名）；**新增任何 Swift 文件后先 `xcodegen generate`**（pbxproj gitignored，`project.yml` 目录 glob 无需改）。
- Kit 层只 `import Foundation`（纯度约束，沿 LauncherFuzzy 先例）；一切可测逻辑进 Kit，app 层薄胶水不单测。
- 三门（每任务收口）：① `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug build CODE_SIGNING_ALLOWED=NO`（零新 warning）② `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` ③ `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests`（基线 306-1S-0F；全套 ~20min 后台无上限 + 日志重定向；`CoreMLPerfTests.test_per_tile_prediction_512` 已知环境 flake，quiet-window 复跑 PASS = 非回归）。
- xcstrings：现 **196 keys 清洁基线**；extractor 噪声（stale 标记等）一律丢弃不入库；新键手动 JSON 插入（字母序位，en + zh-Hans 双份）。
- commit 惯例：中文 conventional commits（`feat(kit):` / `feat(app):` / `feat:` / `docs:` / `test:`）；`.planning/` 与 `.superpowers/` 永不入库。
- 测试命令分层：快循环 `-only-testing:HandyBarKitTests/<新测试类>`（秒级）；每任务 commit 前跑一次全量（后台）。
- TDD：RED→GREEN 严格交替；断言精确值（沿 LauncherFuzzyTests 钉值惯例）。

## Review Focus

spec 暗示但无任务测试覆盖、最可能咬人的输入/条件（每行钉到 owning task）：

1. **keyCode 越界域**（负数 / >127 / Int.max）：`RemapRule.init?` 必须拒绝——T1 Step 1 测试 3 钉死（含边界 0 与 127 合法）。
2. **重复源键**（两条规则同 source）：表内源必须唯一——T1 测试 5/6 钉死（`adding` 与 `init?(validating:)` 双路径）。
3. **持久化坏数据**（UserDefaults 里是垃圾字符串/错类型 JSON）：`loadTable()` 必须回空表不 crash——T1 测试 14 钉死。
4. **自映射**（source==target）：拒绝建规——T1 测试 2 钉死。
5. **down/up 一致性 + 未命中透传**（app 层 tap 回调：keyDown 改了 keyCode 但 keyUp 没改 = 目标 app 卡键；未命中必须 `passUnretained` 透传）：headless 不可测 → **T2 评审重点核对项 + owner GUI 验收 §9-2/3**（不阻塞，但 T2 brief 必须显式要求 implementer 自查）。
6. **启用状态默认关**（安全默认：新装 app 不得自动开始重映射）——T1 测试 15 钉死。

---

### Task 1: Kit 映射引擎（TDD，~15 测）

**Files:**
- Create: `Sources/HandyBarKit/KeyboardManager/RemapRule.swift`
- Create: `Sources/HandyBarKit/KeyboardManager/RemapTable.swift`
- Create: `Sources/HandyBarKit/KeyboardManager/ReservedKeys.swift`
- Create: `Sources/HandyBarKit/KeyboardManager/KeyName.swift`
- Create: `Sources/HandyBarKit/KeyboardManager/RemapStore.swift`
- Create: `Tests/HandyBarKitTests/KeyboardManagerRemapTests.swift`（全部 15 测一个文件）
- Modify: `Sources/HandyBarKit/Modules/BuiltInModules.swift`（+KeyboardManagerModule + 头注释 11→12）
- Modify: `Tests/HandyBarKitTests/ModuleRegistryTests.swift`（+`test_keyboard_manager_is_available_phase3` + `test_no_planned_modules_remain` 注释 11→12 更新）

**Interfaces:**
- Consumes: 无（首任务）。
- Produces（T2/T3 依赖，签名钉死）:

```swift
// RemapRule.swift
public struct RemapRule: Codable, Equatable, Sendable {
    public let sourceKeyCode: Int
    public let targetKeyCode: Int
    /// nil ⇔ 自映射 或 任一 keyCode 越出 0...127（CGEventTypes 虚拟键码域）。
    public init?(sourceKeyCode: Int, targetKeyCode: Int)
}

// RemapTable.swift
public struct RemapTable: Codable, Equatable, Sendable {
    public let rules: [RemapRule]
    /// 非可失败 init（Codable 合成需要）；调用方保证 rules 已验证。
    public init(rules: [RemapRule])
    /// nil ⇔ 存在重复 sourceKeyCode。
    public init?(validating rules: [RemapRule])
    public func lookup(keyCode: Int) -> Int?          // 命中 → targetKeyCode
    public func adding(_ rule: RemapRule) -> RemapTable? // nil ⇔ 重复源
    public func removing(sourceKeyCode: Int) -> RemapTable // 无匹配 → self（Equatable）
    /// 与 ReservedKeys.hotKeyKeyCodes 的交集，升序去重（D6 警告用）。
    public func conflictsWithReservedKeys() -> [Int]
}

// ReservedKeys.swift
public enum ReservedKeys {
    /// HandyBar 内置 Carbon 热键源键：⌥⇧C / ⌥⇧O / ⌥⇧M / ⌥⇧Z / ⌥⇧L
    /// （kVK_ANSI_C=8 / O=31 / M=46 / Z=6 / L=37，Events.h 钉值；
    ///  实例锚点：HandyBarApp.swift HBPK/HBOC、MouseUtilsSession、ZoomItSession、LauncherSession）
    public static let hotKeyKeyCodes: [Int] = [8, 31, 46, 6, 37]
}

// KeyName.swift
public enum KeyName {
    /// keyCode → 显示名（"A"/"1"/"Space"/"Return"…）；未知 → nil（UI 兜底 "KeyCode N"）。
    public static func name(for keyCode: Int) -> String?
}

// RemapStore.swift
public final class RemapStore {
    public static let tableKey = "keyboardmanager.table"     // JSON Data
    public static let enabledKey = "keyboardmanager.enabled" // Bool，默认 false（安全默认，Review Focus 6）
    public init(userDefaults: UserDefaults = .standard)      // 可注入（测试 suite，沿 ColorHistoryStore 先例）
    public func loadTable() -> RemapTable   // 坏数据/缺键 → RemapTable(rules: [])，诚实日志不 crash
    public func saveTable(_ table: RemapTable)
    public var isEnabled: Bool { get nonmutating set }
}

// BuiltInModules.swift（沿既有 struct 形态）
struct KeyboardManagerModule: ToolModule {
    var id: String { "keyboard-manager" }
    var titleKey: String { "module.keyboard-manager.title" }
    var category: ModuleCategory { .system }   // 设计 D5：首个 .system 实例
    var roadmapPhase: Int { 3 }
    var availability: ModuleAvailability { .available }
}
```

- [x] **Step 0: xcodegen 预备**——`xcodegen generate`（新目录尚不存在也可跑；确认 project 可构建基线：`xcodebuild … build CODE_SIGNING_ALLOWED=NO` 可选，T1 末三门覆盖）。

- [x] **Step 1: RED——写 `KeyboardManagerRemapTests.swift`（15 测，全部精确断言）**

测试清单（类名 `KeyboardManagerRemapTests`；UserDefaults 用 `UserDefaults(suiteName: "test.keyboardmanager.\(#function)")` 惯例沿 repo）：

1. `test_valid_rule_accepted`：`RemapRule(sourceKeyCode: 0, targetKeyCode: 26)` 非 nil 且字段回读相等。
2. `test_self_mapping_rejected`：`RemapRule(sourceKeyCode: 8, targetKeyCode: 8)` == nil。
3. `test_out_of_range_rejected`：`(-1, 0)` / `(0, -1)` / `(128, 0)` / `(0, 128)` / `(Int.max, 0)` 全 nil；边界 `(0, 0)` 因自映射 nil、`(0, 127)` 非 nil、`(127, 0)` 非 nil。
4. `test_lookup_hit_and_miss`：表含 `8→26`：`lookup(8) == 26`；`lookup(9) == nil`；空表 `lookup(0) == nil`。
5. `test_adding_duplicate_source_rejected`：`table.adding(RemapRule(sourceKeyCode: 8, targetKeyCode: 26)!)` 在已含源 8 的表上 == nil；不同源添加成功且 `rules.count` +1。
6. `test_validating_init_rejects_duplicate_sources`：`RemapTable(validating: [rule(8→26), rule(8→27)])` == nil；无重复 → 非 nil 且 `rules` 保序。
7. `test_removing_rule`：`removing(sourceKeyCode: 8)` 后 `lookup(8) == nil` 且其余保留；`removing(sourceKeyCode: 99)`（无匹配）返回 Equatable-self。
8. `test_conflicts_with_reserved_keys`：表含源 8 与 6 → `== [6, 8]`（升序去重）；含 8 两次不可能（唯一性）但含 8 → `[8]`；空表 → `[]`；含 0（非保留）→ `[]`。
9. `test_reserved_keys_pinned_values`：`ReservedKeys.hotKeyKeyCodes == [8, 31, 46, 6, 37]`（精确钉值，顺序即声明序）。
10. `test_key_name_letters_and_digits`：`name(for: 0) == "A"`、`name(for: 6) == "Z"`、`name(for: 25) == "9"`、`name(for: 24) == "="`、`name(for: 26) == "7"`、`name(for: 29) == "0"`。（勘误 2026-12-24：初稿 `26 == "="` 系笔误——Events.h `kVK_ANSI_Equal = 0x18 = 24`、`kVK_ANSI_7 = 0x1A = 26`。）
11. `test_key_name_specials`：`name(for: 36) == "Return"`、`name(for: 49) == "Space"`、`name(for: 51) == "Delete"`、`name(for: 53) == "Escape"`、`name(for: 48) == "Tab"`。
12. `test_key_name_unknown_nil`：`name(for: 255) == nil`、`name(for: -1) == nil`、`name(for: 127) == nil`（127 不在表内）。
13. `test_store_json_round_trip`：save 表 `[8→26, 0→26]` → 同 defaults 新 store `loadTable()` Equatable 原表。
14. `test_store_corrupt_data_yields_empty_table`：defaults 写 `"not json"` 字符串到 `tableKey` → `loadTable() == RemapTable(rules: [])`；再写错类型 JSON（`{"rules": "x"}`）同结果。
15. `test_enabled_defaults_false_and_persists`：新 suite `isEnabled == false`；`setEnabled(false→true→false)` 后新 store 实例回读一致。

Registry 测试（同 Step，RED 先行）：
16. `test_keyboard_manager_is_available_phase3`（ModuleRegistryTests.swift，沿 `test_launcher_is_available_phase3` 形态）：`module(id: "keyboard-manager")` 的 `availability == .available` 且 `roadmapPhase == 3`。

- [x] **Step 2: 跑测试确认 RED**

Run: `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar test -only-testing:HandyBarKitTests/KeyboardManagerRemapTests -only-testing:HandyBarKitTests/ModuleRegistryTests 2>&1 | tail -20`
Expected: 编译失败/断言 FAIL（类型未定义 = RED 成立）。

- [x] **Step 3: GREEN——实现 5 个 Kit 文件**（签名见 Interfaces 块；实现要点）
  - `RemapRule.init?`：`guard sourceKeyCode != targetKeyCode, (0...127).contains(sourceKeyCode), (0...127).contains(targetKeyCode) else { return nil }`。
  - `RemapTable`：内部 `rules` 数组保序；`lookup` 线性 `first(where:)`（N 小，钉死语义）；`conflictsWithReservedKeys` = `Set(rules.map(\.sourceKeyCode)).intersection(Set(ReservedKeys.hotKeyKeyCodes)).sorted()`。
  - `KeyName.name(for:)`：静态字典 ~80 项（字母 A-Z = 0-6,7-21 区段按 Events.h；数字键 18-29 按美标布局 1,2,3,4,6,5,=,9,7,-,8,0；符号键 24 "="、27 "-"、30 "]"、33 "["、39 "'"、41 ";"、42 "\"、43 ","、44 "/"、47 "."、50 "`"；特殊键 48 Tab、49 Space、36 Return、51 Delete、53 Escape；方向键 123-126 Left/Down/Right/Up 可加）。**以 Events.h 实际值为准**（`grep -n "kVK_ANSI" $(xcrun --show-sdk-path)/System/Library/Frameworks/Carbon.framework/Frameworks/HIToolbox.framework/Headers/Events.h`——勘误 2026-12-24：初稿 CoreGraphics 路径不存在），测试 10-12 的钉值必须过。
  - `RemapStore`：`loadTable` = `userDefaults.data(forKey:)` → `JSONDecoder().decode(RemapTable.self)` → 失败/nil → `RemapTable(rules: [])` + `Logger` 警告（subsystem `com.exitcode139.handybar`，category `KeyboardManager`）；`saveTable` = `JSONEncoder().encode` → `set(_, forKey:)`；`isEnabled` = `bool(forKey: enabledKey)`（缺省 false 天然）。
  - 全部文件 `import Foundation` only；文件头注释沿 repo 风格（中文，锚点引用设计文档 §4.1）。

- [x] **Step 4: 跑测试确认 GREEN（快循环）**

Run: 同 Step 2 命令（两个测试类）。Expected: 16 测全 PASS。

- [x] **Step 5: 模块注册**——`BuiltInModules.swift` 加 `KeyboardManagerModule`（Interfaces 块钉死）+ `all` 数组 +1 + 头注释更新（"12 modules, all available"，⑮ keyboard-manager 入册句）；`ModuleRegistryTests.test_no_planned_modules_remain` 注释 11→12 同步。`xcodegen generate` 后跑 `ModuleRegistryTests` 全类确认 GREEN。

- [x] **Step 6: 三门全量**——build（零新 warning）/ localization（196 keys 不变，本任务不触 xcstrings）/ Kit 全量后台（预期 **322-1S-0F** = 306 + 15 新测 + 1 registry 测；钉：0 failures）。

- [x] **Step 7: Commit**

```bash
git add Sources/HandyBarKit/KeyboardManager Tests/HandyBarKitTests/KeyboardManagerRemapTests.swift Sources/HandyBarKit/Modules/BuiltInModules.swift Tests/HandyBarKitTests/ModuleRegistryTests.swift
git commit -m "feat(kit): ⑮ KeyboardManager 映射引擎——RemapRule/RemapTable/ReservedKeys/KeyName/RemapStore + 16 测（TDD；模块注册 12 入册 .system）"
```

---

### Task 2: app 层 tap 会话 + 设置窗视图

**Files:**
- Create: `Sources/HandyBar/KeyboardManager/KeyboardManagerSession.swift`
- Create: `Sources/HandyBar/KeyboardManager/KeyboardManagerWindowView.swift`

**Interfaces:**
- Consumes: T1 全部（`RemapRule` / `RemapTable.lookup/adding/removing/conflictsWithReservedKeys` / `ReservedKeys` / `KeyName.name(for:)` / `RemapStore`）。
- Produces（T3 依赖）:

```swift
// KeyboardManagerSession.swift
@MainActor
final class KeyboardManagerSession: NSObject, ObservableObject {
    // 视图消费面（@Published private(set)）：
    @Published private(set) var table: RemapTable
    @Published private(set) var isEnabled: Bool            // 映射总开关（停用 = 摘 tap）
    @Published private(set) var isTrusted: Bool            // AXIsProcessTrusted 轮询镜像
    @Published private(set) var tapRunning: Bool           // tap 实际在跑（权限成功 + enabled）
    @Published private(set) var lastTapError: String?      // tapCreate 返回 nil 时的诚实诊断
    // 命令面：
    func addRule(source: Int, target: Int)                 // 无效/重复 → 静默拒绝（UI 预校验 KeyName+table 后调用）
    func removeRule(source: Int)
    func setEnabled(_ enabled: Bool)                       // 持久化 + tap 拉起/摘除
    func showPermissionAlert()                             // ColorPicker 模板（HandyBarApp.swift:401-427）
}

// KeyboardManagerWindowView.swift
struct KeyboardManagerWindowView: View {
    @EnvironmentObject private var session: KeyboardManagerSession
}
```

- [x] **Step 1: `KeyboardManagerSession.swift`**——tap 引擎（设计 §4.2 钉死）：
  - `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue), callback:, userInfo:)`；userInfo = 无捕获状态盒 class（沿 `HotKeyRegistrar.HandlerBox` 先例，持 session weak + 不可变表快照引用）。
  - 回调（`@convention(c)` 静态函数）：`kCGEventTapDisabledByTimeout` / `kCGEventTapDisabledByUserInput` → `CGEventTapEnable(tap, true)` + 返回原事件（D3 硬性）；keyDown/keyUp → 查表命中 → `CGEventSetIntegerValueField(event, kCGKeyboardEventKeycode, Int64(target))` → `Unmanaged.passUnretained(event)`；未命中 → `Unmanaged.passUnretained(event)` 透传；**down/up 同一条 lookup 路径**（Review Focus 5——评审核对项）。热路径零 I/O 零锁（表 = 不可变快照，`setEnabled`/`addRule` 时重建 tap 或原子换快照——实现自选，评审核对）。
  - runloop：`CFMachPort` → `CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)` → `CGEvent.tapEnable(tap, true)`；停用 = `tapEnable(false)` + `CFRunLoopRemoveSource`（或保 source 只 disable——二选一钉死：disable-only，摘 source 留 teardown）。
  - 权限：`Timer.scheduledTimer` 1s 轮询 `AXIsProcessTrusted()` 镜像 `isTrusted`；由 false→true 且 `isEnabled` → 自动拉起 tap（D1 陈旧值缓解）。启动时若 `isEnabled` 持久为 true → 尝试拉起（权限未给 → tapCreate nil → `lastTapError` 诚实记录，不 alert 自动弹）。
  - `showPermissionAlert()`：`NSApp.activate(ignoringOtherApps: true)` 先行 → `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])`（request 系登记，ColorPicker G3 先例）→ NSAlert（「去授权」→ `NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)`；文案含「授权后需重启 HandyBar」如实句）。
  - 持久化：`RemapStore`（T1）持有；`addRule/removeRule/setEnabled` 即 save。
- [x] **Step 2: `KeyboardManagerWindowView.swift`**——Hosts 模式（视图零业务逻辑）：
  - 映射列表：`List(session.table.rules)` 行 = `KeyName.name(for: source) ?? "KeyCode \(source)"` → `→` → 目标名 + 删除钮（`session.removeRule`）。
  - 添加区：源键「录制」按钮 → 录制态（`NSEvent.addLocalMonitorForEvents(matching: .keyDown)` 捕获下一键 keyCode，取消按钮退出；显示 KeyName 或 KeyCode 兜底）；目标键同法；「添加」钮 → `session.addRule`（预校验：两端已录 + 非自映射 + 表内无重复源——不合格钮禁用）。
  - 启用 toggle：`Toggle(isOn: Binding(get: { session.isEnabled }, set: { session.setEnabled($0) }))`。
  - 权限状态行：`session.isTrusted` 绿/红 + 「授予辅助功能权限…」钮 → `session.showPermissionAlert()`；`tapRunning`/`lastTapError` 状态行如实。
  - 保留键警告行：`session.table.conflictsWithReservedKeys()` 非空 → 警告文案列出KeyCode（D6，不阻塞）。
  - 空态文案 + 已知限制帮助区（设计 §9 四条：secure input / IME / 修饰键不可 remap / 路径档 TCC）。
  - 字符串全部 `LocalizedStringKey`（键名 T3 落 xcstrings；本任务先用键名，localization 门 T3 收口——**或**本任务即加键使门绿，implementer 沿 T2-launcher 先例：xcstrings 随首个使用它的任务走。裁决：**随本任务加键**，避免 T3 积压；键清单见 Task 3 xcstrings 块，提前插入）。
- [x] **Step 3: `xcodegen generate` + build 门**——`xcodebuild … build CODE_SIGNING_ALLOWED=NO` 零新 warning；localization 门（若 Step 2 加了键：`python3 scripts/check_localization.py …` 绿）。
- [x] **Step 4: Kit 全量**（后台无上限）——预期 0 failures（本任务不触 Kit；跑门惯例）。
- [x] **Step 5: Commit**

```bash
git add Sources/HandyBar/KeyboardManager Sources/HandyBar/Resources/Localizable.xcstrings
git commit -m "feat(app): ⑮ KeyboardManager tap 会话 + 设置窗——session tap/re-enable/AX 轮询/权限引导（ColorPicker 模板）+ Hosts 模式视图 + xcstrings 键"
```

---

### Task 3: 接线收口（面板/scene/钩子）+ 三门全量 + 终审准备

**Files:**
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`（moduleIcons :134-146 +1；moduleWindowRouting :93-104 +1；:147-148 fallback 注释更新——"⑮ adds its mapping when it ships" 已兑现）
- Modify: `Sources/HandyBar/App/HandyBarApp.swift`（@StateObject :45 区 +1；Window scene :215 区（zoomit 后）+1；environmentObject 面板链 :107-115 视需要；`HANDBAR_OPEN_KEYBOARD_MANAGER=1` 钩子 :277-323 模式 + 文档注释 :245-254 更新）
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（若 T2 未加全，此处补齐）

**Interfaces:**
- Consumes: T2 `KeyboardManagerSession`（无参 init——沿 `MouseUtilsSession()`/`LauncherSession()` 形态；`KeyboardManagerWindowView`）。
- Produces: 无后续（批次收官模块之一）。

- [ ] **Step 1: 面板两处 + 注释**——`moduleIcons["keyboard-manager"] = "keyboard"`；`moduleWindowRouting["keyboard-manager"] = "keyboard-manager"`（标准路由，**不是** launcher onTap 特例——⑮ 有 Window scene）；fallback 注释更新为「⑮ 已入册」态。
- [ ] **Step 2: HandyBarApp 四处**——① `@StateObject private var keyboardManager = KeyboardManagerSession()`（:45 launcher 后）；② Window scene（zoomit scene 后，沿形态）：

```swift
        // The standalone Keyboard Manager window（Phase 3 ⑮）：键位重映射
        // 设置窗。session 经 environmentObject 注入（LightSwitch scene 先例）。
        Window(LocalizedStringKey("window.keyboard-manager.title"), id: "keyboard-manager") {
            KeyboardManagerWindowView()
                .environmentObject(keyboardManager)
        }
        .defaultSize(width: 460, height: 560)
```

③ `HANDBAR_OPEN_KEYBOARD_MANAGER=1` 启动钩子（沿 ZOOMIT 钩子块形态：openWindow + activate）+ :245-254 文档注释追加一句；④ 面板 content 链若消费 keyboardManager（onTap 路由经 openWindow 不需要 environmentObject——核对 mouse-utils 形态：路由走 `ModuleWindow.open(id:via:)` 即够，**不加**面板链注入；scene 内注入已覆盖）。
- [ ] **Step 3: xcstrings 收口**——键清单（en / zh-Hans；T2 已加者核对值一致）：

| key | en | zh-Hans |
|---|---|---|
| `module.keyboard-manager.title` | Keyboard Manager | 键位重映射 |
| `window.keyboard-manager.title` | Keyboard Manager | 键位重映射 |
| `keyboard-manager.enable` | Enable remapping | 启用重映射 |
| `keyboard-manager.add-rule` | Add mapping | 添加映射 |
| `keyboard-manager.record-source` | Record source key | 录制源键 |
| `keyboard-manager.record-target` | Record target key | 录制目标键 |
| `keyboard-manager.recording` | Press a key… | 请按键… |
| `keyboard-manager.grant-permission` | Grant Accessibility… | 授予辅助功能权限… |
| `keyboard-manager.permission-restart-hint` | HandyBar must be restarted after granting. | 授权后需重启 HandyBar。 |
| `keyboard-manager.reserved-warning` | Conflicts with built-in hotkeys: %@ | 与内置热键冲突：%@ |
| `keyboard-manager.empty-state` | No mappings yet. | 暂无映射。 |
| `keyboard-manager.help.secure-input` | Remapping pauses in password fields (secure input). | 密码框等安全输入场景重映射暂停。 |
| `keyboard-manager.help.ime` | Letter remaps may interfere with CJK composing. | 字母键重映射可能干扰中文组字。 |
| `keyboard-manager.help.modifiers` | Modifier keys cannot be remapped in v1. | v1 不可重映射修饰键。 |
| `keyboard-manager.help.tcc` | Grant is tied to the app's file path (unsigned). | 授权绑定文件路径（未签名）。 |

（implementer 可按视图实际所需微调增删，门 = en+zh 双份配对 + 字母序 + extractor 噪声丢弃；预期总键数 196+13~15 ≈ 209-211，以门输出为准。）
- [ ] **Step 4: 三门全量**——build 零新 warning / localization 绿（键数如实报）/ Kit 全量后台 0 failures（预期 ~322-1S-0F）。
- [ ] **Step 5: Commit**

```bash
git add Sources/HandyBar/App Sources/HandyBar/Resources/Localizable.xcstrings
git commit -m "feat: ⑮ KeyboardManager 接线收口——面板图标/路由 + Window scene + 启动钩子 + xcstrings（12 模块）"
```

- [ ] **Step 6: 收官序列（controller）**——fresh-subagent 全分支终审（diff `26d932b..HEAD`）→ 收口文档（设计状态行 + plan 复选框 + `.planning/progress.md`）→ ff 合并 main → **及时 push origin/main**（R1 覆盖条款）→ 删分支 → 下一站 Phase 4 窗口管理评估。

---

## 已知限制与验收移交

- app 层（tap/权限/UI）不可 headless 验证 → owner GUI 验收清单 = 设计 §9 十项（权限全链/重映射生效/autorepeat/停用持久/逃生门/re-enable/secure input/保留键警告/未签名 TCC/启动钩子）。
- `HANDBAR_OPEN_KEYBOARD_MANAGER=1` 钩子 = GUI 验收快捷入口。