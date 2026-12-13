import SwiftUI
import HandyBarKit
import ServiceManagement
import os

/// Settings window (approved mockup screen 3): four groups — General
/// (login item, menu bar icon), Upscale (output directory, default model,
/// default scale, default output format), Updates (auto-update), About
/// (version + MIT).
struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var updates: UpdateController
    @State private var showDirectoryPicker = false

    var body: some View {
        Form {
            Section {
                Toggle(LocalizedStringKey("settings.launch-at-login"), isOn: $settings.launchAtLogin)
                Toggle(LocalizedStringKey("settings.show-menu-bar-icon"), isOn: $settings.showMenuBarIcon)
            } header: {
                Text(LocalizedStringKey("settings.general.title"))
            }

            Section {
                HStack {
                    Text(LocalizedStringKey("settings.upscale.output-directory"))
                    Spacer()
                    if let path = settings.outputDirectoryPath {
                        Text(verbatim: path)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text(LocalizedStringKey("settings.upscale.output-directory.next-to-input"))
                            .foregroundStyle(Color.secondary)
                    }
                    Button(LocalizedStringKey("settings.upscale.choose-directory")) {
                        showDirectoryPicker = true
                    }
                    Button(LocalizedStringKey("settings.upscale.clear-directory")) {
                        settings.outputDirectoryPath = nil
                    }
                    .disabled(settings.outputDirectoryPath == nil)
                }
                Picker(LocalizedStringKey("settings.upscale.default-model"), selection: $settings.defaultModelID) {
                    Text(LocalizedStringKey("settings.upscale.model.x4plus")).tag("x4plus")
                    Text(LocalizedStringKey("settings.upscale.model.anime-6b")).tag("anime-6b")
                    Text(LocalizedStringKey("settings.upscale.model.general-x4v3")).tag("general-x4v3")
                }
                Picker(LocalizedStringKey("settings.upscale.default-scale"), selection: $settings.defaultScale) {
                    Text(verbatim: "2×").tag(2)
                    Text(verbatim: "4×").tag(4)
                }
                Picker(LocalizedStringKey("settings.upscale.default-output-format"), selection: $settings.defaultOutputFormat) {
                    Text(verbatim: "PNG").tag("png")
                    Text(verbatim: "JPG").tag("jpg")
                }
            } header: {
                Text(LocalizedStringKey("settings.upscale.title"))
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
        .fileImporter(
            isPresented: $showDirectoryPicker,
            allowedContentTypes: [.directory]
        ) { result in
            if case .success(let url) = result {
                settings.outputDirectoryPath = url.path
            }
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
