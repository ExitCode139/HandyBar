import Combine
import Foundation

/// Abstraction over the update mechanism so `UpdateController` can be unit
/// tested without Sparkle and the app can swap implementations later.
public protocol UpdateChecking: Sendable {
    /// Kick off an update check (e.g. Sparkle's `checkForUpdates:`).
    func checkForUpdates()
}

/// Thin seam around an `UpdateChecking`: holds the injected checker and
/// forwards `checkNow()` to it. It deliberately does **not** check on init —
/// the skeleton must not trigger update checks until Sparkle is fully enabled
/// (appcast + signing) in a later milestone (Review Focus #4).
public final class UpdateController: ObservableObject {
    private let checker: UpdateChecking

    public init(checker: UpdateChecking) {
        self.checker = checker
    }

    /// Manually trigger an update check. Wired to the panel footer and the
    /// 「检查更新…」/ "Check for Updates…" settings row.
    public func checkNow() {
        checker.checkForUpdates()
    }
}
