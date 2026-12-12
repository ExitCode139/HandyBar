import SwiftUI
import HandyBarKit

/// Main panel: available modules pinned at the top (v1 anchor), then planned
/// modules grouped by category, grayed out with a trailing `Phase N` tag.
struct HandyBarPanelView: View {
    @Environment(\.openSettings) private var openSettings
    @EnvironmentObject private var updates: UpdateController

    private let registry = ModuleRegistry(modules: BuiltInModules.all)

    var body: some View {
        List {
            ForEach(pinnedModules, id: \.id) { module in
                ModuleRowView(module: module)
            }
            ForEach(plannedGroups, id: \.category) { group in
                Section {
                    ForEach(group.modules, id: \.id) { module in
                        ModuleRowView(module: module)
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
        }
        .frame(width: 300)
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
}

/// One module row: localized title; planned rows are grayed/disabled with a
/// trailing `Phase N` tag (approved mockup, screen 1).
struct ModuleRowView: View {
    let module: ToolModule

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
    }

    private static let phaseTagFormat = NSLocalizedString(
        "panel.phase.tag",
        comment: "Trailing tag for planned modules, e.g. 'Phase 2'. %lld is the roadmap phase number."
    )
}
