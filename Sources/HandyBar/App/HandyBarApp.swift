import SwiftUI
import AppKit
import HandyBarKit
import os

@main
struct HandyBarApp: App {
    @StateObject private var settings: SettingsStore
    @StateObject private var updates = UpdateController(checker: SparkleUpdater())
    @StateObject private var upscaler: UpscalerController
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
        } label: {
            MenuBarLabelView()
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

/// Menu bar label + launch hook: with `HANDBAR_OPEN_UPSCALER=1` the upscaler
/// window opens (and activates) at launch — for UI tests and direct dev
/// access, bypassing the "XCUITest can't click the menu bar icon" limitation.
/// Note: the hook only fires while the menu bar icon is shown (the label is
/// what hosts it); that's the default setting.
struct MenuBarLabelView: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Label {
            Text(LocalizedStringKey("app.name"))
        } icon: {
            Image(systemName: "sparkles")
        }
        // The custom-label initializer doesn't guarantee the status item's
        // accessibility label; the panel UI tests locate the item by
        // `label == 'HandyBar'`, so pin it explicitly.
        .accessibilityLabel(Text(LocalizedStringKey("app.name")))
        .onAppear {
            guard ProcessInfo.processInfo.environment["HANDBAR_OPEN_UPSCALER"] == "1" else { return }
            Self.logger.info("HANDBAR_OPEN_UPSCALER=1 — opening the upscaler window at launch")
            openWindow(id: "upscaler")
            // LSUIElement apps don't front on their own; without this the
            // window can open behind other apps (known risk point).
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "App")
}
