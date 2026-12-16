# HandyBar 地基④：awake 模块 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 上线第一个 A 级 PowerToys 模块「保持唤醒」——防闲置系统睡眠 + 时长化自动失效（无限期/30m/1h/2h/自定义 1–1440 分钟）+ 显示器睡眠开关 + 菜单栏图标状态，跑通「planned → available」完整上线流程。

**Architecture:** 设计文档 §4.2 分层（owner 已批准）：引擎协议 + Mock + 薄 IOPM 实现 + `AwakeController` 状态机全部进 **HandyBarKit**（零 app 依赖，HandyBarKitTests 直接单测——BatchQueue 先例）；窗口 UI / scene / 面板路由 / 图标切换 / env 钩子在 app 侧（upscaler 同模式）。断言与时长解耦（断言二值，时长只是控制器簿记）。

**Tech Stack:** Swift 5 / SwiftUI / XCTest / IOKit `pwr_mgt`（`IOPMAssertionCreateWithName` / `IOPMAssertionRelease`，公开 API，无 TCC）/ xcodegen / xcodebuild。无新第三方依赖。

**Spec:** `docs/superpowers/specs/2026-12-15-handybar-phase2-awake-design.md`（owner 批准，`fe7d9bd`；分支 `phase2-awake`）。

## Global Constraints

- **不碰 CoreML/Upscale/perf 任何文件**（`Sources/HandyBarKit/Upscale/`、`Tests/HandyBarKitTests/CoreML*`、`Fixtures/perf-baseline.json`、`scripts/perf_gate.py`）——awake 与放大器的唯一交点是面板路由与模块注册表。全量 KitTests 若 perf 红，按既定方法学归因（perf_gate.py / verdict-hint），**不在本期重录基线**。
- **本地化双语硬门**：`scripts/check_localization.py` 全绿；本期结束 **68 → 83 keys**（Task 4 钉死清单）。xcstrings 手改 JSON，不让 Xcode 重提取（既知噪声模式：构建后若 `git status` 出现 xcstrings 意外改动 → `git checkout --` 还原到已提交状态）。
- **零 AGPL 污染**：全自写代码；IOPM 为系统公开 API。
- **A1 不伪造成功**：断言创建失败 → 控制器保持/回到 `.inactive` + `lastError` 如实呈现；UI 状态行不假装。
- **xcodeproj 不入库**：新增 `Tests/HandyBarKitTests/` 文件后必须先 `xcodegen generate` 再跑测试（`Sources/HandyBarKit`、`Sources/HandyBar` 为递归目录，新子目录自动收录，但工程文件需重生成才认识新测试文件）。
- **提交信息风格**：`feat:` / `test:` / `docs:` 前缀 + 中文正文（沿仓库惯例）。每 Task 一提交（或 Task 内注明的多提交）。
- **owner 停止点**：计划批准（本文件）→ Task 6 GUI 验收 → 合并/push 批准。子代理不得自行合并或 push。
- 子代理派发用 `strata128/qwen4-35b-a3b-ud-iq4_xs`（strata256 已关，owner 2026-12-15）。

## 接口契约（各任务共同真源，两侧不得漂移）

