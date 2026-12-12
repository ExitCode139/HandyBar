import Foundation
import Sparkle
import HandyBarKit

/// App-side adapter over Sparkle's `SUUpdater` — the injectable seam behind
/// `UpdateChecking`. This is a skeleton: it compiles and wires `UpdateController`
/// to Sparkle, but real activation (appcast URL + code signing) is a later
/// milestone. On unsigned dev builds `SUUpdater.shared().checkForUpdates(nil)`
/// may fail at runtime, which is acceptable for now.
final class SparkleUpdater: UpdateChecking {
    func checkForUpdates() {
        SUUpdater.shared().checkForUpdates(nil)
    }
}
