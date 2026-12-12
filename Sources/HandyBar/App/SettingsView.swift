import SwiftUI
import HandyBarKit
import ServiceManagement
import os

/// Settings window (approved mockup screen 3): three groups — General
/// (login item, menu bar icon), Updates (auto-update), About (version + MIT).
struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var updates: UpdateController

    var body: some View {
        Form {
            Section {
                Toggle(LocalizedStringKey("settings.launch-at-login"), isOn: $settings.launchAtLogin)
                Toggle(LocalizedStringKey("settings.show-menu-bar-icon"), isOn: $settings.showMenuBarIcon)
            } header: {
                Text(LocalizedStringKey("settings.general.title"))
            }

            Section {
                Toggle(LocalizedStringKey("settings.auto-update"), isOn: $settings.autoUpdate)
                Button {
                    updates.checkNow()
                } label: {
                    Text(LocalizedStringKey("settings.check-for-updates"))
                }
            } header: {
                Text(LocalizedStringKey("settings.updates.title"))
            }

            Section {
                Text(verbatim: Self.formattedVersion())
                Text(LocalizedStringKey("settings.about.license"))
                    .foregroundStyle(Color.secondary)
            } header: {
                Text(LocalizedStringKey("settings.about.title"))
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .onChange(of: settings.launchAtLogin) { _, newValue in
            Self.applyLaunchAtLogin(newValue)
        }
    }

    /// "Version 1.0"-style line built from the bundle's marketing version.
    private static func formattedVersion() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return String(format: NSLocalizedString(
            "settings.about.version",
            comment: "About section version line. %@ is the app version, e.g. '1.0'."
        ), version)
    }

    /// Login item registration via `SMAppService`; failures are logged only
    /// and never block the UI (unsigned builds may fail to register).
    private static func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            logger.error("Login item update failed: \(error.localizedDescription)")
        }
    }

    private static let logger = Logger(subsystem: "com.exitcode139.handybar", category: "Settings")
}