```swift
// ── HandyBarKit/Awake/AwakeEngine.swift ──────────────────────────
public protocol AwakeEngine {
    /// 当前是否持有断言。
    var isHeld: Bool { get }
    /// 建立断言集；**替换**已有持有（先释放旧的）。任一条创建失败 →
    /// 释放已创建部分、不留持有、返回 false。成功返回 true。
    @discardableResult
    func acquire(blockDisplaySleep: Bool) -> Bool
    /// 释放全部持有；未持有时调用安全（幂等）。
    func release()
}

// ── HandyBarKit/Awake/AwakeController.swift ──────────────────────
public enum AwakeDuration: Hashable, Sendable {
    case indefinite
    case minutes(Int)                      // 有效域 1...1440（越界由控制器钳制）
    public static let minMinutes = 1
    public static let maxMinutes = 1440
}

public enum AwakeState: Equatable, Sendable {
    case inactive
    case active(duration: AwakeDuration, startedAt: Date, expiresAt: Date?)
}

public enum AwakeError: Error, Equatable {
    case acquireFailed                     // A1：如实报错，不伪造成功
}

@MainActor
public final class AwakeController: ObservableObject {
    @Published public private(set) var state: AwakeState          // 初值 .inactive
    @Published public private(set) var remaining: TimeInterval?   // 剩余秒；inactive/indefinite 为 nil
    @Published public private(set) var allowDisplaySleep: Bool    // 初值 false（= 屏幕常亮，设计 §2）
    @Published public private(set) var lastError: AwakeError?
    @Published public private(set) var selectedDuration: AwakeDuration  // 初值 .indefinite

    public init(engine: AwakeEngine)
    public static func live() -> AwakeController    // engine = IOPMAwakeEngine()；**Task 2 引入**（T1 阶段 IOPMAwakeEngine 尚不存在，见 preflight 裁决 P1）
    public var isActive: Bool { get }

    /// 未激活：仅记录（下次 activate 使用）。激活中：同步更新 expiresAt
    /// 簿记与倒计时（= now + 新时长；startedAt 不变）——**不触碰引擎**（断言与时长解耦）。
    public func selectDuration(_ duration: AwakeDuration)
    /// 引擎 acquire(blockDisplaySleep: !allowDisplaySleep) → 成功进 .active
    /// （expiresAt = now + 时长，indefinite 为 nil；定时模式起 1s 倒计时）；
    /// 已激活时调用为 no-op；失败 → lastError = .acquireFailed，保持 .inactive。
    public func activate()
    /// 幂等：release + 停倒计时 + .inactive + 清 remaining/lastError。
    public func deactivate()
    /// 未激活：仅记录开关。激活中：engine.acquire(blockDisplaySleep: !value)
    /// 重建断言集；重建失败 → deactivate()（状态诚实）+ lastError。
    public func setAllowDisplaySleep(_ value: Bool)
    /// 倒计时推进（定时器每秒调用；测试直接传 date）。date >= expiresAt →
    /// 自动 deactivate()；否则 remaining = max(0, expiresAt − date)。
    public func tick(at date: Date = Date())
}

// ── HandyBarKit/Awake/MockAwakeEngine.swift ──────────────────────
public final class MockAwakeEngine: AwakeEngine {
    public private(set) var isHeld = false
    public private(set) var acquireCalls: [Bool] = []   // 每次 acquire 的 blockDisplaySleep
    public private(set) var releaseCount = 0
    public var failAcquire = false                      // 测试缝：true → acquire 返回 false
}

// ── HandyBarKit/Awake/IOPMAwakeEngine.swift ──────────────────────
public final class IOPMAwakeEngine: AwakeEngine {
    // 持 systemAssertion: IOPMAssertionID? 与 displayAssertion: IOPMAssertionID?
    // 常量钉死（若 Swift importer 未直接暴露 CFSTR 常量，用同值裸 CFString）：
    //   系统睡眠: kIOPMAssertionTypePreventUserIdleSystemSleep == "PreventUserIdleSystemSleep"
    //   显示睡眠: kIOPMAssertionTypePreventUserIdleDisplaySleep == "PreventUserIdleDisplaySleep"
    //             （设计文档写的 kIOPMAssertionTypeNoDisplaySleep 自 10.7 已废弃，
    //              本计划改用未废弃别名，语义一致——builder 决策 D6）
    //   level:    kIOPMAssertionLevelOn == 255
    //   断言名:   "HandyBar Awake"（≤128 字符要求内）
}
```

**语义边界（测试与实现共同遵守）：**

1. `activate()` 在 `.inactive` 才生效；`deactivate()` 幂等。
2. 定时模式 `expiresAt = 激活时刻 + 分钟×60`；激活中 `selectDuration` 改为 `expiresAt = 当下 + 新分钟×60`（startedAt 保持会话起始不变）。
3. `minutes` 越界钳制到 1...1440（控制器防御性钳制；UI 另有输入校验与错误提示）。
4. 倒计时为**墙钟**（设计 §8.4）：`remaining = expiresAt − date`，系统睡眠不暂停。
5. 窗口关闭不影响激活态（控制器是 app 生命周期 `@StateObject`）；app 退出由 OS 回收断言，无 deinit 清理路径（D7）。
6. 显示器睡眠重建失败（激活中切开关时引擎失败）→ `deactivate()` + `lastError`，状态诚实（A1）。

## Builder 决策（ resolving 设计 §9 留给计划阶段的项）

- **D1 自定义时长交互**：选「自定义」出现 TextField（`awake.duration.custom.placeholder`），回车（`.onSubmit`）提交校验：整数 1–1440 → `selectDuration(.minutes(n))`；非法 → 行内错误 `awake.duration.custom.error`，不生效。控制器侧另有防御钳制（契约 §3）。
- **D2 Timer 选型**：`Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true)` + 闭包内 `MainActor.assumeIsolated { self?.tick() }`（定时器在主 runloop 触发，安全）。若编译器对 `assumeIsolated` 报错，回退 `Task { @MainActor [weak self] in self?.tick() }`。`[weak self]` 防循环引用；测试中遗留定时器无害（weak self → no-op）。
- **D3 面板 tap 路由形态**：静态字典 `moduleWindowRouting: [String: String]`（`image-upscaler → upscaler`、`awake → awake`），后续模块按此扩展；替代现有 upscaler 单点常量。
- **D4 图标注入点位**：`MenuBarLabelView` 加 `@EnvironmentObject awake`，`HandyBarApp` 在 label 闭包与面板内容各 `.environmentObject(awake)` 一次（设计 §4.4「面板 + label 同注入」）。
- **D5 键清单修订**：设计 §6 的 `awake.status.active.timed` **不新增**——定时状态行复用 `awake.remaining.format`（草图即单行「剩余 mm:ss · 到点自动失效」，避免双行重复）；设计括注「分钟输入提示/错误」落为两个显式键（placeholder + error）。**新增 15 键 → 总计 83**。
- **D6 显示断言常量**：用未废弃的 `kIOPMAssertionTypePreventUserIdleDisplaySleep`（"PreventUserIdleDisplaySleep"）替代设计文档所写 `kIOPMAssertionTypeNoDisplaySleep`（10.7 起废弃）。语义一致（防闲置显示睡眠）。
- **D7 无 deinit 清理**：控制器 app 生命周期；退出由 OS 回收断言；不做 deinit timer 清理（Swift 5 模式 @MainActor deinit 隔离问题 + 无必要）。

