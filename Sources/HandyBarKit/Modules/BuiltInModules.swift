import Foundation

/// The module list shipped with the app shell (Phase 0).
public enum BuiltInModules {
    /// `image-upscaler` is the v1 anchor (available, phase 1); `awake`,
    /// `color-picker`, `power-ocr`, `power-rename`, `image-resizer`,
    /// `light-switch` and `hosts` are available (phase 2); `mouse-utils`
    /// and `zoomit` join the roster (phase 3); `launcher` joins the roster (phase 3);
    /// `keyboard-manager` joins the roster (phase 3, first `.system` module);
    /// `window-manager` joins the roster (phase 4, second `.system` module)
    /// — (13 modules, all available).
    public static let all: [ToolModule] = [
        ImageUpscalerModule(),
        AwakeModule(),
        ColorPickerModule(),
        PowerRenameModule(),
        ImageResizerModule(),
        PowerOCRModule(),
        LightSwitchModule(),
        HostsModule(),
        MouseUtilsModule(),
        ZoomItModule(),
        LauncherModule(),
        KeyboardManagerModule(),
        WindowManagerModule(),
    ]
}

struct ImageUpscalerModule: ToolModule {
    var id: String { "image-upscaler" }
    var titleKey: String { "module.image-upscaler.title" }
    var category: ModuleCategory { .utilities }
    var roadmapPhase: Int { 1 }
    var availability: ModuleAvailability { .available }
}

struct AwakeModule: ToolModule {
    var id: String { "awake" }
    var titleKey: String { "module.awake.title" }
    var category: ModuleCategory { .productivity }
    var roadmapPhase: Int { 2 }
    var availability: ModuleAvailability { .available }
}

struct ColorPickerModule: ToolModule {
    var id: String { "color-picker" }
    var titleKey: String { "module.color-picker.title" }
    var category: ModuleCategory { .productivity }
    var roadmapPhase: Int { 2 }
    var availability: ModuleAvailability { .available }
}

struct PowerRenameModule: ToolModule {
    var id: String { "power-rename" }
    var titleKey: String { "module.power-rename.title" }
    var category: ModuleCategory { .productivity }
    var roadmapPhase: Int { 2 }
    var availability: ModuleAvailability { .available }
}

struct ImageResizerModule: ToolModule {
    var id: String { "image-resizer" }
    var titleKey: String { "module.image-resizer.title" }
    var category: ModuleCategory { .productivity }
    var roadmapPhase: Int { 2 }
    var availability: ModuleAvailability { .available }
}

struct PowerOCRModule: ToolModule {
    var id: String { "power-ocr" }
    var titleKey: String { "module.power-ocr.title" }
    var category: ModuleCategory { .utilities }
    var roadmapPhase: Int { 2 }
    var availability: ModuleAvailability { .available }
}

struct LightSwitchModule: ToolModule {
    var id: String { "light-switch" }
    var titleKey: String { "module.light-switch.title" }
    var category: ModuleCategory { .utilities }
    var roadmapPhase: Int { 2 }
    var availability: ModuleAvailability { .available }
}

struct HostsModule: ToolModule {
    var id: String { "hosts" }
    var titleKey: String { "module.hosts.title" }
    var category: ModuleCategory { .utilities }
    var roadmapPhase: Int { 2 }
    var availability: ModuleAvailability { .available }
}

struct MouseUtilsModule: ToolModule {
    var id: String { "mouse-utils" }
    var titleKey: String { "module.mouse-utils.title" }
    var category: ModuleCategory { .utilities }
    var roadmapPhase: Int { 3 }
    var availability: ModuleAvailability { .available }
}

struct ZoomItModule: ToolModule {
    var id: String { "zoomit" }
    var titleKey: String { "module.zoomit.title" }
    var category: ModuleCategory { .utilities }
    var roadmapPhase: Int { 3 }
    var availability: ModuleAvailability { .available }
}

struct LauncherModule: ToolModule {
    var id: String { "launcher" }
    var titleKey: String { "module.launcher.title" }
    var category: ModuleCategory { .productivity }
    var roadmapPhase: Int { 3 }
    var availability: ModuleAvailability { .available }
}

struct KeyboardManagerModule: ToolModule {
    var id: String { "keyboard-manager" }
    var titleKey: String { "module.keyboard-manager.title" }
    var category: ModuleCategory { .system }   // 设计 D5：首个 .system 实例
    var roadmapPhase: Int { 3 }
    var availability: ModuleAvailability { .available }
}

struct WindowManagerModule: ToolModule {
    var id: String { "window-manager" }
    var titleKey: String { "module.window-manager.title" }
    var category: ModuleCategory { .system }   // 设计 D10：第二个 .system 实例（⑮ 同族）
    var roadmapPhase: Int { 4 }
    var availability: ModuleAvailability { .available }
}
