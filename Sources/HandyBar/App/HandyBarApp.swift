import SwiftUI
import AppKit
import HandyBarKit
import os

@main
struct HandyBarApp: App {
    @StateObject private var settings: SettingsStore
    @StateObject private var updates = UpdateController(checker: SparkleUpdater())
    @StateObject private var upscaler: UpscalerController
    @StateObject private var awake: AwakeController
    // See AppDelegate below: without it, dismissing the MenuBarExtra panel
    // (the app's only window) makes AppKit quit the whole app.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // One SettingsStore instance shared by the Settings window and the
        // upscaler controller (it seeds the window's pickers and is consulted
        // for output format/directory at enqueue time).
        let settingsStore = SettingsStore()
        _settings = StateObject(wrappedValue: settingsStore)
        _upscaler = StateObject(wrappedValue: UpscalerController.live(settings: settingsStore))
        // awake 控制器（真实 IOPM 引擎）：app 生命周期——窗口关闭不影响
        // 激活态（语义边界 §5）；退出由 OS 回收断言，无 deinit 清理（D7）。
        _awake = StateObject(wrappedValue: AwakeController.live())
    }

    var body: some Scene {
        // NOTE: `isInserted` must stay a `.constant` binding. A writable
        // binding to `@Published` state triggers a SwiftUI bug (MenuBarExtra
        // publishes write-backs during view updates → endless "Publishing
        // changes from within view updates is not allowed" loop; see
        // sindresorhus/Defaults#144, reproduced on macOS 15.8 + Xcode 26.3).
        // The Settings toggle still hides/shows the icon via the read path.
        //
        // Custom label (instead of the title+systemImage initializer): the
        // launch hook below needs `openWindow`, which only exists inside
        // views — the menu bar label is the one view built at launch.
        MenuBarExtra(isInserted: .constant(settings.showMenuBarIcon)) {
            HandyBarPanelView()
                .environmentObject(updates)
                .environmentObject(awake)
        } label: {
            // D4：label 与面板内容各注入一次 awake（面板路由本身只读
            // 模块 id，注入供面板/label 的 awake 状态消费）。
            MenuBarLabelView()
                .environmentObject(awake)
        }
        .menuBarExtraStyle(.window)

        // The standalone upscaler window (Task 8 approved interaction spec).
        // SettingsStore is injected too: the output-directory row reads it.
        Window(LocalizedStringKey("window.upscaler.title"), id: "upscaler") {
            UpscalerWindowView()
                .environmentObject(upscaler)
                .environmentObject(settings)
        }
        .defaultSize(width: 720, height: 520)

        // The standalone awake window（地基④ 设计 §3）：upscaler 同模式的
        // 独立小窗口；控制器是 app 生命周期 @StateObject，关窗不断言。
        Window(LocalizedStringKey("window.awake.title"), id: "awake") {
            AwakeWindowView()
                .environmentObject(awake)
        }
        .defaultSize(width: 360, height: 260)

        Settings {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(updates)
        }
    }
}

/// Keeps the LSUIElement menu-bar app alive when its windows close.
///
/// Root cause (confirmed 2026-12-13 via an lldb breakpoint on
/// `-[NSApplication terminate:]`): the MenuBarExtra panel is the app's only
/// `NSWindow`. Dismissing it (clicking outside) makes AppKit run
/// `_scheduleCheckForTerminateAfterLastWindowClosed`, which — with no delegate
/// opting out — terminates the app. The backtrace was
/// `terminate:` ← `_terminateFromSender:` ← `_scheduleCheckForTerminateAfterLastWindowClosed`
/// ← runloop timer, reached through SwiftUI's `runApp`.
///
/// Returning `false` here means "last window closed" no longer quits the app;
/// the menu-bar icon stays and the user quits explicitly via the panel's Quit
/// button (`NSApp.terminate(nil)`, which goes through `applicationShouldTerminate:`
/// — left unimplemented so its default allows termination).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

/// Menu bar label + launch hooks: with `HANDBAR_OPEN_UPSCALER=1` the upscaler
/// window opens (and activates) at launch, and `HANDBAR_OPEN_AWAKE=1` does the
/// same for the awake window — for UI tests and direct dev access, bypassing
/// the "XCUITest can't click the menu bar icon" limitation. The two hooks are
/// independent (each checks its own env). Note: the hooks only fire while the
/// menu bar icon is shown (the label is what hosts it); that's the default
/// setting.
struct MenuBarLabelView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var awake: AwakeController

    var body: some View {
        Label {
            Text(LocalizedStringKey("app.name"))
        } icon: {
            // 图标整切（设计 §2.4 A 案）：唤醒中 → 咖啡杯；空闲 → sparkles。
            Image(systemName: awake.isActive ? "cup.and.saucer.fill" : "sparkles")
        }
        // The custom-label initializer doesn't guarantee the status item's
        // accessibility label; the panel UI tests locate the item by
        // `label == 'HandyBar'`, so pin it explicitly.
        .accessibilityLabel(Text(LocalizedStringKey("app.name")))
        .onAppear {
            let environment = ProcessInfo.processInfo.environment
            if environment["HANDBAR_OPEN_UPSCALER"] == "1" {
                Self.logger.info("HANDBAR_OPEN_UPSCALER=1 — opening the upscaler window at launch")
                openWindow(id: "upscaler")
                // LSUIElement apps don't front on their own; without this the
                // window can open behind other apps (known risk point).
                NSApp.activate(ignoringOtherApps: true)
            }
            if environment["HANDBAR_OPEN_AWAKE"] == "1" {
                Self.logger.info("HANDBAR_OPEN_AWAKE=1 — opening the awake window at launch")
                openWindow(id: "awake")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "App")
}
