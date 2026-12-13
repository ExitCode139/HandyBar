import SwiftUI
import HandyBarKit

@main
struct HandyBarApp: App {
    @StateObject private var settings = SettingsStore()
    @StateObject private var updates = UpdateController(checker: SparkleUpdater())

    var body: some Scene {
        // NOTE: `isInserted` must stay a `.constant` binding. A writable
        // binding to `@Published` state triggers a SwiftUI bug (MenuBarExtra
        // publishes write-backs during view updates → endless "Publishing
        // changes from within view updates is not allowed" loop; see
        // sindresorhus/Defaults#144, reproduced on macOS 15.8 + Xcode 26.3).
        // The Settings toggle still hides/shows the icon via the read path.
        MenuBarExtra(LocalizedStringKey("app.name"), systemImage: "sparkles", isInserted: .constant(settings.showMenuBarIcon)) {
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