## 验证命令速查（全任务通用）

```bash
# 工程生成（新增测试文件后必跑）
xcodegen generate

# 定向 Kit 测试（Task 1-3 用）
xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar \
  -only-testing:HandyBarKitTests/AwakeControllerTests \
  -only-testing:HandyBarKitTests/IOPMAwakeEngineTests \
  -only-testing:HandyBarKitTests/ModuleRegistryTests \
  CODE_SIGNING_ALLOWED=NO

# app 构建（Task 5 起）
xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar CODE_SIGNING_ALLOWED=NO

# 本地化门（Task 4 起）
python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings
# 期望尾行：OK: 83 key(s), all have en, zh-Hans

# 脚本单测（Task 6 全量）
python3 -m unittest discover -s Tests/Scripts        # 期望 103 绿

# 全量 Kit 测试（Task 6 收口；perf 测试慢且可能振荡——按方法学归因，不阻断本期）
xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar \
  -only-testing:HandyBarKitTests CODE_SIGNING_ALLOWED=NO
```

---

### Task 1: Kit awake 引擎协议 + 控制器状态机（TDD，Mock 驱动）

**Files:**
- Create: `Sources/HandyBarKit/Awake/AwakeEngine.swift`（协议 + `AwakeDuration`/`AwakeState`/`AwakeError`）
- Create: `Sources/HandyBarKit/Awake/MockAwakeEngine.swift`
- Create: `Sources/HandyBarKit/Awake/AwakeController.swift`
- Create: `Tests/HandyBarKitTests/AwakeControllerTests.swift`（测试 target 新文件 → 需 `xcodegen generate`）

**Interfaces:**
- Consumes: 无（叶子）。
- Produces: 上方「接口契约」全部 Kit 侧签名（Task 2/5/6 依赖，不得漂移）。

- [ ] **Step 1: RED——写 `AwakeControllerTests.swift`**（设计 §5 测试矩阵全量 9 例 + 契约边界）

```swift
import XCTest
import HandyBarKit

final class AwakeControllerTests: XCTestCase {
    private var engine: MockAwakeEngine!
    private var controller: AwakeController!

    override func setUp() {
        super.setUp()
        engine = MockAwakeEngine()
        controller = AwakeController(engine: engine)
    }

    // 1. 无限期激活/取消
    func test_activate_indefinite_holds_and_deactivate_releases() {
        controller.activate()
        XCTAssertEqual(controller.state,
            .active(duration: .indefinite, startedAt: controller.stateStartedAtFixture(), expiresAt: nil))
        // ↑ 实现技巧：不逐字段比 Date——改用解构断言：
        XCTAssertTrue(controller.isActive)
        XCTAssertNil(controller.remaining)
        XCTAssertTrue(engine.isHeld)
        XCTAssertEqual(engine.acquireCalls, [true])   // 默认 allowDisplaySleep=false → block=true
        controller.deactivate()
        XCTAssertFalse(controller.isActive)
        XCTAssertNil(controller.remaining)
        XCTAssertNil(controller.lastError)
        XCTAssertFalse(engine.isHeld)
        XCTAssertEqual(engine.releaseCount, 1)
    }

    // 2. 定时激活 expiresAt 计算（startedAt + 30×60）
    func test_activate_timed_computes_expiresAt() {
        controller.selectDuration(.minutes(30))
        let before = Date()
        controller.activate()
        guard case let .active(duration, _, expiresAt)? = optionalState(controller) else {
            return XCTFail("expected active state")
        }
        XCTAssertEqual(duration, .minutes(30))
        let delta = (expiresAt ?? before).timeIntervalSince(before)
        XCTAssertEqual(delta, 1800, accuracy: 1.0)
        XCTAssertNotNil(controller.remaining)
    }

    // 3. tick → 剩余更新（expiresAt 前 10 分钟 → remaining ≈ 600）
    func test_tick_updates_remaining() {
        controller.selectDuration(.minutes(30))
        controller.activate()
        let started = controller.startedAt()   // 见下方 helper 说明
        controller.tick(at: started.addingTimeInterval(600))
        XCTAssertEqual(controller.remaining ?? -1, 1200, accuracy: 0.001)
    }

    // 4. 到期自动 deactivate + release
    func test_expiry_auto_deactivates_and_releases() {
        controller.selectDuration(.minutes(30))
        controller.activate()
        let expires = controller.expiresAt()
        controller.tick(at: expires!)
        XCTAssertFalse(controller.isActive)
        XCTAssertNil(controller.remaining)
        XCTAssertFalse(engine.isHeld)
        XCTAssertEqual(engine.releaseCount, 1)
    }

    // 5. 激活中切实显示器睡眠 → 按新参数重建（acquire 第二次，block=false）
    func test_allowDisplaySleep_toggle_while_active_reacquires() {
        controller.activate()
        controller.setAllowDisplaySleep(true)
        XCTAssertEqual(engine.acquireCalls, [true, false])
        XCTAssertTrue(controller.allowDisplaySleep)
        XCTAssertTrue(engine.isHeld)          // 替换语义：仍持有
        XCTAssertFalse(controller.isActive == false)  // 状态保持 active
    }

    // 6. 未激活切开关 → 仅记录，零引擎调用
    func test_allowDisplaySleep_toggle_while_inactive_records_only() {
        controller.setAllowDisplaySleep(true)
        XCTAssertTrue(controller.allowDisplaySleep)
        XCTAssertEqual(engine.acquireCalls, [])
        XCTAssertEqual(engine.releaseCount, 0)
    }

    // 7. acquire 失败 → 保持 inactive + 如实报错（A1）
    func test_acquire_failure_stays_inactive_with_error() {
        engine.failAcquire = true
        controller.activate()
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(controller.lastError, .acquireFailed)
        XCTAssertFalse(engine.isHeld)
    }

    // 8. 时长边界钳制（0 → 1 分钟；9999 → 1440 分钟）
    func test_duration_bounds_clamped() {
        controller.selectDuration(.minutes(0))
        controller.activate()
        XCTAssertEqual(controller.minutesOfActiveDuration(), 1)
        controller.deactivate()
        controller.selectDuration(.minutes(9999))
        controller.activate()
        XCTAssertEqual(controller.minutesOfActiveDuration(), 1440)
    }

    // 9. 激活中切时长 → 仅簿记（expiresAt 重置为 now+新时长），零引擎调用
    func test_selectDuration_while_active_updates_bookkeeping_only() {
        controller.selectDuration(.minutes(30))
        controller.activate()
        let callsBefore = engine.acquireCalls.count
        let now = Date()
        // selectDuration 内部以 Date() 为基准——用接近的 now 断言 delta
        controller.selectDuration(.minutes(60))
        XCTAssertEqual(engine.acquireCalls.count, callsBefore)   // 不触碰引擎
        XCTAssertEqual(engine.releaseCount, 0)
        let expires = controller.expiresAt()
        XCTAssertNotNil(expires)
        XCTAssertGreaterThan(expires!.timeIntervalSince(now), 3500)  // > 58 分钟余量
    }
}
```

