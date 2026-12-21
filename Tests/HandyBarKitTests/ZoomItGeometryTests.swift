import XCTest
import HandyBarKit
import CoreGraphics

/// ZoomItGeometry 纯函数测试（T1 brief，8 条钉值）：
/// 常量（T1-1）/ 滚轮步进（T1-2）/ 上限 clamp（T1-3）/ 下限 clamp（T1-4）/
/// 居中 + 四边 clamp（T1-5）/ 光标相对位置保持（T1-6）/ 平移 clamp（T1-7）/
/// 视图↔图像往返（T1-8，y 翻转钉值）。
/// 屏图像 = 2880×1800 px（1440×900 pt @2x）；几何全部在图像像素坐标空间。
final class ZoomItGeometryTests: XCTestCase {
    /// 屏图像尺寸（像素）：2880×1800 px = 1440×900 pt @2x。
    private let imageSize = CGSize(width: 2880, height: 1800)

    /// 1. 常量钉值：initialScale 2 / min 1 / max 8 / step 1.1 / 线宽 6 / 底衬 8（精度 1e-9）。
    func test_constants() {
        XCTAssertEqual(ZoomItGeometry.initialScale, 2.0, accuracy: 1e-9)
        XCTAssertEqual(ZoomItGeometry.minScale, 1.0, accuracy: 1e-9)
        XCTAssertEqual(ZoomItGeometry.maxScale, 8.0, accuracy: 1e-9)
        XCTAssertEqual(ZoomItGeometry.zoomStepFactor, 1.1, accuracy: 1e-9)
        XCTAssertEqual(ZoomItGeometry.annotationLineWidth, 6.0, accuracy: 1e-9)
        XCTAssertEqual(ZoomItGeometry.annotationUnderlayLineWidth, 8.0, accuracy: 1e-9)
    }

    /// 2. 滚轮步进：×1.1 / ÷1.1 / delta 0 不变（2×1.1 = 2.2；2/1.1 = 1.818181…）。
    func test_zoom_scale_step() {
        XCTAssertEqual(ZoomItGeometry.zoomScale(current: 2, delta: 1), 2.2, accuracy: 1e-9)
        XCTAssertEqual(ZoomItGeometry.zoomScale(current: 2, delta: -1), 1.818181818181818, accuracy: 1e-9)
        XCTAssertEqual(ZoomItGeometry.zoomScale(current: 2, delta: 0), 2.0)
    }

    /// 3. 上限 clamp：7.5×1.1⁵ ≈ 12.08 → 8；delta 巨大同样 → 8。
    func test_zoom_scale_clamps_max() {
        XCTAssertEqual(ZoomItGeometry.zoomScale(current: 7.5, delta: 5), 8.0)
        XCTAssertEqual(ZoomItGeometry.zoomScale(current: 7.5, delta: 100), 8.0)
    }

    /// 4. 下限 clamp：1.2/1.1⁵ ≈ 0.745 → 1。
    func test_zoom_scale_clamps_min() {
        XCTAssertEqual(ZoomItGeometry.zoomScale(current: 1.2, delta: -5), 1.0)
    }

    /// 5. 居中 + 四边 clamp（scale 2 → 可见 1440×900）：
    ///    cursor (1000, 900) → (280, 450)；(100, 100) → (0, 0)；(2800, 1750) → (1440, 900)。
    func test_visible_rect_centers_and_clamps() {
        let center = ZoomItGeometry.visibleRect(cursor: CGPoint(x: 1000, y: 900),
                                                imageSize: imageSize, scale: 2)
        XCTAssertEqual(center, CGRect(x: 280, y: 450, width: 1440, height: 900))

        let nearTopLeft = ZoomItGeometry.visibleRect(cursor: CGPoint(x: 100, y: 100),
                                                     imageSize: imageSize, scale: 2)
        XCTAssertEqual(nearTopLeft, CGRect(x: 0, y: 0, width: 1440, height: 900))

        let nearBottomRight = ZoomItGeometry.visibleRect(cursor: CGPoint(x: 2800, y: 1750),
                                                         imageSize: imageSize, scale: 2)
        XCTAssertEqual(nearBottomRight, CGRect(x: 1440, y: 900, width: 1440, height: 900))
    }

