import SwiftUI
import AppKit

/// Hard-front a module's `Window` scene after asking SwiftUI to open it.
///
/// Why this exists (owner-reported 2026-12-19, LightSwitch acceptance): HandyBar
/// is LSUIElement. For such apps `NSApp.activate(ignoringOtherApps:)` is only a
/// *request* — macOS 14+ cooperative activation can refuse it (Apple DTS
/// FB23508310; the ColorPicker overlay hit the same wall and documents it at
/// PickerOverlayWindow.swift). When refused, a window SwiftUI orders front lands
/// *beneath* the frontmost app's windows (console: "Window … ordered front from a
/// non-active application and may order beneath the active application's
/// windows"), so re-clicking the menu-bar row appears to do nothing.
///
/// Fix: look the NSWindow up by scene id (which is exactly its
/// `identifier.rawValue` — verified with a minimal SwiftUI probe, 2026-12-19)
/// and hard-order it front with `makeKeyAndOrderFront` + `orderFrontRegardless`
/// — the same pattern the overlay windows use. `orderFrontRegardless` works even
/// when activation was refused, which is exactly the case that previously failed.
///
/// Two paths:
/// - **Already-open window (the re-click case):** front it immediately — no need
///   to wait for a runloop turn. This is the owner's reported scenario.
/// - **Newly-opened window:** SwiftUI builds it over the next runloop turn(s), so
///   poll briefly (bounded) and front it as soon as it exists.
@MainActor
enum ModuleWindow {
    /// Open (or focus) the `Window` scene `id` and guarantee it ends up front.
    ///
    /// - Parameter openWindow: the `\.openWindow` environment action, captured
    ///   from the calling view (a panel module row, or the menu-bar label's
    ///   launch hook).
    static func open(id: String, via openWindow: OpenWindowAction) {
        openWindow(id: id)
        // Best-effort activation; may be refused for LSUIElement (see doc).
        NSApp.activate(ignoringOtherApps: true)
        // Already-open window (re-click): front immediately.
        if front(id) { return }
        // Newly-opened window: SwiftUI creates it over the next loop turn(s).
        Task { @MainActor in
            for _ in 0..<8 {
                await Task.yield()
                if front(id) { return }
            }
        }
    }

    /// Order the scene-`id` window front if it exists. Returns whether it was found.
    @discardableResult
    private static func front(_ id: String) -> Bool {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == id }) else {
            return false
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        return true
    }
}