> **实现辅助（写测试时一并定义，放测试文件底部 private extension）**：`AwakeController` 的 `state`/`startedAt`/`expiresAt` 是 `private(set)` 或嵌套值，测试需要读取手段。在**控制器**（生产代码）加只读便捷访问器（契约的一部分，公开）：
> ```swift
> extension AwakeController {
>     /// 激活中的 startedAt（未激活为 nil）——测试与 UI 用。
>     public var startedAt: Date? { ... }
>     /// 激活中的 expiresAt（未激活/无限期为 nil）。
>     public var expiresAt: Date? { ... }
>     /// 激活中的时长（未激活为 nil）。
>     public var activeDuration: AwakeDuration? { ... }
> }
> ```
> 测试里 `controller.startedAt()`/`expiresAt()`/`minutesOfActiveDuration()` 相应改为属性访问（`controller.startedAt`、`controller.expiresAt`、`controller.activeDuration` 解构）。上面 Step 1 代码中的括号调用形式以属性形式落地。

- [ ] **Step 2: 跑红**

```bash
xcodegen generate
xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar \
  -only-testing:HandyBarKitTests/AwakeControllerTests CODE_SIGNING_ALLOWED=NO
```
期望：编译失败（AwakeEngine/AwakeController 不存在）= RED 成立。

- [ ] **Step 3: GREEN——实现三个生产文件**（签名严格按「接口契约」）

`AwakeEngine.swift`：协议 + `AwakeDuration`（Hashable, Sendable；min/max 常量）+ `AwakeState` + `AwakeError` + 三个便捷访问器所需的状态模型。
`MockAwakeEngine.swift`：按契约（`acquireCalls: [Bool]`、`releaseCount`、`failAcquire`；`acquire` 记录参数、`failAcquire` 时返回 false 不留持有，否则 `isHeld = true`——替换语义在 mock 中即「最后一次调用决定持有状态」）。
`AwakeController.swift`：`@MainActor final class … ObservableObject`，语义按契约 §1–6 + 决策 D2。关键实现点：

```swift
public func activate() {
    guard !isActive else { return }
    let duration = clamped(selectedDuration)
    guard engine.acquire(blockDisplaySleep: !allowDisplaySleep) else {
        lastError = .acquireFailed          // A1：不伪造成功
        return
    }
    lastError = nil
    let now = Date()
    state = .active(duration: duration, startedAt: now,
                    expiresAt: expiresFor(duration, from: now))
    startCountdown()                        // indefinite → 直接停表
}

public func tick(at date: Date = Date()) {
    guard case let .active(_, _, expiresAt) = state, let expiresAt else { return }
    if date >= expiresAt { deactivate(); return }   // 归零自动失效
    remaining = max(0, expiresAt.timeIntervalSince(date))
}

public func setAllowDisplaySleep(_ value: Bool) {
    allowDisplaySleep = value
    guard isActive else { return }
    if !engine.acquire(blockDisplaySleep: !value) {
        deactivate()                        // 契约 §6：重建失败 → 诚实回 inactive
        lastError = .acquireFailed
    }
}

public func selectDuration(_ duration: AwakeDuration) {
    selectedDuration = duration
    guard case .active = state else { return }   // 未激活：仅记录
    let now = Date()
    let d = clamped(duration)
    if case let .active(_, startedAt, _) = state {
        state = .active(duration: d, startedAt: startedAt,   // startedAt 不变
                        expiresAt: expiresFor(d, from: now))
    }
    startCountdown()
}
```

