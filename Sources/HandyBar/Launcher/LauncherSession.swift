import AppKit
import Carbon
import HandyBarKit
import os
import SwiftUI

/// Launcher 会话（⑭ T2）：app 生命周期持有者——⌥⇧L 全局热键（Carbon
/// RegisterEventHotKey **第五实例**）+ 面板生命周期 + 查询状态 + 启动编排。
///
/// 热键失败降级（L1 / MouseUtils 先例 2）：⌥⇧L 被占用 → install 返回 false，
/// registrar 已诚实日志——session 不重复日志、不 alert；面板/钩子路径不受影响。
@MainActor
final class LauncherSession: NSObject, ObservableObject, NSWindowDelegate {
    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "Launcher")

    /// 查询状态（视图绑定）；结果与选中随查询更新。
    @Published private(set) var query = ""
    @Published private(set) var results: [LauncherApp] = []
    @Published private(set) var selectedIndex = 0
    /// 每次 show 递增——视图据此重新聚焦（面板复用 onAppear 不重触发）。
    @Published private(set) var showCount = 0

    private var apps: [LauncherApp] = []
    private var panel: LauncherPanelWindow?
    /// 最近一次 show() 的时刻（systemUptime）——`windowDidResignKey` 据此判定
    /// 「刚 show 即失 key」的 MenuBarExtra 抢焦点竞态（见 windowDidResignKey grace）。
    private var lastShowUptime: CFTimeInterval?
    /// show() 时刻锁定的 visibleFrame（终审 M1 修正）：查询变化的高度重算复用
    /// 此值、不再按当前鼠标重派屏幕——防打字中移动光标致面板跨屏瞬移。
    private var targetVisibleFrame: NSRect?

    // ⑭：⌥⇧L——kVK_ANSI_L = 0x25（Events.h:232）；signature "HBLN" =
    // 0x48424C4E（沿 "HBPK"/"HBOC"/"HBMS"/"HBZI" 构造先例）；id 5（1–4 已占用）。
    private let hotKey = HotKeyRegistrar(keyCode: kVK_ANSI_L, modifiers: optionKey | shiftKey,
                                         signature: 0x48424C4E /* "HBLN" */, id: 5)

    override init() {
        super.init()
        hotKey.install { [weak self] in
            MainActor.assumeIsolated { self?.toggle() }
        }
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// 热键路径：显示中收起，否则显示。面板行路径恒 show()（T3 接线）。
    func toggle() { isVisible ? hide() : show() }

    func show() {
        guard !isVisible else { return }
        lastShowUptime = ProcessInfo.processInfo.systemUptime
        // 索引每次显示重建（设计 §5/L4 钉死——无过期状态；实测超标再改缓存）。
        apps = LauncherAppIndex.scan()
        let panel = ensurePanel()
        // 屏幕锁定于此刻（光标所在屏，设计 §11）；后续查询重算复用（M1）。
        let mouse = NSEvent.mouseLocation
        targetVisibleFrame = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main)?.visibleFrame
        update(query: "")
        position(panel)
        showCount += 1
        // LSUIElement hard-front 三件套（ModuleWindow 先例）：activate 请求 +
        // makeKeyAndOrderFront + orderFrontRegardless。
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    func hide() {
        guard isVisible else { return }
        panel?.orderOut(nil)
        targetVisibleFrame = nil
        query = ""
        results = []
        selectedIndex = 0
    }

    /// 查询更新（视图 TextField onChange）：空 trim → 空结果（视图显提示文案）；
    /// 否则 rank limit 8；选中复位 0；面板高度重算。
    func update(query newQuery: String) {
        query = newQuery
        let trimmed = newQuery.trimmingCharacters(in: .whitespaces)
        results = trimmed.isEmpty ? []
            : LauncherFuzzy.rank(query: trimmed, items: apps, name: \.name,
                                 limit: LauncherFuzzy.defaultLimit)
        selectedIndex = 0
        if let panel { position(panel) }
    }

    /// ↑↓ 移动（clamp 0..<count，不环绕——v1 钉死）。
    func moveSelection(_ delta: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = min(max(selectedIndex + delta, 0), results.count - 1)
    }

    /// ↵ 启动选中：先 hide（收面板 + 清查询）→ openApplication（异步，失败仅
    /// 日志）→ NSApp.deactivate 还焦点（openApplication 默认配置已激活目标）。
    func launchSelected() {
        guard results.indices.contains(selectedIndex) else { return }
        let app = results[selectedIndex]
        hide()
        // logger 提升为局部常量：openApplication 完成闭包为 @Sendable——直接引用
        // @MainActor 静态属性会触发隔离 warning（2026-12-24 build 实证）；Logger 为
        // Sendable 值类型，局部捕获安全。
        let log = Self.logger
        NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                log.error("openApplication failed for \(app.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        NSApp.deactivate()
    }

    /// 行点击 = 选中 + 启动。
    func selectAndLaunch(index: Int) {
        guard results.indices.contains(index) else { return }
        selectedIndex = index
        launchSelected()
    }

    // MARK: - 面板编排

    private func ensurePanel() -> LauncherPanelWindow {
        if let panel { return panel }
        let panel = LauncherPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 120),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: false)
        // 级别 .popUpMenu(101)（bug ① 修复，2026-12-26）：MenuBarExtra 面板为
        // level 101；launcher 原 .floating(3) 在其开着时被窗口服务器压制——无法
        // 激活/合成（owner「快速启动点击无效」根因）。提到同级且后 order，窗口
        // 服务器视其为活动 popup，不再压制（Run B1/B2 实证合成 + 稳定存活）。
        panel.level = .popUpMenu
        panel.isMovableByWindowBackground = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.delegate = self
        let hosting = NSHostingView(rootView: LauncherPanelView().environmentObject(self))
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    /// 几何钉值（设计 §11）：宽 620，光标所在屏 visibleFrame 水平居中，顶距
    /// 22% 屏高；高随结果数重算（clamp [120, 420]）。屏幕优先用 show() 锁定值
    /// （M1：查询重算不跨屏漂移）；无锁定值时回退当前鼠标派生（防御路径）。
    private func position(_ panel: LauncherPanelWindow) {
        let vf = targetVisibleFrame
            ?? (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
                ?? NSScreen.main)?.visibleFrame
            ?? NSScreen.screens.first?.visibleFrame
        guard let vf else { return }
        let height = panelHeight()
        panel.setFrame(NSRect(x: vf.midX - 310, y: vf.maxY - 0.22 * vf.height - height,
                              width: 620, height: height), display: true)
    }

    private func panelHeight() -> CGFloat {
        let h = 56 + CGFloat(min(results.count, 8)) * 40 + 12
        return min(max(h, 120), 420)
    }

    // MARK: - NSWindowDelegate

    /// 点面板外（失 key）→ 收起（设计 §5 三退场路径之一）。
    func windowDidResignKey(_ notification: Notification) {
        // bug ① 修复（2026-12-26）：MenuBarExtra 面板（level 101）开着时，launcher
        // 面板 makeKeyAndOrderFront 后 ~20ms 即被其抢回 key → 误触 resignKey→hide
        // → 面板在合成完成前 orderOut，owner 看到「点击无效」（Run B1 实证 show→
        // resignKey 仅 21ms）。show 后 300ms grace 窗口内忽略 resignKey——面板保持
        // 可见（已 orderFrontRegardless 置顶）；grace 后正常点外/⌥⇧L/ESC 退场不变。
        if let t = lastShowUptime, ProcessInfo.processInfo.systemUptime - t < 0.3 {
            return
        }
        hide()
    }
}