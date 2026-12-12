import SwiftUI
import HandyBarKit

@main
struct HandyBarApp: App {
    @StateObject private var settings = SettingsStore()
    @StateObject private var updates = UpdateController(checker: SparkleUpdater())

    var body: some Scene {
        MenuBarExtra(LocalizedStringKey("app.name"), systemImage: "sparkles", isInserted: $settings.showMenuBarIcon) {
            HandyBarPanelView()
                .environmentObject(updates)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(updates)
        }
    }
}
