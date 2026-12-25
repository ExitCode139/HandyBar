import AppKit
import ApplicationServices
import HandyBarKit
import os

/// ⑯ Window Manager 会话（Phase 4；设计 §4 / plan Task 2 Step 1）：
/// lastExternalApp 跟踪（D2）+ AX 窗口枚举/贴靠/撤销（D4/D5/D7/D8）+
/// Accessibility 权限组件（D9 逐字复用 ⑮ 模板）。
///
/// ## 会话语义（设计 §4 钉死）
/// - **D2 lastExternalApp**：init 种子（frontmost，排除自身 pid）+
///   `didActivateApplicationNotification` 观察者（**排除自身 pid**——R6：LSUIElement
///   开模块窗必抢 frontmost，直读必列自己）；target 变化 → 清 windows+snapStatus。
/// - **刷新 = 仅手动**（视图 onAppear 列表空时拉取 + 刷新钮）——列表冻结于打开时刻，
///   不自动刷新（避免列表在用户眼前跳变）。
/// - **AX 枚举（R4）**：直接枚举 `kAXWindowsAttribute`，**绝不读焦点窗口属性**（设计 §4-D2）
///   （探针实测 -25212 NoValue——「哪个窗被贴」由用户点行内按钮显式指定）；
///   messaging timeout 1.5s（D7 忙 app 不卡 UI）；几何读失败 → degraded 行（UI 标灰禁用）。
/// - **贴靠（D4/D5）**：AX 写 = 提议语义（"succeeds when the window receives the
///   request, not when it applies it"——xa11y 平台档）→ **绝不假报成功**：读回什么报什么；
///   fullscreen 先退再贴（asyncAfter 1.0s 重试恰 1 次——R9 递归 guard）；三段写
///   size→position→size（Rectangle `setFrame` 形态——macOS 把尺寸夹回当前屏）。
/// - **撤销（D8）**：restoreFrame → 同写路径（含 fullscreen 检查）→ forget **无条件**。
/// - **D9 权限**：1s 轮询镜像 isTrusted（⑮ :252-268 同构）+ showPermissionAlert
///   用户主动路径（⑮ :123-144 逐字同构）；**不自动 alert**（capability-driven：
///   枚举/写失败才如实报 lastError——Review Focus 10）。
/// - **持久化：无**（会话级；窗口列表/撤销历史都不存盘——与 ⑮ 不同，无 store）。
@MainActor
final class WindowManagerSession: NSObject, ObservableObject {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "WindowManager")

    // MARK: - 视图消费面（@Published private(set)，plan Interfaces 钉死）

    /// 打开时窗口快照（D2；仅手动刷新）。
    @Published private(set) var windows: [WindowSnapshot] = []
    /// lastExternalApp（D2；排除自身 pid——R6）。nil = 无外部目标（UI 空态）。
    @Published private(set) var targetApp: (pid: Int32, name: String)?
    /// AXIsProcessTrusted 轮询镜像（状态行绿/红——D9）。
    @Published private(set) var isTrusted: Bool
    /// 诚实诊断 verbatim（D4/R5：AXError 码 + 语境；nil = 无错误；UI 不伪造本地化文案）。
    @Published private(set) var lastError: String?
    /// 每窗写后读回落位摘要（D4 如实呈现——key = identityKey；snap/undo 共用）。
    @Published private(set) var snapStatus: [WindowIdentityKey: String] = [:]

    // MARK: - 会话状态

    /// 会话级撤销历史（D8；会话生命周期即弃——无持久化）。
    private let history = SnapHistory()
    private var trustTimer: Timer?

    /// `"AXFullScreen"` 属性名字符串常量（**非 SDK 常量**——ShiftIt
    /// `kAXFullScreenAttribute` / Rectangle / windowpac 多年出货先例；非私有函数，
    /// D12 零私有 API 纯度）。
    private static let fullScreenAttribute = "AXFullScreen" as CFString

    /// `window-manager.frame.format`（%@×%@ @ (%@, %@)——Text(LocalizedStringKey)
    /// 不吃格式化参数，故经 String(format:) + verbatim 沿 Hosts/Awake 先例；
    /// 数值 %.0f locale-neutral）。session/view 共用同一键（各自持有 static 副本）。
    private static let frameFormat = NSLocalizedString(
        "window-manager.frame.format",
        comment: "Window frame summary. Four %@ are width, height, x position and y position in points."
    )

    /// `window-manager.snap-status.format`（成功落位：%@ = 读回实际 frame）。
    private static let snapStatusFormat = NSLocalizedString(
        "window-manager.snap-status.format",
        comment: "Status line after a snap whose readback matches the target. %@ is the actual readback frame."
    )

    /// `window-manager.snap-status.diverged.format`（未完全生效：%@ = 读回实际 frame）。
    /// implementer 增补键（±2 额度内，报告记）：计划键表只有成功文案；被夹取/拒绝
    /// 若复用「Snapped to」即假报成功（D4 提议语义——Review Focus 4 硬性），故需
    /// 独立的如实文案。Note-3 裁决（评审 fixup）：措辞中性化——本行亦涵盖「退出
    /// 全屏失败」落点，不归因超出代码所知（clamped/rejected/fullscreen-exit 皆然）。
    private static let snapStatusDivergedFormat = NSLocalizedString(
        "window-manager.snap-status.diverged.format",
        comment: "Status line when the readback differs from the requested frame (may be clamped, rejected, or a fullscreen-exit failure). %@ is the actual readback frame."
    )

    override init() {
        isTrusted = AXIsProcessTrusted()
        super.init()
        // D2 种子：init 时 frontmost；排除自身 pid（R6——HandyBar 已 frontmost → nil 空态，
        // 首开空态由用户切 app 或重启补）。
        seedTargetApp()
        startTrustPolling()
        // D2 观察者：app 切换 → 更新 target + 清列表（queue: .main → MainActor.assumeIsolated
        // 诚实桥接，⑮ 轮询同理：主 runloop 触发安全）。session = app 生命周期持有者，
        // 不摘除（⑮「进程终止 OS 回收」同理）。
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                self?.handleApplicationActivation(note)
            }
        }
    }

    // MARK: - 命令面（plan Interfaces 钉死）

    /// 重跑枚举快照（手动「刷新」钮 / 开窗列表空时视图拉取——D2 钉死：不自动刷新）。
    /// app 级失败（-25211 无权限 / -25204 超时 / copy 失败）→ lastError 诚实
    /// （AXError 码 + 语境 verbatim）+ 空列表（R5）；成功 → 清陈旧诊断。
    func refresh() {
        guard let target = targetApp else { return }
        let appElement = AXUIElementCreateApplication(target.pid)
        // D7：忙 app（modal/无响应）读超时 1.5s——UI 不卡（Review Focus 6）。
        _ = AXUIElementSetMessagingTimeout(appElement, 1.5)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value)
        guard err == .success, let value, let elements = value as? [AXUIElement] else {
            let detail: String
            switch err {
            case .apiDisabled:
                detail = "Accessibility permission required"
            case .cannotComplete:
                detail = "app not responding (messaging timeout)"
            default:
                detail = "AX read failed"
            }
            lastError = "Window enumeration failed: kAXWindowsAttribute error \(err.rawValue) (\(detail)) — target \(target.name) (pid \(target.pid))"
            Self.logger.error("enumeration failed pid \(target.pid, privacy: .public): error \(err.rawValue, privacy: .public)")
            windows = []
            return
        }
        var snapshots: [WindowSnapshot] = []
        for (offset, element) in elements.enumerated() {
            let title = stringAttribute(element, kAXTitleAttribute as CFString) ?? ""
            let subrole = stringAttribute(element, kAXSubroleAttribute as CFString)
            // Amethyst shouldBeManaged 先例：仅标准窗口参与贴靠（dialog/panel 排除）。
            guard isStandardWindow(subrole: subrole) else { continue }
            // 几何读（AXValueGetType guard → unwrap——Rectangle 安全模式）；
            // 读失败 → degraded 行保留（UI 标灰 + 按钮禁用，D7）。
            var point = CGPoint.zero
            var size = CGSize.zero
            var degraded = false
            if !readPoint(element, kAXPositionAttribute as CFString, &point) { degraded = true }
            if !readSize(element, kAXSizeAttribute as CFString, &size) { degraded = true }
            snapshots.append(WindowSnapshot(
                pid: target.pid, appName: target.name, title: title, subrole: subrole,
                frame: SnapFrame(x: point.x, y: point.y, width: size.width, height: size.height),
                // index = 目标 app windows 数组内枚举序号（identityKey 分量；
                // 快照内唯一——List 行稳定性；snap 时按此序号重枚举取元素）。
                index: offset,
                degraded: degraded))
        }
        windows = snapshots
        lastError = nil   // 成功 → 清陈旧诊断
    }

    /// 贴靠（D4/D5）：屏推导 → 目标 frame → settable 预检 → fullscreen 先退再贴
    /// （重试恰 1 次）→ 三段写 → 读回如实落位 → remember 贴靠前 frame（撤销恢复此值）。
    func snap(window: WindowSnapshot, target: SnapTarget) {
        // Note-2 裁决（评审）：尝试开始即清陈旧状态——状态行恒反映**最新一次**
        // 尝试；预检拒绝/元素解析失败不留旧「Snapped to…」在新 lastError 旁。
        snapStatus.removeValue(forKey: window.identityKey)
        guard let element = windowElement(at: window.index, pid: window.pid) else {
            lastError = "Snap failed: window no longer enumerable (pid \(window.pid), index \(window.index))"
            return
        }
        // ① 屏推导：窗口 origin 所在屏 visibleFrame ?? 主屏 fallback（Review Focus 2）。
        let screen = screenContaining(window.frame)
        let targetFrame = SnapGeometry.targetFrame(for: target, windowFrame: window.frame,
                                                   screenVisibleFrame: screen)
        // ② settable 预检（评估 §2 探针踩点：UnsafeMutablePointer<DarwinBoolean>；
        //    Rectangle isValueSettable 同构）：app 拒绝几何写 → 如实报，不尝试。
        guard precheckSettable(element) else { return }
        // ③④⑤⑥ 写路径（fullscreen 先退再贴含于内——undo 复用同路径）。
        performWrite(element: element, key: window.identityKey, targetFrame: targetFrame,
                     rememberFrame: window.frame, retryCount: 0)
    }

    /// 撤销（D8）：restoreFrame → 同写路径（含 fullscreen 检查）→ forget **无条件**
    /// （GUI §7-5「再点撤销钮禁用（历史已清）」语义钉死——写失败亦消费历史）。
    func undo(window: WindowSnapshot) {
        let key = window.identityKey
        guard let restoreFrame = history.restoreFrame(for: key) else { return }
        defer { history.forget(key: key) }   // 无条件消费
        // Note-2 裁决（评审）：尝试开始即清陈旧状态（同 snap——状态行只反映最新尝试）。
        snapStatus.removeValue(forKey: key)
        guard let element = windowElement(at: window.index, pid: window.pid) else {
            lastError = "Undo failed: window no longer enumerable (pid \(window.pid), index \(window.index))"
            return
        }
        guard precheckSettable(element) else { return }
        // 撤销目标 = 记住的贴靠前 frame（非 SnapTarget——直接写回）；
        // rememberFrame = nil：历史已由 defer 消费，不再记（避免 undo-of-undo 复活）。
        performWrite(element: element, key: key, targetFrame: restoreFrame,
                     rememberFrame: nil, retryCount: 0)
    }

    /// 撤销钮启用（D8）。
    func hasHistory(for window: WindowSnapshot) -> Bool {
        history.hasHistory(for: window.identityKey)
    }

    /// 权限被拒引导（D9：⑮ KeyboardManagerSession.swift:123-144 **逐字同构**——
    /// 仅换 window-manager 键文案）。LSUIElement 不自动前置 → 先 activate 再弹 alert。
    /// request 系 API（AXIsProcessTrustedWithOptions + kAXTrustedCheckOptionPrompt）
    /// = 调用即登记——app 进「隐私与安全性 → 辅助功能」列表（⑮ 出货教训：preflight
    /// 只检查不登记，ColorPicker G3 同一教训）；系统自带去重，重复调用安全。返回值
    /// 不分支：陈旧值陷阱——授权后仍需重启（文案如实）。「授予辅助功能权限…」→
    /// Accessibility pane URL（⑮ 同构先例）。
    func showPermissionAlert() {
        NSApp.activate(ignoringOtherApps: true)
        _ = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        let alert = NSAlert()
        alert.messageText = NSLocalizedString(
            "window-manager.permission.title",
            comment: "Title of the Accessibility permission alert for Window Manager."
        )
        alert.informativeText = NSLocalizedString(
            "window-manager.permission-restart-hint",
            comment: "Alert body: HandyBar must be restarted after granting Accessibility permission."
        )
        alert.addButton(withTitle: NSLocalizedString(
            "window-manager.grant-permission",
            comment: "Button on the Accessibility permission alert; opens the Accessibility pane of System Settings."
        ))
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - D2 lastExternalApp 跟踪（私有）

    /// init 种子：frontmost 且非自身 pid → 采纳；否则 nil（空态）。
    private func seedTargetApp() {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != getpid() else { return }
        targetApp = (frontmost.processIdentifier, frontmost.localizedName ?? "")
    }

    /// app 激活通知（排除自身 pid——R6/Review Focus 7 硬性）；同 target 再激活 →
    /// 无变化不清列表；异 target → 更新 + 清 windows/snapStatus（D2「列表属旧目标
    /// 不残留」）+ 清 lastError（deliberate 微裁决：旧目标诊断不残留新目标空列表旁，
    /// 报告记——计划钉死三项之外的诚实性增补）。
    private func handleApplicationActivation(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        guard app.processIdentifier != getpid() else { return }   // R6：排除 HandyBar 自己
        guard app.processIdentifier != targetApp?.pid else { return }
        targetApp = (app.processIdentifier, app.localizedName ?? "")
        windows = []
        snapStatus = [:]
        lastError = nil
    }

    // MARK: - AX 枚举辅助（私有）

    /// 解析窗口 AX 元素：重枚举目标 app windows 数组，取快照枚举序号处元素
    /// （kAXWindowsAttribute 顺序短时间稳定；枚举失败/序号越界 → nil，调用方如实报）。
    /// **绝不读焦点窗口属性**（R4 -25212 NoValue 探针实证——Review Focus 8；设计 §4-D2）。
    private func windowElement(at index: Int, pid: Int32) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(appElement, 1.5)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value)
        guard err == .success, let value, let elements = value as? [AXUIElement],
              elements.indices.contains(index) else {
            Self.logger.error("window element resolve failed: pid \(pid, privacy: .public) index \(index, privacy: .public): error \(err.rawValue, privacy: .public)")
            return nil
        }
        return elements[index]
    }

    /// 字符串属性读（缺失/失败 → nil：title → ""，subrole → 被 isStandardWindow 过滤）。
    private func stringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value else { return nil }
        return value as? String
    }

    /// kAXPositionAttribute 读（AXValueGetType == .cgPoint guard → unwrap——
    /// Rectangle 安全模式；探针实证形状 `AXValueGetValue(v as! AXValue, .cgPoint, &p)`）。
    private func readPoint(_ element: AXUIElement, _ attribute: CFString, _ point: inout CGPoint) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetType(value as! AXValue) == .cgPoint else { return false }
        return AXValueGetValue(value as! AXValue, .cgPoint, &point)
    }

    /// kAXSizeAttribute 读（.cgSize guard → unwrap——同 readPoint）。
    private func readSize(_ element: AXUIElement, _ attribute: CFString, _ size: inout CGSize) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetType(value as! AXValue) == .cgSize else { return false }
        return AXValueGetValue(value as! AXValue, .cgSize, &size)
    }

    // MARK: - 写路径（私有，D4/D5）

    /// settable 预检（②）：position+size 皆 settable → true；否则 lastError 诚实 + false。
    private func precheckSettable(_ element: AXUIElement) -> Bool {
        var positionSettable = DarwinBoolean(false)
        var sizeSettable = DarwinBoolean(false)
        let posErr = AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &positionSettable)
        let sizeErr = AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &sizeSettable)
        guard posErr == .success, sizeErr == .success,
              positionSettable.boolValue, sizeSettable.boolValue else {
            lastError = "Geometry write refused: position settable=\(positionSettable.boolValue) (error \(posErr.rawValue)), size settable=\(sizeSettable.boolValue) (error \(sizeErr.rawValue)) — app rejects window geometry writes"
            return false
        }
        return true
    }

    /// 写路径（③④⑤ + 可选 ⑥）：fullscreen 先退再贴（重试恰 1 次——R9 递归 guard）→
    /// 三段写 size→position→size → 读回如实落位 → rememberFrame 非 nil → remember
    /// （snap 路径 = 贴靠前 frame；undo 路径 nil——历史已消费）。
    private func performWrite(element: AXUIElement, key: WindowIdentityKey, targetFrame: SnapFrame,
                              rememberFrame: SnapFrame?, retryCount: Int) {
        // ③ fullscreen：全屏窗口忽略几何写（arautils：「ignores this for full-screen
        //    windows without saying so」）→ 先写 false 退出（windowpac 模式）。
        if isFullScreen(element) {
            _ = AXUIElementSetAttributeValue(element, Self.fullScreenAttribute, kCFBooleanFalse)
            if retryCount < 1 {
                // 异步过渡（xa11y：mid-transition 写被丢弃而非排队）→ asyncAfter 1.0s
                // 重试**恰 1 次**（递归 guard ≤ 1——R9 不无限，Review Focus 5）。
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    MainActor.assumeIsolated {
                        self?.performWrite(element: element, key: key, targetFrame: targetFrame,
                                            rememberFrame: rememberFrame, retryCount: 1)
                    }
                }
                return
            }
            // 重试后仍 fullscreen → 仍尝试写（系统可能忽略），读回如实呈报。
        }
        // ④ 三段写：size → position → size（Rectangle setFrame 形态——macOS 把尺寸
        //    夹回当前屏，故 size 写两次；同屏贴靠为无害重复写）。
        var writeErrors: [String] = []
        if !writeSize(element, targetFrame) { writeErrors.append("size#1") }
        if !writePoint(element, x: targetFrame.x, y: targetFrame.y) { writeErrors.append("position") }
        if !writeSize(element, targetFrame) { writeErrors.append("size#2") }
        if !writeErrors.isEmpty {
            lastError = "Snap write error(s): \(writeErrors.joined(separator: ", ")) — readback below shows the actual result"
            Self.logger.error("snap write errors: \(writeErrors.joined(separator: ","), privacy: .public)")
        }
        // ⑤ 读回 + 如实状态（D4 提议语义：读回什么报什么——**绝不假报成功**）。
        var point = CGPoint.zero
        var size = CGSize.zero
        let posOK = readPoint(element, kAXPositionAttribute as CFString, &point)
        let sizeOK = readSize(element, kAXSizeAttribute as CFString, &size)
        if posOK && sizeOK {
            let actual = SnapFrame(x: point.x, y: point.y, width: size.width, height: size.height)
            let description = frameDescription(actual)
            if SnapGeometry.isSameFrame(targetFrame, actual) {
                snapStatus[key] = String(format: Self.snapStatusFormat, description)
            } else {
                // 被夹取/被拒实值（Review Focus 4——如实，不假报）。
                snapStatus[key] = String(format: Self.snapStatusDivergedFormat, description)
            }
        } else {
            lastError = "Snap write issued but readback failed — window state unverified"
        }
        // ⑥ remember 贴靠前 frame（snap 路径；撤销恢复此值——同 key 覆盖 = latest 胜）。
        if let rememberFrame {
            history.remember(key: key, frame: rememberFrame)
        }
    }

    /// `"AXFullScreen"` 读（CFBoolean——探针实证形状 `as? Bool`，kAXMinimizedAttribute 同款）。
    private func isFullScreen(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, Self.fullScreenAttribute, &value) == .success,
              let value else { return false }
        return (value as? Bool) ?? false
    }

    /// AXValueCreate(.cgSize) 写 kAXSizeAttribute（探针实证形状）。
    private func writeSize(_ element: AXUIElement, _ frame: SnapFrame) -> Bool {
        var size = CGSize(width: frame.width, height: frame.height)
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
    }

    /// AXValueCreate(.cgPoint) 写 kAXPositionAttribute（探针实证形状）。
    private func writePoint(_ element: AXUIElement, x: CGFloat, y: CGFloat) -> Bool {
        var point = CGPoint(x: x, y: y)
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    // MARK: - 屏推导（私有，Review Focus 2 fallback 钉死）

    /// 窗口 origin 所在屏 visibleFrame（half-open 命中）；无命中 → 主屏
    /// （`NSScreen.main` ?? `screens.first`）。
    ///
    /// **坐标约定（Review Focus 11——评审 Critical 修正 + fixup-2 锚点二次修正）**：
    /// AX 全局坐标 = **菜单栏/主屏**左上角 y-down（SDK AXAttributeConstants.h 原文：
    /// "0,0 is the top-left corner of the screen that displays the menu bar… vertical
    /// axis increases downward"）；NSScreen.visibleFrame = bottom-left y-up——
    /// **不可直映射**，须 y-flip：`y: T − V.maxY`，**T = 主屏 frame.maxY，经
    /// `OverlayCoordinates.appKitGlobalTop`**（ColorPicker 终审 C1 同款坑先例锚：
    /// CGMainDisplayID 解析主屏；**禁用 max(全部 maxY)**——副屏高于主屏顶边时
    /// max(全部) − mainMax = Δ > 0，全链 +Δ 静默偏移且写+读回同错不能捕获）。
    /// 锚修正后：主屏上方屏 → V.maxY > mainMax → **flip 后负 y**（与 AX 菜单栏原点
    /// 约定天然一致）；fallback 屏同式 flip。快照/写回/命中测试全链 AX 同构
    /// （Kit SnapGeometry 坐标无关，只做同空间比较）。
    private func screenContaining(_ frame: SnapFrame) -> SnapFrame {
        let topEdge = OverlayCoordinates.appKitGlobalTop
        func flipped(_ visible: NSRect) -> SnapFrame {
            SnapFrame(x: visible.minX, y: topEdge - visible.maxY,
                      width: visible.width, height: visible.height)
        }
        let screenVisibles = NSScreen.screens.map { flipped($0.visibleFrame) }
        let fallback = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? .zero
        return SnapGeometry.screenContaining(windowFrame: frame, screenVisibles: screenVisibles)
            ?? flipped(fallback)
    }

    /// frame → 状态行文案（`window-manager.frame.format`：%@×%@ @ (%@, %@)；
    /// 数值 %.0f locale-neutral）。
    private func frameDescription(_ frame: SnapFrame) -> String {
        String(format: Self.frameFormat,
               String(format: "%.0f", frame.width),
               String(format: "%.0f", frame.height),
               String(format: "%.0f", frame.x),
               String(format: "%.0f", frame.y))
    }

    // MARK: - 权限轮询（D9，⑮ :252-268 同构）

    /// 1s Timer 轮询 `AXIsProcessTrusted`（非热路径——TCC 查询 ~ms 级）。
    /// ⑮/AwakeController 先例：[weak self] 防循环引用 + MainActor.assumeIsolated
    /// 诚实桥接（主 runloop 触发，安全）。
    private func startTrustPolling() {
        trustTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollTrust() }
        }
    }

    /// 轮询：镜像 isTrusted；false→true → refresh()（D9：本模块无 tap，「恢复」=
    /// 重新枚举；用户在系统设置勾选后轮询捕获翻转即恢复——无需等重启）。
    private func pollTrust() {
        let trusted = AXIsProcessTrusted()
        let wasTrusted = isTrusted
        isTrusted = trusted
        if !wasTrusted, trusted {
            refresh()
        }
    }
}