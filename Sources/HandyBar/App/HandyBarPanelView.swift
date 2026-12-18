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
        List {
            ForEach(pinnedModules, id: \.id) { module in
                ModuleRowView(module: module, onTap: onTap(for: module))
            }
            ForEach(plannedGroups, id: \.category) { group in
                Section {
                    ForEach(group.modules, id: \.id) { module in
                        ModuleRowView(module: module, onTap: onTap(for: module))
                    }
                } header: {
                    Text(LocalizedStringKey(Self.categoryTitleKey(group.category)))
                }
            }

            Button {
                openSettings()
            } label: {
                HStack {
                    Text(LocalizedStringKey("panel.settings"))
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            Button {
                updates.checkNow()
            } label: {
                HStack {
                    Text(LocalizedStringKey("panel.check-for-updates"))
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            // Quit: the app is LSUIElement (no Dock icon, owner decision
            // 2026-12-13), so this is the only in-app way to terminate.
            Button {
                NSApp.terminate(nil)
            } label: {
                HStack {
                    Text(LocalizedStringKey("panel.quit"))
                    Spacer()
                }
            }
            .buttonStyle(.plain)
        }
        // Explicit height: `MenuBarExtra(.window)` sizes the panel to the
        // content's ideal size, but a `List` reports an unstable (lazy) height
        // on its first layout pass — so the panel opened clipped on the very
        // first click and only sized correctly once the layout was cached.
        // A deterministic height makes the first display correct. (~12 rows:
        // 7 modules + 2 section headers + 3 buttons ≈ 340pt; 360 leaves headroom.)
        .frame(width: 300, height: 360)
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
    ]

    /// Tap action for available module rows: open the module's window and
    /// front it (LSUIElement apps don't come to the front on their own).
    /// Modules without a routed window tap to nothing.
    private func onTap(for module: ToolModule) -> (() -> Void)? {
        guard module.availability == .available,
              let windowID = Self.moduleWindowRouting[module.id] else { return nil }
        return {
            openWindow(id: windowID)
            NSApp.activate(ignoringOtherApps: true)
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
