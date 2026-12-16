import XCTest
import HandyBarKit

/// CapturedRegion 索引/语义测试（T2 brief）：行主序 index = y*width+x，
/// CG 坐标语义 y 向下；四边越界 → nil；畸形构造（count ≠ width*height）
/// 由 Mock 侧防御（不变量不得外泄——下游 pixel()/UI 都假设它成立）。
final class CapturedRegionTests: XCTestCase {
    /// 2×3 区域（origin 100,200），行主序填充：
    /// 行 0：(1,1,1) (2,2,2)；行 1：(3,3,3) (4,4,4)；行 2：(5,5,5) (6,6,6)。
    private func makeRegion() -> CapturedRegion {
        let pixels = [
            RGBA(r: 1, g: 1, b: 1, a: 255), RGBA(r: 2, g: 2, b: 2, a: 255),
            RGBA(r: 3, g: 3, b: 3, a: 255), RGBA(r: 4, g: 4, b: 4, a: 255),
            RGBA(r: 5, g: 5, b: 5, a: 255), RGBA(r: 6, g: 6, b: 6, a: 255),
        ]
        return CapturedRegion(pixels: pixels, width: 2, height: 3,
                              originX: 100, originY: 200)
    }

    // 1. 合法索引：index = y*width+x（行主序，CG y 向下）逐点钉死
    func test_pixel_valid_coordinates_return_row_major_values() {
        let region = makeRegion()
        XCTAssertEqual(region.pixel(x: 0, y: 0), RGBA(r: 1, g: 1, b: 1, a: 255))
        XCTAssertEqual(region.pixel(x: 1, y: 0), RGBA(r: 2, g: 2, b: 2, a: 255))
        XCTAssertEqual(region.pixel(x: 0, y: 1), RGBA(r: 3, g: 3, b: 3, a: 255))
        XCTAssertEqual(region.pixel(x: 1, y: 1), RGBA(r: 4, g: 4, b: 4, a: 255))
        XCTAssertEqual(region.pixel(x: 0, y: 2), RGBA(r: 5, g: 5, b: 5, a: 255))
        XCTAssertEqual(region.pixel(x: 1, y: 2), RGBA(r: 6, g: 6, b: 6, a: 255))
    }

    // 2. 四边越界 → nil（左 x<0 / 上 y<0 / 右 x≥width / 下 y≥height）
    func test_pixel_out_of_bounds_returns_nil_on_all_four_sides() {
        let region = makeRegion() // width=2 height=3
        XCTAssertNil(region.pixel(x: -1, y: 0))  // 左
        XCTAssertNil(region.pixel(x: 0, y: -1))  // 上
        XCTAssertNil(region.pixel(x: 2, y: 0))   // 右（x == width）
        XCTAssertNil(region.pixel(x: 0, y: 3))   // 下（y == height）
    }

    // 3. 畸形构造由 Mock 侧防御：width=2 height=3 应含 6 像素却只给 3 个
    //    → Mock 绝不外泄该区域，captureRect 返回 nil（不崩溃）。
    func test_mock_defends_region_with_inconsistent_pixel_count() {
        let engine = MockColorCaptureEngine()
        engine.isAuthorized = true
        engine.result = CapturedRegion(pixels: [
            RGBA(r: 1, g: 0, b: 0, a: 255),
            RGBA(r: 2, g: 0, b: 0, a: 255),
            RGBA(r: 3, g: 0, b: 0, a: 255),
        ], width: 2, height: 3, originX: 0, originY: 0)
        XCTAssertNil(engine.captureRect(x: 0, y: 0, width: 2, height: 3, screen: 0))
        // 参数照常记录（防御不吞调用记录）
        XCTAssertEqual(engine.lastCapture?.x, 0)
        XCTAssertEqual(engine.lastCapture?.screen, 0)
    }

    // 4. Mock 缝基本契约：合法区域原样通过 + 最近一次参数记录 + 未配置 → nil
    func test_mock_passes_configured_region_and_records_last_call() {
        let engine = MockColorCaptureEngine()
        XCTAssertFalse(engine.isAuthorized)                 // 默认未授权
        XCTAssertNil(engine.captureRect(x: 0, y: 0, width: 1, height: 1, screen: 0))

        let region = makeRegion()
        engine.result = region
        let returned = engine.captureRect(x: 100, y: 200, width: 2, height: 3, screen: 1)
        // CapturedRegion 只钉 Sendable（非 Equatable）→ 逐字段断言原样通过
        XCTAssertNotNil(returned)
        XCTAssertEqual(returned?.pixels, region.pixels)
        XCTAssertEqual(returned?.width, region.width)
        XCTAssertEqual(returned?.height, region.height)
        XCTAssertEqual(returned?.originX, region.originX)
        XCTAssertEqual(returned?.originY, region.originY)
        XCTAssertEqual(engine.lastCapture?.x, 100)
        XCTAssertEqual(engine.lastCapture?.y, 200)
        XCTAssertEqual(engine.lastCapture?.width, 2)
        XCTAssertEqual(engine.lastCapture?.height, 3)
        XCTAssertEqual(engine.lastCapture?.screen, 1)
    }
}