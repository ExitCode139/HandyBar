import SwiftUI
import AppKit
import HandyBarKit

/// Main panel: available modules pinned at the top (v1 anchor), then planned
/// modules grouped by category, grayed out with a trailing `Phase N` tag.
struct HandyBarPanelView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @EnvironmentObject private var updates: UpdateController

    private let registry = ModuleRegistry(modules: BuiltInModules.all)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(pinnedModules, id: \.id) { module in
                    ModuleRowView(module: module, onTap: onTap(for: module))
                }
                ForEach(plannedGroups, id: \.category) { group in
                    Text(LocalizedStringKey(Self.categoryTitleKey(group.category)))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                        .padding(.horizontal, 8)
                    ForEach(group.modules, id: \.id) { module in
                        ModuleRowView(module: module, onTap: onTap(for: module))
                    }
                }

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
        // ship (scrolls beyond that). If the first click ever clips or the
        // panel mis-sizes (R1), fall back to row-count height estimation
        // (design J3, plan B).
        .frame(width: 300)
        .frame(maxHeight: 520)
    }

    /// Available modules hoisted to the top of the panel (v1 anchor: image-upscaler).
    private var pinnedModules: [ToolModule] {
        registry.all.filter { $0.availability == .available }
    }

    /// Planned modules per category, in `ModuleCategory.allCases` order; empty groups skipped.
    private var plannedGroups: [(category: ModuleCategory, modules: [ToolModule])] {
        var groups: [(category: ModuleCategory, modules: [ToolModule])] = []
        for group in registry.grouped() {
            let planned = group.modules.filter { $0.availability == .planned }
            if !planned.isEmpty {
                groups.append((category: group.category, modules: planned))
            }
        }
        return groups
    }

    private static func categoryTitleKey(_ category: ModuleCategory) -> String {
        "category.\(category.rawValue).title"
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
    ]

    /// Tap action for available module rows: open the module's window and
    /// hard-front it (LSUIElement activation can be refused — see ModuleWindow).
    /// Modules without a routed window tap to nothing.
    private func onTap(for module: ToolModule) -> (() -> Void)? {
        guard module.availability == .available,
              let windowID = Self.moduleWindowRouting[module.id] else { return nil }
        return {
            ModuleWindow.open(id: windowID, via: openWindow)
        }
    }
}

/// One module row: localized title; planned rows are grayed/disabled with a
/// trailing `Phase N` tag (approved mockup, screen 1). Available rows can
/// carry a tap action (Task 9: opens the upscaler window); planned rows stay
/// disabled and ignore it.
struct ModuleRowView: View {
    let module: ToolModule
    var onTap: (() -> Void)? = nil
    @State private var isHovering = false

    private var isPlanned: Bool { module.availability == .planned }

    var body: some View {
        HStack(spacing: 8) {
            Text(LocalizedStringKey(module.titleKey))
                .foregroundStyle(isPlanned ? Color.secondary : Color.accentColor)
            Spacer()
            if isPlanned {
                Text(verbatim: String(format: Self.phaseTagFormat, module.roadmapPhase))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovering && !isPlanned ? Color.secondary.opacity(0.15) : .clear)
        )
        .onHover { isHovering = $0 }
        .disabled(isPlanned)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isPlanned else { return }
            onTap?()
        }
    }

    private static let phaseTagFormat = NSLocalizedString(
        "panel.phase.tag",
        comment: "Trailing tag for planned modules, e.g. 'Phase 2'. %lld is the roadmap phase number."
    )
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