计时器（D2）：

```swift
private func startCountdown() {
    stopCountdown()
    guard case let .active(_, _, expiresAt) = state, expiresAt != nil else {
        remaining = nil; return
    }
    tick()                                   // 立即发布一次剩余
    timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.tick() }   // 主 runloop 触发，安全
    }
}
private func stopCountdown() { timer?.invalidate(); timer = nil }
```

- [ ] **Step 4: 跑绿**——同 Step 2 命令，9/9 绿。
- [ ] **Step 5: 提交**——`feat: awake 引擎协议 + 控制器状态机（Kit，TDD 9 例；断言与时长解耦/墙钟倒计时/A1 诚实报错）`

---

### Task 2: IOPMAwakeEngine 真实实现 + API 冒烟

**Files:**
- Create: `Sources/HandyBarKit/Awake/IOPMAwakeEngine.swift`
- Create: `Tests/HandyBarKitTests/IOPMAwakeEngineTests.swift`（需 `xcodegen generate`）

**Interfaces:**
- Consumes: Task 1 的 `AwakeEngine` 协议。
- Produces: `AwakeController.live()` 可用的真实引擎（Task 5 接线）。

- [ ] **Step 1: 实现 `IOPMAwakeEngine.swift` + `AwakeController.live()` 工厂**（preflight 裁决 P1：`live()` 在本任务引入——本任务起 `IOPMAwakeEngine` 才存在；在 `AwakeController.swift` 追加一行 `public static func live() -> AwakeController { AwakeController(engine: IOPMAwakeEngine()) }`）

```swift
import Foundation
import IOKit.pwr_mgt

/// 薄 IOPM 封装（设计 §4.1）：持系统/显示两个断言 ID；`acquire` 替换已有持有；
/// 任一条创建失败 → 释放已建部分、不留持有、返回 false（契约 §替换语义）。
public final class IOPMAwakeEngine: AwakeEngine {
    private var systemAssertion: IOPMAssertionID?
    private var displayAssertion: IOPMAssertionID?

    public init() {}

    public var isHeld: Bool { systemAssertion != nil }

    @discardableResult
    public func acquire(blockDisplaySleep: Bool) -> Bool {
        release()   // 替换语义
        var systemID: IOPMAssertionID = 0
        guard kIOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep,   // "PreventUserIdleSystemSleep"
                kIOPMAssertionLevelOn,                          // 255
                Self.assertionName as CFString,
                &systemID) == kIOReturnSuccess else { return false }
        systemAssertion = systemID
        guard blockDisplaySleep else { return true }
        var displayID: IOPMAssertionID = 0
        guard kIOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep,  // "PreventUserIdleDisplaySleep"（D6）
                kIOPMAssertionLevelOn,
                Self.assertionName as CFString,
                &displayID) == kIOReturnSuccess else {
            IOPMAssertionRelease(systemID)   // 回滚，不留半套
            systemAssertion = nil
            return false
        }
        displayAssertion = displayID
        return true
    }

    public func release() {
        if let id = displayAssertion { IOPMAssertionRelease(id); displayAssertion = nil }
        if let id = systemAssertion { IOPMAssertionRelease(id); systemAssertion = nil }
    }

    private static let assertionName = "HandyBar Awake"
}
```

> **importer 备注**：若 `kIOPMAssertionTypePreventUserIdleSystemSleep` / `kIOPMAssertionLevelOn` 未从 CFSTR/匿名 enum 宏直接浮现，回退同值裸常量（`"PreventUserIdleSystemSleep" as CFString`、`IOPMAssertionLevel(255)`）——值已钉死于契约，行为不变。`kIOReturnSuccess` 若不可见，补 `import IOKit`。

- [ ] **Step 2: 写 `IOPMAwakeEngineTests.swift`**（真 API 冒烟，任何 Mac 可跑、无权限要求；断言短暂持有即刻释放，无害）

```swift
func test_acquire_release_roundtrip()            // acquire(false) → isHeld → release → !isHeld
func test_acquire_with_display_blocking()        // acquire(true) → isHeld → release → !isHeld
func test_acquire_replaces_existing_hold()       // acquire(true) 后再 acquire(false) → isHeld，release 后 !isHeld
func test_release_when_not_held_is_safe()        // 未持有 release() 不崩溃（幂等契约）
```

