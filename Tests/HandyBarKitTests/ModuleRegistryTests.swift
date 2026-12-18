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
    func test_planned_modules_marked() {
        let reg = ModuleRegistry(modules: BuiltInModules.all)
        for id in ["light-switch"] {
            XCTAssertEqual(reg.module(id: id)?.availability, .planned, id)
            XCTAssertGreaterThanOrEqual(reg.module(id: id)?.roadmapPhase ?? 0, 2)
        }
    }
    func test_grouped_covers_every_module() {
        let reg = ModuleRegistry(modules: BuiltInModules.all)
        XCTAssertEqual(reg.grouped().reduce(0) { $0 + $1.modules.count }, BuiltInModules.all.count)
    }
}
