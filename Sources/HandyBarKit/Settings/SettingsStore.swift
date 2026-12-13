import Combine
import Foundation

/// User preferences persisted in `UserDefaults`; changing a property writes
/// it back immediately. Defaults follow the Phase 0 rulings: everything off
/// except the menu bar icon (auto-update is off because builds are unsigned).
public final class SettingsStore: ObservableObject {
    private enum Keys {
        static let launchAtLogin = "settings.launchAtLogin"
        static let showMenuBarIcon = "settings.showMenuBarIcon"
        static let autoUpdate = "settings.autoUpdate"
        static let outputDirectory = "settings.outputDirectory"
        static let defaultModel = "settings.defaultModel"
        static let defaultScale = "settings.defaultScale"
        static let defaultOutputFormat = "settings.defaultOutputFormat"
    }

    private let userDefaults: UserDefaults

    /// Register the app as a login item (`SMAppService` is driven by the UI layer).
    @Published public var launchAtLogin: Bool {
        didSet { userDefaults.set(launchAtLogin, forKey: Keys.launchAtLogin) }
    }

    /// Whether the `MenuBarExtra` status item is shown at all.
    @Published public var showMenuBarIcon: Bool {
        didSet { userDefaults.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon) }
    }

    /// Automatic update checks (Sparkle wiring lands in Task 4; off for unsigned builds).
    @Published public var autoUpdate: Bool {
        didSet { userDefaults.set(autoUpdate, forKey: Keys.autoUpdate) }
    }

    /// Directory for upscaled output; `nil` means "write next to the input file"
    /// (the Phase 0 behavior).
    @Published public var outputDirectoryPath: String? {
        didSet { userDefaults.set(outputDirectoryPath, forKey: Keys.outputDirectory) }
    }

    /// Default model identifier for the upscaler: `"x4plus"` | `"anime-6b"` | `"general-x4v3"`.
    @Published public var defaultModelID: String {
        didSet { userDefaults.set(defaultModelID, forKey: Keys.defaultModel) }
    }

    /// Default upscale factor offered to the user (2 or 4).
    @Published public var defaultScale: Int {
        didSet { userDefaults.set(defaultScale, forKey: Keys.defaultScale) }
    }

    /// Default output image format: `"png"` or `"jpg"`.
    @Published public var defaultOutputFormat: String {
        didSet { userDefaults.set(defaultOutputFormat, forKey: Keys.defaultOutputFormat) }
    }

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        launchAtLogin = userDefaults.object(forKey: Keys.launchAtLogin) as? Bool ?? false
        showMenuBarIcon = userDefaults.object(forKey: Keys.showMenuBarIcon) as? Bool ?? true
        autoUpdate = userDefaults.object(forKey: Keys.autoUpdate) as? Bool ?? false
        outputDirectoryPath = userDefaults.string(forKey: Keys.outputDirectory)
        defaultModelID = userDefaults.string(forKey: Keys.defaultModel) ?? "x4plus"
        defaultScale = userDefaults.object(forKey: Keys.defaultScale) as? Int ?? 4
        defaultOutputFormat = userDefaults.string(forKey: Keys.defaultOutputFormat) ?? "png"
    }
}
