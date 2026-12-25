import AppKit
import ApplicationServices
import CoreGraphics
import HandyBarKit
import os

/// ⑮ KeyboardManager tap 会话（Phase 3；设计 §4.2 / plan Task 2 Step 1）：
/// CGEventTap active filter 键位重映射（D2 方案 A：纯 key→key 原位改码）+
/// AX 权限 1s 轮询（D1）+ ColorPicker 模板权限引导。
///
/// ## Tap 引擎（设计 §4.2 钉死）
/// - `CGEvent.tapCreate` session 位置 + headInsert + `.defaultTap`（active filter——
///   重映射必须 Accessibility 权限，builder check Q2 实证矩阵：IM-only 时 defaultTap
///   为 NULL）；mask 窄 = keyDown|keyUp。
/// - 回调 = 无捕获静态闭包（→ @convention(c)）+ userInfo 状态盒（沿
///   HotKeyRegistrar.HandlerBox 先例）：盒持**不可变 RemapTable 快照**（Sendable 值
///   类型——绝不持 session/RemapStore，T1 评审 carry-forward (a)）+ tap 引用（D3
///   逃生门 re-enable 用）。
/// - D3 逃生门（硬性）：kCGEventTapDisabledByTimeout/UserInput → `CGEvent.tapEnable(true)`
///   立即重启用 + 透传原事件（Hammerspoon/Grip 生产模式；CGEvent.h:320-326 文档
///   明说此补救）。
/// - **keyDown/keyUp 同一条 lookup 路径**（Review Focus 5——评审硬性核对项）：命中 →
///   `setIntegerValueField(.keyboardEventKeycode)` 原位改码 → passUnretained 放行；
///   未命中 → passUnretained 透传。down/up 同表同改——否则目标 app 卡键。
/// - 热路径零 I/O 零锁：表 = 不可变快照线性查找（N 小）；规则变更 = 重建 tap（冷
///   路径），盒 table 恒 `let`（快照保证最强形态）。
/// - 生命周期：停用 = disable-only 钉（仅 `tapEnable(false)` + 清 box.tap，runloop
///   source/盒保留留 teardown）；重新启用 = startTap 先校验盒快照 == 当前表——一致
///   则恢复 box.tap 直接 re-enable，不一致（禁用期间规则变更）则全拆重建。session =
///   app 生命周期持有者（@StateObject，T3 接线），无 deinit teardown——进程终止 OS
///   回收 tap/盒（沿 HotKeyRegistrar「app 终止无需注销」同理）。
///
/// ## 权限（D1：只请求 Accessibility 一个权限面）
/// 1s Timer 轮询 `AXIsProcessTrusted` 镜像 isTrusted（AwakeController 先例：
/// [weak self] + MainActor.assumeIsolated）；false→true 且 isEnabled → 自动拉起 tap
/// （D1 陈旧值缓解）。启动时 isEnabled 持久为 true → 尝试拉起；权限未给 → tapCreate
/// nil → lastTapError 诚实记录 + logger，**不自动 alert**（引导 = showPermissionAlert
/// 用户主动路径）。
@MainActor
final class KeyboardManagerSession: NSObject, ObservableObject {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "KeyboardManager")

    // MARK: - 视图消费面（@Published private(set)，plan Interfaces 钉死）

    /// 映射表（RemapStore 持久化）。init 加载的解码规则可能绕过校验——carry-forward
    /// (b) 契约允许（store 防御解码回空表兜底），不加再校验。
    @Published private(set) var table: RemapTable
    /// 重映射总开关（持久化；默认 false = 安全默认，Review Focus 6）。
    @Published private(set) var isEnabled: Bool
    /// AXIsProcessTrusted 轮询镜像（状态行绿/红）。
    @Published private(set) var isTrusted: Bool
    /// tap 实际在跑（权限成功 + enabled）。
    @Published private(set) var tapRunning: Bool
    /// tapCreate 返回 nil 时的诚实诊断（nil = 无错误）；UI verbatim 呈现。
    @Published private(set) var lastTapError: String?

    // MARK: - Tap 生命周期状态

    private let store = RemapStore()
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    /// passRetained 状态盒裸指针（C 回调经此取回；重建时 release——HandlerBox 先例）。
    private var boxUserData: UnsafeMutableRawPointer?
    private var trustTimer: Timer?

    override init() {
        table = store.loadTable()
        isEnabled = store.isEnabled
        isTrusted = AXIsProcessTrusted()
        tapRunning = false
        lastTapError = nil
        super.init()
        startTrustPolling()
        // 安全默认 + 持久态（Review Focus 6）：isEnabled 持久为 true → 尝试拉起；
        // 权限未给 → lastTapError 诚实记录，不自动 alert。
        if isEnabled {
            startTap()
        }
    }

    // MARK: - 命令面（plan Interfaces 钉死）

    /// 添加映射：无效（自映射/keyCode 越域）或重复源 → 静默拒绝（UI 预校验后调用，
    /// plan Step 2；RemapRule/RemapTable.adding 同校验兜底）。成功 → 表更新 + 立即
    /// 持久化 + 运行中则刷新 tap 快照。
    func addRule(source: Int, target: Int) {
        guard let rule = RemapRule(sourceKeyCode: source, targetKeyCode: target) else { return }
        guard let updated = table.adding(rule) else { return }
        table = updated
        store.saveTable(table)
        refreshTapIfEnabled()
    }

    /// 移除映射：无匹配 → no-op（Equatable self——避免空持久化/重建）。
    func removeRule(source: Int) {
        let updated = table.removing(sourceKeyCode: source)
        guard updated != table else { return }
        table = updated
        store.saveTable(table)
        refreshTapIfEnabled()
    }

    /// 总开关：持久化 + tap 拉起/摘除。停用 = disable-only 钉（source/盒保留留
    /// teardown）；启用 = 重建缺失或 re-enable 既有。
    func setEnabled(_ enabled: Bool) {
        store.isEnabled = enabled
        isEnabled = enabled
        if enabled {
            startTap()
        } else {
            stopTap()
        }
    }

    /// 权限被拒引导（ColorPicker 模板，HandyBarApp.swift:401-427 / 设计 D1）：
    /// LSUIElement 不自动前置 → 先 activate 再弹 alert。request 系 API
    /// （AXIsProcessTrustedWithOptions + kAXTrustedCheckOptionPrompt）= 调用即登记
    /// ——app 进「隐私与安全性 → 辅助功能」列表（owner 验收发现：preflight 只检查
    /// 不登记，ColorPicker G3 同一教训）；系统自带去重，重复调用安全。返回值不
    /// 分支：陈旧值陷阱（D1）——授权后仍需重启（文案如实）；重启后轮询/init 自动
    /// 拉起。「去授权」→ Accessibility pane URL（note.com 实测可用，同构
    /// ColorPicker Privacy_ScreenCapture 先例）。
    func showPermissionAlert() {
        NSApp.activate(ignoringOtherApps: true)
        _ = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        let alert = NSAlert()
        alert.messageText = NSLocalizedString(
            "keyboard-manager.permission.title",
            comment: "Title of the Accessibility permission alert for Keyboard Manager."
        )
        alert.informativeText = NSLocalizedString(
            "keyboard-manager.permission-restart-hint",
            comment: "Alert body: HandyBar must be restarted after granting Accessibility permission."
        )
        alert.addButton(withTitle: NSLocalizedString(
            "keyboard-manager.grant-permission",
            comment: "Button on the Accessibility permission alert; opens the Accessibility pane of System Settings."
        ))
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Tap 引擎（私有）

    /// 拉起 tap（幂等）。既有 tap（disable-only 停用保留）→ **先校验快照**（T2 评审
    /// Critical 修复：禁用期间规则可变更而 refreshTapIfEnabled 已早退，保留 tap 携
    /// 旧表）：盒快照 == 当前表 → 恢复 box.tap + 直接 re-enable；不一致 → 全拆以新
    /// 快照重建。无 tap → 创建（状态盒 passRetained，HandlerBox 先例）。失败（权限
    /// 未给等）→ lastTapError 诚实记录 + logger.error，不 crash 不 alert。
    private func startTap() {
        if let tap {
            if let boxUserData {
                let box = Unmanaged<TapBox>.fromOpaque(boxUserData).takeUnretainedValue()
                if box.table == table {
                    // 快路径：快照一致 → 先恢复 box.tap（D3 逃生门只在用户确实要
                    // 重映射在跑时可触发；stopTap 清空语义见下），再 enable。
                    box.tap = tap
                    CGEvent.tapEnable(tap: tap, enable: true)
                    lastTapError = nil
                    tapRunning = true
                    return
                }
            }
            // 快照不一致（禁用期间规则变更）或盒异常缺失 → 全拆以当前表重建。
            teardownTap()
        }
        // 状态盒：不可变表快照（carry-forward (a)——绝不持 session/RemapStore）。
        let box = TapBox(table: table)
        let userData = Unmanaged.passRetained(box).toOpaque()
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                              place: .headInsertEventTap,
                                              options: .defaultTap,
                                              eventsOfInterest: mask,
                                              callback: Self.tapCallback,
                                              userInfo: userData) else {
            // 创建失败：release 盒（不留半套），诚实诊断——不自动 alert。
            Unmanaged<TapBox>.fromOpaque(userData).release()
            let message = "CGEvent.tapCreate returned nil — Accessibility permission required; grant it, then restart HandyBar."
            lastTapError = message
            Self.logger.error("tapCreate returned nil — remapping inactive (\(message, privacy: .public))")
            tapRunning = false
            return
        }
        // tap 引用在 enable 前唯一一次写入：回调只在 enable + source 挂载后投递——无竞态。
        box.tap = created
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        tap = created
        runLoopSource = source
        boxUserData = userData
        lastTapError = nil
        tapRunning = true
    }

    /// 摘除（disable-only 钉，plan Step 1）：仅 `tapEnable(false)`——runloop source/盒
    /// 保留（摘 source 留 teardown；重新启用走 startTap re-enable 路径）。
    /// **清 box.tap**（T2 评审 Minor 修复）：停用后到达的陈旧
    /// tapDisabledByTimeout/UserInput 通知（如被模态框延迟）找不到 box.tap，无法误
    /// 重启用刻意停用的 tap——D3 逃生门只在用户确实要重映射在跑时可触发。
    private func stopTap() {
        guard let tap else { return }
        if let boxUserData {
            Unmanaged<TapBox>.fromOpaque(boxUserData).takeUnretainedValue().tap = nil
        }
        CGEvent.tapEnable(tap: tap, enable: false)
        tapRunning = false
    }

    /// 规则变更后刷新 tap（零锁策略，plan Step 1「重建 tap 或原子换快照」二选一——
    /// 取**重建**：盒 table 恒 `let`，不可变快照最强保证；规则变更为冷路径用户操作）。
    /// 仅 enabled 时动作；既有 tap 全拆后以新快照重建（顺序见 teardownTap）。
    private func refreshTapIfEnabled() {
        guard isEnabled else { return }
        guard tap != nil else {
            startTap()   // 先前未拉起/失败 → 以新快照再试
            return
        }
        teardownTap()
        startTap()
    }

    /// 全拆 tap（T2 评审提取——refreshTapIfEnabled / startTap 快照不一致共用，避免
    /// 重复）。顺序保证无回调引用已释放盒：disable → 摘 source → release 盒 →
    /// 置 nil 三指针。
    private func teardownTap() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let boxUserData {
            Unmanaged<TapBox>.fromOpaque(boxUserData).release()
        }
        self.tap = nil
        self.runLoopSource = nil
        self.boxUserData = nil
        tapRunning = false
    }

    // MARK: - 权限轮询（D1）

    /// 1s Timer 轮询 `AXIsProcessTrusted`（非热路径——TCC 查询 ~ms 级）。
    /// AwakeController 先例：[weak self] 防循环引用 + MainActor.assumeIsolated
    /// 诚实桥接（主 runloop 触发，安全）。
    private func startTrustPolling() {
        trustTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollTrust() }
        }
    }

    /// 轮询：镜像 isTrusted；false→true 且 isEnabled 且无 tap → 自动拉起（D1 陈旧
    /// 值缓解：用户在系统设置勾选后，轮询捕获翻转即恢复——无需等重启；重启路径
    /// 由 init 拉起覆盖）。
    private func pollTrust() {
        let trusted = AXIsProcessTrusted()
        let wasTrusted = isTrusted
        isTrusted = trusted
        if !wasTrusted, trusted, isEnabled, tap == nil {
            startTap()
        }
    }

    // MARK: - C 回调 + 状态盒

    /// C 回调（无捕获静态闭包 → @convention(c)；swiftc probe 2026-12-24 核实 Swift
    /// 形状）。D3 逃生门（硬性）：timeout/userInput 自动禁用 → 立即 re-enable +
    /// 透传原事件。keyDown/keyUp **同一条 lookup 路径**（Review Focus 5）：命中 →
    /// 原位改码 → passUnretained 放行；未命中 → passUnretained 透传。autorepeat
    /// keyDown 亦带同 keyCode——同一映射自然适用，无需特殊分支（builder check Q1）。
    /// 热路径零 I/O 零锁：不可变快照线性查找（N 小）。
    private static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let box = Unmanaged<TapBox>.fromOpaque(userInfo).takeUnretainedValue()
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // box.tap == nil = 刻意停用（stopTap 已清，T2 评审 Minor）→ 不重启用，仅透传。
            if let tap = box.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .keyDown, .keyUp:
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if let target = box.table.lookup(keyCode: keyCode) {
                event.setIntegerValueField(.keyboardEventKeycode, value: Int64(target))
            }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// userInfo 状态盒（沿 HotKeyRegistrar.HandlerBox 先例：C 回调无捕获、一切状态
    /// 经指针取回；passRetained 持有至进程终止——session 无 teardown，OS 回收）。
    /// 持**不可变 RemapTable 快照**（Sendable——carry-forward (a)：绝不持主 actor
    /// 隔离的 RemapStore/session）+ tap 引用（D3 re-enable 用；enable 前唯一一次
    /// 写入、stopTap 即清——陈旧 disable 通知无法误拉起；回调只在 enable 后投递——
    /// 无竞态）。
    private final class TapBox {
        let table: RemapTable
        var tap: CFMachPort?
        init(table: RemapTable) { self.table = table }
    }
}