    /// 6. 光标图像点相对位置保持：current (280, 450, 1440, 900)、cursor (1000, 900)、
    ///    newScale 4 → t = 0.5/0.5 → (640, 675, 720, 450)；
    ///    edge：current (0, 0, 1440, 900)、cursor (100, 100)、newScale 4 → (50, 50, 720, 450)。
    func test_zoomed_visible_rect_preserves_cursor_point() {
        let mid = ZoomItGeometry.zoomedVisibleRect(current: CGRect(x: 280, y: 450, width: 1440, height: 900),
                                                   cursor: CGPoint(x: 1000, y: 900),
                                                   imageSize: imageSize,
                                                   newScale: 4)
        XCTAssertEqual(mid, CGRect(x: 640, y: 675, width: 720, height: 450))

        let edge = ZoomItGeometry.zoomedVisibleRect(current: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                                    cursor: CGPoint(x: 100, y: 100),
                                                    imageSize: imageSize,
                                                    newScale: 4)
        XCTAssertEqual(edge, CGRect(x: 50, y: 50, width: 720, height: 450))
    }

    /// 7. 平移 clamp（imageSize 2880×1800、visibleSize 1440×900）：
    ///    (−100, −50) → (0, 0)；(2000, 1500) → (1440, 900)；(500, 400) 原样。
    func test_pan_clamp() {
        let visibleSize = CGSize(width: 1440, height: 900)

        let near = ZoomItGeometry.clampedOrigin(desired: CGPoint(x: -100, y: -50),
                                                imageSize: imageSize, visibleSize: visibleSize)
        XCTAssertEqual(near, CGPoint(x: 0, y: 0))

        let far = ZoomItGeometry.clampedOrigin(desired: CGPoint(x: 2000, y: 1500),
                                               imageSize: imageSize, visibleSize: visibleSize)
        XCTAssertEqual(far, CGPoint(x: 1440, y: 900))

        let inside = ZoomItGeometry.clampedOrigin(desired: CGPoint(x: 500, y: 400),
                                                  imageSize: imageSize, visibleSize: visibleSize)
        XCTAssertEqual(inside, CGPoint(x: 500, y: 400))
    }

    /// 8. 视图↔图像往返（viewSize 1440×900、visibleRect (280, 450, 1440, 900)）：
    ///    视图中心 (720, 450) → 图像 (1000, 900)；视图 (0, 0)（左下）→ 图像左下 (280, 1350)
    ///    （y 翻转钉值）；视图 (0, 900)（左上）→ 图像左上 (280, 450)；
    ///    imageToView∘viewToImage 往返：(800, 700) → view (520, 650) → (800, 700)。
    func test_view_image_round_trip() {
        let viewSize = CGSize(width: 1440, height: 900)
        let visibleRect = CGRect(x: 280, y: 450, width: 1440, height: 900)

        let center = ZoomItGeometry.viewToImage(viewPoint: CGPoint(x: 720, y: 450),
                                                viewSize: viewSize, visibleRect: visibleRect)
        XCTAssertEqual(center, CGPoint(x: 1000, y: 900))

        let bottomLeft = ZoomItGeometry.viewToImage(viewPoint: CGPoint(x: 0, y: 0),
                                                    viewSize: viewSize, visibleRect: visibleRect)
        XCTAssertEqual(bottomLeft, CGPoint(x: 280, y: 1350))

        let topLeft = ZoomItGeometry.viewToImage(viewPoint: CGPoint(x: 0, y: 900),
                                                 viewSize: viewSize, visibleRect: visibleRect)
        XCTAssertEqual(topLeft, CGPoint(x: 280, y: 450))

        let view = ZoomItGeometry.imageToView(imagePoint: CGPoint(x: 800, y: 700),
                                              viewSize: viewSize, visibleRect: visibleRect)
        XCTAssertEqual(view, CGPoint(x: 520, y: 650))

        let back = ZoomItGeometry.viewToImage(viewPoint: view,
                                              viewSize: viewSize, visibleRect: visibleRect)
        XCTAssertEqual(back, CGPoint(x: 800, y: 700))
    }
}