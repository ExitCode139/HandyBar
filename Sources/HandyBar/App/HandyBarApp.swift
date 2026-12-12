import SwiftUI
import HandyBarKit

@main
struct HandyBarApp: App {
    @StateObject private var settings = SettingsStore()

    var body: some Scene {
        MenuBarExtra(LocalizedStringKey("app.name"), systemImage: "sparkles", isInserted: $settings.showMenuBarIcon) {
            HandyBarPanelView()
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
        }
        .environmentObject(settings)
    }
}
