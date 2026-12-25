import SwiftUI
import AppKit
import HandyBarKit

/// Main panel: all modules in a 4-column SF Symbols icon grid (available
/// first, planned grayed with a `Phase N` corner tag — owner-approved grid
/// redesign 2026-12-21), then a divider and the Settings / Check for Updates
/// / Quit footer.
struct HandyBarPanelView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @EnvironmentObject private var updates: UpdateController
    @EnvironmentObject private var launcher: LauncherSession

    private let registry = ModuleRegistry(modules: BuiltInModules.all)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                moduleGrid
                    .padding(.horizontal, 6)

                Divider()

                PanelFooterButton(titleKey: LocalizedStringKey("panel.settings")) {
                    openSettings()
                }

                PanelFooterButton(titleKey: LocalizedStringKey("panel.check-for-updates")) {
                    updates.checkNow()
                }

                // Quit: the app is LSUIElement (no Dock icon, owner decision
                // 2026-12-13), so this is the only in-app way to terminate.
                PanelFooterButton(titleKey: LocalizedStringKey("panel.quit")) {
                    NSApp.terminate(nil)
                }
            }
            .padding(.vertical, 8)
        }
        // Auto height (design: 2026-12-18-handybar-panel-autoheight): `List`
        // reported an unstable (lazy) ideal height on its first layout pass —
        // the panel opened clipped on the very first click, so a fixed
        // height (360) was the deterministic workaround. `ScrollView { VStack }`
        // reports a stable ideal height, so the panel sizes to its content and
        // the fixed height is gone; `maxHeight: 520` caps growth as modules
        // ship (scrolls beyond that). The module grid likewise chunks with
        // non-lazy `VStack`/`HStack` rows (R1 precedent) for the same reason.
        // If the first click ever clips or the panel mis-sizes (R1), fall back
        // to row-count height estimation (design J3, plan B).
        // Width 340: 4-column icon grid (owner-approved, design 2026-12-21; density tune 2026-12-22).
        .frame(width: 340)
        .frame(maxHeight: 520)
    }

    /// Available modules first, planned after, each in registry order
    /// (replaces pinnedModules + plannedGroups — planned join the same grid).
    private var allModules: [ToolModule] {
        registry.all.filter { $0.availability == .available }
            + registry.all.filter { $0.availability == .planned }
    }

    /// `allModules` chunked into rows of 4.
    private var moduleRows: [[ToolModule]] {
        let modules = allModules
        return stride(from: 0, to: modules.count, by: 4).map { start in
            Array(modules[start..<min(start + 4, modules.count)])
        }
    }

    /// Module area: non-lazy 4-column grid (R1 auto-height precedent — no
    /// `LazyVGrid`/`List`, they report an unstable ideal height on first show).
    /// Short rows are padded with `Color.clear` placeholders so every slot
    /// stays exactly 1/4 width.
    private var moduleGrid: some View {
        VStack(spacing: 3) {
            ForEach(Array(moduleRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 3) {
                    ForEach(row, id: \.id) { module in
                        ModuleGridCellView(module: module, onTap: onTap(for: module))
                    }
                    ForEach(0..<(4 - row.count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    // MARK: - Module tap routing (Task 9；地基④ D3 字典化)

    /// Module id → window id；后续模块上线按此扩展（地基④ D3）。
    private static let moduleWindowRouting: [String: String] = [
        "image-upscaler": "upscaler",
        "awake": "awake",
        "color-picker": "color-picker",
        "power-ocr": "power-ocr",
        "power-rename": "power-rename",
        "image-resizer": "image-resizer",
        "light-switch": "light-switch",
        "hosts": "hosts",
        "mouse-utils": "mouse-utils",
        "zoomit": "zoomit",
        "keyboard-manager": "keyboard-manager",
        "window-manager": "window-manager",
    ]

    /// Tap action for available module rows: open the module's window and
    /// hard-front it (LSUIElement activation can be refused — see ModuleWindow).
    /// Modules without a routed window tap to nothing — except ⑭ launcher,
    /// which shows its search panel instead.
    private func onTap(for module: ToolModule) -> (() -> Void)? {
        guard module.availability == .available else { return nil }
        // ⑭ launcher：无 Window scene（面板 only）——特例直调 session.show()，
        // 不走 moduleWindowRouting（已显示时 show 幂等 no-op）。
        if module.id == "launcher" {
            return { launcher.show() }
        }
        guard let windowID = Self.moduleWindowRouting[module.id] else { return nil }
        return {
            ModuleWindow.open(id: windowID, via: openWindow)
        }
    }
}

/// One icon-grid cell: SF Symbol icon above a two-line fixed label area
/// (constant row height regardless of label wrapping). Planned cells are
/// dimmed/disabled with a `Phase N` corner tag (approved mockup).
struct ModuleGridCellView: View {
    let module: ToolModule
    var onTap: (() -> Void)? = nil
    @State private var isHovering = false

    /// Module id → SF Symbol (app-layer mapping, `moduleWindowRouting`
    /// pattern — the Kit `ToolModule` protocol stays icon-free).
    private static let moduleIcons: [String: String] = [
        "image-upscaler": "arrow.up.left.and.arrow.down.right",
        "awake": "cup.and.saucer.fill",
        "color-picker": "eyedropper",
        "power-rename": "pencil.circle",
        "image-resizer": "arrow.down.right.and.arrow.up.left",
        "power-ocr": "text.viewfinder",
        "light-switch": "circle.lefthalf.filled",
        "hosts": "network",
        "mouse-utils": "cursorarrow.rays",
        "zoomit": "plus.magnifyingglass",
        "launcher": "magnifyingglass",
        "keyboard-manager": "keyboard",
        "window-manager": "macwindow",
    ]
    /// Fallback for future modules not yet mapped (all Phase 0-4 shipped
    /// modules are mapped — ⑯ window-manager joined 2026-12-25).
    private static let fallbackIcon = "puzzlepiece"

    private static let phaseTagFormat = NSLocalizedString(
        "panel.phase.tag",
        comment: "Trailing tag for planned modules, e.g. 'Phase 2'. %lld is the roadmap phase number."
    )

    private var isPlanned: Bool { module.availability == .planned }

    var body: some View {
        VStack(spacing: 2) {
            // Template rendering: the icon follows the primary content color
            // (light/dark adaptive), no hardcoded color.
            Image(systemName: Self.moduleIcons[module.id] ?? Self.fallbackIcon)
                .font(.system(size: 14))
            Text(LocalizedStringKey(module.titleKey))
                .font(.system(size: 10.5))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(height: 24)
        }
        .opacity(isPlanned ? 0.4 : 1)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovering && !isPlanned ? Color.secondary.opacity(0.15) : .clear)
        )
        .overlay(alignment: .topTrailing) {
            if isPlanned {
                Text(verbatim: String(format: Self.phaseTagFormat, module.roadmapPhase))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                    .padding(.trailing, 4)
            }
        }
        .onHover { isHovering = $0 }
        .disabled(isPlanned)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isPlanned else { return }
            onTap?()
        }
    }
}

/// Panel footer text button (Settings / Check for Updates / Quit): replaces
/// the former `List` rows' plain buttons; approximates the List row's rounded
/// hover highlight (design J1 — visual parity is owner-accepted, not pinned).
private struct PanelFooterButton: View {
    let titleKey: LocalizedStringKey
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(titleKey)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
                .padding(.horizontal, 8)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isHovering ? Color.secondary.opacity(0.15) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
