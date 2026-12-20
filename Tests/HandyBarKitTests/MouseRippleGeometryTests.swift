import XCTest
import HandyBarKit
import CoreGraphics

/// MouseRippleGeometry 纯函数测试（T1 brief，8 条钉值）：
/// 居中于光标（T1-1）/ 四边 clamp（T1-2..5，P3）/ 非零原点屏平移不变性（T1-6，Review Focus 4）/
/// defaultRippleSize == 120（T1-7，P1）/ 离屏光标回退 clamp 后 frame（T1-8）。
/// 测试屏 frame = (0, 0, 1440, 900)；size 用 defaultRippleSize（P14）。
final class MouseRippleGeometryTests: XCTestCase {
    private let screenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)

    /// 1. 居中于光标：cursor (720, 450) → origin (660, 390)，size 120×120。
    func test_centered_on_cursor() {
        let frame = MouseRippleGeometry.overlayFrame(cursor: CGPoint(x: 720, y: 450),
                                                     screenFrame: screenFrame,
                                                     size: MouseRippleGeometry.defaultRippleSize)
        XCTAssertEqual(frame, CGRect(x: 660, y: 390, width: 120, height: 120))
    }

    /// 2. 左缘 clamp：cursor (10, 450) → origin x = clamp(−50, 0, 1320) = 0 → (0, 390)。
    func test_clamps_at_left_edge() {
        let frame = MouseRippleGeometry.overlayFrame(cursor: CGPoint(x: 10, y: 450),
                                                     screenFrame: screenFrame,
                                                     size: MouseRippleGeometry.defaultRippleSize)
        XCTAssertEqual(frame.origin, CGPoint(x: 0, y: 390))
    }

    /// 3. 右缘 clamp：cursor (1430, 450) → origin x = clamp(1370, 0, 1320) = 1320 → (1320, 390)。
    func test_clamps_at_right_edge() {
        let frame = MouseRippleGeometry.overlayFrame(cursor: CGPoint(x: 1430, y: 450),
                                                     screenFrame: screenFrame,
                                                     size: MouseRippleGeometry.defaultRippleSize)
        XCTAssertEqual(frame.origin, CGPoint(x: 1320, y: 390))
    }

    /// 4. 上缘 clamp：cursor (720, 5) → origin y = clamp(−55, 0, 780) = 0 → (660, 0)。
    func test_clamps_at_top_edge() {
        let frame = MouseRippleGeometry.overlayFrame(cursor: CGPoint(x: 720, y: 5),
                                                     screenFrame: screenFrame,
                                                     size: MouseRippleGeometry.defaultRippleSize)
        XCTAssertEqual(frame.origin, CGPoint(x: 660, y: 0))
    }

    /// 5. 下缘 clamp：cursor (720, 895) → origin y = clamp(835, 0, 780) = 780 → (660, 780)。
    func test_clamps_at_bottom_edge() {
        let frame = MouseRippleGeometry.overlayFrame(cursor: CGPoint(x: 720, y: 895),
                                                     screenFrame: screenFrame,
                                                     size: MouseRippleGeometry.defaultRippleSize)
        XCTAssertEqual(frame.origin, CGPoint(x: 660, y: 780))
    }

    /// 6. 非零原点屏（多屏平移不变性，Review Focus 4）：screenFrame = (1440, 0, 1920, 1080)，
    ///    cursor (1440, 0)（左上角）→ origin (1440, 0)。
    func test_clamps_at_corner_on_secondary_screen() {
        let secondaryScreen = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let frame = MouseRippleGeometry.overlayFrame(cursor: CGPoint(x: 1440, y: 0),
                                                     screenFrame: secondaryScreen,
                                                     size: MouseRippleGeometry.defaultRippleSize)
        XCTAssertEqual(frame.origin, CGPoint(x: 1440, y: 0))
    }

    /// 7. 默认涟漪直径钉死 120（P1）。
    func test_default_ripple_size_is_120() {
        XCTAssertEqual(MouseRippleGeometry.defaultRippleSize, 120)
    }

    /// 8. 离屏光标回退 clamp 后 frame：cursor (−50, −50) → (0, 0)；
    ///    cursor (2000, 2000) → (1320, 780)（两断言一测试）。
    func test_offscreen_cursor_falls_back_to_clamped_frame() {
        let near = MouseRippleGeometry.overlayFrame(cursor: CGPoint(x: -50, y: -50),
                                                    screenFrame: screenFrame,
                                                    size: MouseRippleGeometry.defaultRippleSize)
        XCTAssertEqual(near.origin, CGPoint(x: 0, y: 0))

        let far = MouseRippleGeometry.overlayFrame(cursor: CGPoint(x: 2000, y: 2000),
                                                   screenFrame: screenFrame,
                                                   size: MouseRippleGeometry.defaultRippleSize)
        XCTAssertEqual(far.origin, CGPoint(x: 1320, y: 780))
    }
}