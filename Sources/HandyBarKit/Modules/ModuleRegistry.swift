import Foundation

/// Lookup and grouping facade over a list of modules.
public struct ModuleRegistry: Sendable {
    private let modules: [ToolModule]

    public init(modules: [ToolModule]) {
        self.modules = modules
    }

    /// All registered modules, in registration order.
    public var all: [ToolModule] { modules }

    /// The module with `id`, or `nil` when no module claims that id.
    public func module(id: String) -> ToolModule? {
        modules.first { $0.id == id }
    }

    /// Modules grouped by category, in `ModuleCategory.allCases` order; empty groups are skipped.
    public func grouped() -> [(category: ModuleCategory, modules: [ToolModule])] {
        var groups: [(category: ModuleCategory, modules: [ToolModule])] = []
        for category in ModuleCategory.allCases {
            let bucket = modules.filter { $0.category == category }
            if !bucket.isEmpty {
                groups.append((category: category, modules: bucket))
            }
        }
        return groups
    }
}