- [ ] **Step 3: `xcodegen generate` + 定向跑绿**（AwakeControllerTests + IOPMAwakeEngineTests + ModuleRegistryTests 三套一起，确认无回归）。
- [ ] **Step 4: 提交**——`feat: IOPM awake 引擎真实实现 + API 冒烟（PreventUserIdleSystemSleep/DisplaySleep；替换语义；失败回滚不留半套）`

---

### Task 3: awake 模块上线（`.planned` → `.available`）

**Files:**
- Modify: `Sources/HandyBarKit/Modules/BuiltInModules.swift`（`AwakeModule.availability` → `.available`）
- Modify: `Tests/HandyBarKitTests/ModuleRegistryTests.swift`

**Interfaces:**
- Consumes: Task 1/2（无直接依赖，但上线时序在引擎之后就位）。
- Produces: 面板 pinned 区出现 awake 行（Task 5 路由的目标）。

- [ ] **Step 1: RED——先改测试**：`test_planned_modules_marked` 的 id 列表移除 `"awake"`；新增：

```swift
func test_awake_is_available_phase2() {
    let a = ModuleRegistry(modules: BuiltInModules.all).module(id: "awake")
    XCTAssertEqual(a?.availability, .available); XCTAssertEqual(a?.roadmapPhase, 2)
}
```
跑 `ModuleRegistryTests` → 新测试红（awake 仍 planned）。

- [ ] **Step 2: GREEN——翻 `AwakeModule.availability = .available`**（`BuiltInModules.swift` 第 30 行），跑绿。
- [ ] **Step 3: 提交**——`feat: awake 模块上线（planned → available，phase 2 productivity；注册表测试同步）`

---

### Task 4: 本地化键（新增 15 → 83）

**Files:**
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（手改 JSON）

**Interfaces:**
- Consumes: 无。
- Produces: Task 5/6 UI 与 UI 测试引用的全部键（下表为唯一真源，D5 修订后清单）。

- [ ] **Step 1: 手加 15 键**（条目格式沿现有：`{"comment": …, "extractionState": "manual", "localizations": {"en": {"stringUnit": {"state": "translated", "value": …}}, "zh-Hans": {…}}}`）：

| key | en | zh-Hans |
|---|---|---|
| `window.awake.title` | Keep Awake | 保持唤醒 |
| `awake.toggle.label` | Keep system awake | 保持系统唤醒 |
| `awake.duration.label` | Duration | 时长 |
| `awake.duration.indefinite` | Indefinite | 无限期 |
| `awake.duration.30m` | 30 minutes | 30 分钟 |
| `awake.duration.60m` | 1 hour | 1 小时 |
| `awake.duration.120m` | 2 hours | 2 小时 |
| `awake.duration.custom` | Custom | 自定义 |
| `awake.duration.custom.placeholder` | Minutes (1–1440) | 分钟数（1–1440） |
| `awake.duration.custom.error` | Enter a whole number of minutes between 1 and 1440. | 请输入 1–1440 之间的整数分钟数。 |
| `awake.remaining.format` | Remaining %1$@ · expires automatically | 剩余 %1$@ · 到点自动失效 |
| `awake.allowDisplaySleep` | Allow display sleep | 允许显示器睡眠 |
| `awake.status.inactive` | Inactive — the system sleeps per your power settings. | 未激活——系统按电源设置睡眠。 |
| `awake.status.active.indefinite` | Active — indefinitely | 激活中——无限期 |
| `awake.error.acquire` | Could not create the power assertion; nothing is being held awake. | 无法创建电源断言，未能保持唤醒。 |

（`module.awake.title` 已存在，不动。`%1$@` 为位置化占位——SwiftUI `Text(LocalizedStringKey("awake.remaining.format"), tableName: …)` 不适用格式化参数，UI 侧用 `String(format: NSLocalizedString(…))` 或 `Text(verbatim:)` 拼接，见 Task 5。）

- [ ] **Step 2: 门禁**——`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` → 期望 `OK: 83 key(s), all have en, zh-Hans`。
- [ ] **Step 3: 提交**——`feat: awake 窗口本地化键（en + zh-Hans，15 新键 → 83；D5 修订清单）`

---

### Task 5: app 接线（窗口 / 路由 / 图标 / 钩子）

