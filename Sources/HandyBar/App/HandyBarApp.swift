import SwiftUI

@main
struct HandyBarApp: App {
    var body: some Scene {
        MenuBarExtra(LocalizedStringKey("app.name"), systemImage: "sparkles") {
            HandyBarPanelView()
        }
        .menuBarExtraStyle(.window)
    }
}