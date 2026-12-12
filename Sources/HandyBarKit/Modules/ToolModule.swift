import Foundation

/// A tool HandyBar can host in its menu bar panel.
public protocol ToolModule: Sendable {
    /// Stable machine identifier, e.g. `"image-upscaler"`.
    var id: String { get }
    /// String Catalog key for the display title, e.g. `"module.image-upscaler.title"`.
    var titleKey: String { get }
    /// Panel grouping bucket.
    var category: ModuleCategory { get }
    /// Roadmap phase in which the module ships; `1` is the v1 anchor, `2...4` are roadmap.
    var roadmapPhase: Int { get }
    /// Whether the module is usable now (`.available`) or only planned (`.planned`).
    var availability: ModuleAvailability { get }
}

/// Panel grouping bucket for modules.
public enum ModuleCategory: String, CaseIterable, Sendable {
    case productivity
    case utilities
    case system
}

/// Whether a module is usable in the current release.
public enum ModuleAvailability: Equatable, Sendable {
    case available
    case planned
}
