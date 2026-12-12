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

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        launchAtLogin = userDefaults.object(forKey: Keys.launchAtLogin) as? Bool ?? false
        showMenuBarIcon = userDefaults.object(forKey: Keys.showMenuBarIcon) as? Bool ?? true
        autoUpdate = userDefaults.object(forKey: Keys.autoUpdate) as? Bool ?? false
    }
}