**Files:**
- Create: `Sources/HandyBar/Awake/AwakeWindowView.swift`
- Modify: `Sources/HandyBar/App/HandyBarApp.swift`（`@StateObject awake`、`Window(id: "awake")` scene、label/面板注入、`HANDBAR_OPEN_AWAKE` 钩子）
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`（D3 字典路由）

**Interfaces:**
- Consumes: Task 1–4 全部（控制器、模块上线、键）。
- Produces: 可交互 awake 窗口（owner GUI 验收对象）。

- [ ] **Step 1: `AwakeWindowView.swift`**（upscaler 同模式：`@EnvironmentObject awake: AwakeController`；布局照设计 §3 草图）

结构（VStack, leading, padding 16, `.frame(minWidth: 320)`）：
1. **主开关** `Toggle(LocalizedStringKey("awake.toggle.label"), isOn: …)`——binding：`get { awake.isActive }`；`set { $0 ? awake.activate() : awake.deactivate() }`。
2. **时长选择**：`Picker`（menu 风格）绑 `Binding(get: { awake.selectedDuration }, set: { awake.selectDuration($0) })`，五个选项（键见 Task 4 表；`.minutes(30/60/120)` + `.indefinite` + `.custom` 哨兵）。
   - **自定义哨兵**：`AwakeDuration` 无 custom 案例——UI 用 `@State private var pickerSelection: DurationOption`（本地 enum：`.indefinite/.m30/.m60/.m120/.custom`）作 picker 绑定，`onChange` 映射到 `awake.selectDuration`（custom → 显示输入框，**不**立即 selectDuration）；激活中状态变化时（`awake.activeDuration` 变化）同步 pickerSelection（避免双源漂移：picker 显示以控制器为准，仅在用户交互时写入）。
   - **自定义输入**（selection == .custom 时出现）：`TextField(LocalizedStringKey("awake.duration.custom.placeholder"), text: $customMinutes).onSubmit { commitCustom() }`——`commitCustom()`：`Int(customMinutes)` ∈ 1...1440 → `awake.selectDuration(.minutes(n))` + 清错误 + 收起输入；否则 `@State customError = true` 显示 `awake.duration.custom.error`（红色小字），不生效（D1）。
3. **剩余行**（激活且定时）：`Text(verbatim: String(format: NSLocalizedString("awake.remaining.format", comment: …), AwakeWindowView.formatRemaining(awake.remaining ?? 0)))`——`formatRemaining`：≥3600s → `h:mm:ss`（如 `1:30:00`），否则 `mm:ss`（如 `47:12`）。
4. **显示器睡眠** `Toggle(LocalizedStringKey("awake.allowDisplaySleep"), isOn: …)`——binding 双向直通 `awake.setAllowDisplaySleep`（激活中实时重建，契约 §6）。
5. **状态行**（底部，次要色小字）：`awake.lastError != nil` → `awake.error.acquire`（红色）；否则未激活 → `awake.status.inactive`；激活无限期 → `awake.status.active.indefinite`；激活定时 → 剩余行已承载（D5，无独立键）。
6. **已知限制文案**：不进 UI（草图无此区；限制记录于设计文档 §8，owner 需要时再加——范围控制）。

- [ ] **Step 2: `HandyBarApp.swift` 接线**

```swift
@StateObject private var awake = AwakeController.live()
```
- `MenuBarExtra` label 闭包：`MenuBarLabelView().environmentObject(awake)`；面板内容：`HandyBarPanelView().environmentObject(updates).environmentObject(awake)`（D4）。
- 新 scene（upscaler scene 之后）：

```swift
Window(LocalizedStringKey("window.awake.title"), id: "awake") {
    AwakeWindowView()
        .environmentObject(awake)
}
.defaultSize(width: 360, height: 260)
```
- `MenuBarLabelView`：加 `@EnvironmentObject private var awake: AwakeController`；图标 `Image(systemName: awake.isActive ? "cup.and.saucer.fill" : "sparkles")`（设计 §2.4 A 案）；`onAppear` 钩子扩展（与 `HANDBAR_OPEN_UPSCALER` 对称）：

```swift
if ProcessInfo.processInfo.environment["HANDBAR_OPEN_AWAKE"] == "1" {
    Self.logger.info("HANDBAR_OPEN_AWAKE=1 — opening the awake window at launch")
    openWindow(id: "awake")
    NSApp.activate(ignoringOtherApps: true)
}
```
（两个钩子互不排斥，各判各的 env。）

- [ ] **Step 3: `HandyBarPanelView.swift` 路由扩展**（D3）：删 `upscalerModuleID/upscalerWindowID` 常量，换：

```swift
/// Module id → window id；后续模块上线按此扩展（地基④ D3）。
private static let moduleWindowRouting: [String: String] = [
    "image-upscaler": "upscaler",
    "awake": "awake",
]

