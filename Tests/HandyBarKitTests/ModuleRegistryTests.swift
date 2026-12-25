import XCTest
import HandyBarKit

final class ModuleRegistryTests: XCTestCase {
    func test_upscaler_is_available_phase1() {
        let u = ModuleRegistry(modules: BuiltInModules.all).module(id: "image-upscaler")
        XCTAssertEqual(u?.availability, .available); XCTAssertEqual(u?.roadmapPhase, 1)
    }
    func test_awake_is_available_phase2() {
        let a = ModuleRegistry(modules: BuiltInModules.all).module(id: "awake")
        XCTAssertEqual(a?.availability, .available); XCTAssertEqual(a?.roadmapPhase, 2)
    }
    func test_colorpicker_is_available_phase2() {
        let c = ModuleRegistry(modules: BuiltInModules.all).module(id: "color-picker")
        XCTAssertEqual(c?.availability, .available); XCTAssertEqual(c?.roadmapPhase, 2)
    }
    func test_powerocr_is_available_phase2() {
        let o = ModuleRegistry(modules: BuiltInModules.all).module(id: "power-ocr")
        XCTAssertEqual(o?.availability, .available); XCTAssertEqual(o?.roadmapPhase, 2)
    }
    func test_powerrename_is_available_phase2() {
        let r = ModuleRegistry(modules: BuiltInModules.all).module(id: "power-rename")
        XCTAssertEqual(r?.availability, .available); XCTAssertEqual(r?.roadmapPhase, 2)
    }
    func test_imageresizer_is_available_phase2() {
        let i = ModuleRegistry(modules: BuiltInModules.all).module(id: "image-resizer")
        XCTAssertEqual(i?.availability, .available); XCTAssertEqual(i?.roadmapPhase, 2)
    }
    func test_lightswitch_is_available_phase2() {
        let l = ModuleRegistry(modules: BuiltInModules.all).module(id: "light-switch")
        XCTAssertEqual(l?.availability, .available); XCTAssertEqual(l?.roadmapPhase, 2)
    }
    func test_hosts_is_available_phase2() {
        let h = ModuleRegistry(modules: BuiltInModules.all).module(id: "hosts")
        XCTAssertEqual(h?.availability, .available); XCTAssertEqual(h?.roadmapPhase, 2)
    }
    func test_mouseutils_is_available_phase3() {
        let m = ModuleRegistry(modules: BuiltInModules.all).module(id: "mouse-utils")
        XCTAssertEqual(m?.availability, .available); XCTAssertEqual(m?.roadmapPhase, 3)
    }
    func test_zoomit_is_available_phase3() {
        let z = ModuleRegistry(modules: BuiltInModules.all).module(id: "zoomit")
        XCTAssertEqual(z?.availability, .available); XCTAssertEqual(z?.roadmapPhase, 3)
    }
    func test_launcher_is_available_phase3() {
        let l = ModuleRegistry(modules: BuiltInModules.all).module(id: "launcher")
        XCTAssertEqual(l?.availability, .available); XCTAssertEqual(l?.roadmapPhase, 3)
    }
    func test_keyboard_manager_is_available_phase3() {
        let k = ModuleRegistry(modules: BuiltInModules.all).module(id: "keyboard-manager")
        XCTAssertEqual(k?.availability, .available); XCTAssertEqual(k?.roadmapPhase, 3)
    }
    func test_window_manager_is_available_phase4() {
        let w = ModuleRegistry(modules: BuiltInModules.all).module(id: "window-manager")
        XCTAssertEqual(w?.availability, .available); XCTAssertEqual(w?.roadmapPhase, 4)
    }
    func test_no_planned_modules_remain() {
        // Registry 收官态钉值：BuiltInModules.all 全部 available（不再有 planned；Phase 4 ⑯ window-manager 入册——13 模块，不变量仍全 available）。
        for module in BuiltInModules.all {
            XCTAssertEqual(module.availability, .available, module.id)
        }
    }
    func test_grouped_covers_every_module() {
        let reg = ModuleRegistry(modules: BuiltInModules.all)
        XCTAssertEqual(reg.grouped().reduce(0) { $0 + $1.modules.count }, BuiltInModules.all.count)
    }
}