private func onTap(for module: ToolModule) -> (() -> Void)? {
    guard module.availability == .available,
          let windowID = Self.moduleWindowRouting[module.id] else { return nil }
    return {
        openWindow(id: windowID)
        NSApp.activate(ignoringOtherApps: true)
    }
}
```
面板 `.frame(width: 300, height: 360)` 不动（行数不变：awake 从 planned 区移入 pinned 区，设计 §4.4）。

- [ ] **Step 4: 构建验证**——`xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar CODE_SIGNING_ALLOWED=NO` 成功；`git status` 确认无 xcstrings 意外改动（有 → `git checkout --` 还原）。
- [ ] **Step 5: 提交**——`feat: awake 窗口 UI + 面板字典路由 + 菜单栏图标整切 + HANDBAR_OPEN_AWAKE 钩子`

---

### Task 6: UI 冒烟用例 + 全量收口验证 + 文档同步

**Files:**
- Modify: `UITests/HandyBarUITests/SmokeUITests.swift`（新增 awake 钩子用例）
- Modify: `docs/superpowers/specs/2026-12-15-handybar-phase2-awake-design.md`（§9 决策回填：D1–D7 指向本计划；状态行「待 owner 批准」→「已批准 fe7d9bd + 计划已产出」）

**Interfaces:**
- Consumes: Task 5 全部。
- Produces: 收口报告（owner GUI 验收 + 合并/push 决策输入）。

- [ ] **Step 1: `SmokeUITests` 增用例**（沿既知模式：agent shell TCC 阻塞 UI runner，owner GUI 会话人工验收；断言 en+zh 双形态容错）：

```swift
/// `HANDBAR_OPEN_AWAKE=1` opens the standalone awake window at launch
/// （与 HANDBAR_OPEN_UPSCALER 对称；XCUITest 无法点菜单栏图标的既知限制）。
func test_launch_hook_opens_awake_window() throws {
    let app = XCUIApplication()
    app.launchEnvironment["AppleLanguages"] = "(en)"
    app.launchEnvironment["HANDBAR_OPEN_AWAKE"] = "1"
    app.launch()
    let toggle = app.staticTexts["Keep system awake"]
    let toggleZh = app.staticTexts["保持系统唤醒"]
    XCTAssertTrue(waitAnyExistence(of: [toggle, toggleZh], timeout: 15),
                  "awake window did not open via HANDBAR_OPEN_AWAKE=1")
    let titled = app.windows
        .matching(NSPredicate(format: "title == 'Keep Awake' OR title == '保持唤醒'"))
        .firstMatch
    XCTAssertTrue(titled.waitForExistence(timeout: 5), "awake window title missing")
}
```

- [ ] **Step 2: 全量验证矩阵**（证据逐条记入收口报告）：

| # | 命令 | 期望 |
|---|---|---|
| V1 | `xcodegen generate && xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar CODE_SIGNING_ALLOWED=NO` | 构建成功 |
| V2 | `xcodebuild test … -only-testing:HandyBarKitTests/AwakeControllerTests -only-testing:HandyBarKitTests/IOPMAwakeEngineTests -only-testing:HandyBarKitTests/ModuleRegistryTests CODE_SIGNING_ALLOWED=NO` | 全绿（9+4+4=17；ModuleRegistryTests 含 T3 新增 test_awake_is_available_phase2，preflight 裁决 P2） |
| V3 | 全量 `-only-testing:HandyBarKitTests` | 13+ 套件全过；perf 若红 → 按方法学归因记录（CONTAMINATED/振荡证据），不重录基线、不阻断 ④ |
| V4 | `python3 -m unittest discover -s Tests/Scripts` | 103 绿 |
| V5 | `python3 scripts/check_localization.py …/Localizable.xcstrings` | `OK: 83 key(s)` |
| V6 | `git status` | 无 xcstrings/xcodeproj 意外改动 |

- [ ] **Step 3: 文档同步**——设计文档 §9 回填决策指针（D1–D7 已在计划定稿）；pwf 台账（`.planning/2026-12-12-handybar-phase0/progress.md`）追加 ④ 执行里程碑。
- [ ] **Step 4: 提交**——`test: awake UI 冒烟用例 + ④ 收口验证记录（V1-V6）+ 设计文档决策回填`
- [ ] **Step 5: owner 报告**——呈现 V1–V6 证据 + GUI 验收清单（面板 awake 行无 Phase 标签可点 → 窗口打开；开关激活 → 菜单栏图标变咖啡杯；30 分钟档倒计时；允许显示器睡眠切换；`HANDBAR_OPEN_AWAKE=1` 钩子）；**等 owner GUI 验收 → 再等合并/push 批准**（owner 停止点，子代理不得自行合并）。

---

## 验证矩阵（设计 §5 → 任务）

| 设计 §5 条目 | 落点 |
|---|---|
| AwakeControllerTests 9 例（Mock） | Task 1 |
| IOPMAwakeEngineTests 真 API 冒烟 | Task 2 |
| ModuleRegistryTests 更新（awake available） | Task 3 |
| 本地化 ~15 键双语（D5 修订） | Task 4 |
| SmokeUITests awake 用例 | Task 6（owner GUI 验收，既知 TCC 模式） |
| 既有回归（KitTests + scripts + perf 不受影响） | Task 6 V3/V4 |

## 风险与回滚

1. **CFSTR/匿名 enum importer 浮现问题**（Task 2）：契约已钉死裸值回退（"PreventUserIdleSystemSleep"/255），行为不变。
2. **`MainActor.assumeIsolated` 编译异议**（D2）：回退 `Task { @MainActor in }`，一行替换。
3. **MenuBarExtra label 的 environmentObject 传播**（D4）：upscaler 钩子先例证明 label 闭包内视图可持 `openWindow`；environmentObject 同点位注入，构建即验证；若运行时图标不随状态刷新，回退方案 = label 内直接引用 app 级单例（不推荐，先试 D4）。
4. **perf 振荡假红**（V3）：既定方法学归因，awake 零 CoreML 接触；不在本期处置。
5. **xcstrings 重提取噪声**：手改 JSON + 构建后 `git status` 守卫 + `git checkout --` 还原（既定模式）。
6. **回滚**：各 Task 独立提交，`git revert` 单点可逆；awake 与放大器/更新器/设置零耦合，唯一共享面（模块注册表、面板路由）均为小 diff。