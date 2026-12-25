import XCTest
import HandyBarKit

/// ⑯ Window Manager Kit 纯几何引擎测试（计划 Task 1 Step 1，16 测，全部精确断言）。
/// 屏样本钉值 screen0 = (0, 25, 1440, 875)（maxX = 1440 / maxY = 900）；
/// 奇数宽屏样本 width 1441 → half = 720.5（CGFloat 精确，Review Focus 1）。
final class WindowManagerSnapTests: XCTestCase {
    /// 屏样本：menu bar 25pt 的 visibleFrame（计划钉值）。
    private let screen0 = SnapFrame(x: 0, y: 25, width: 1440, height: 875)

    // 1. 左半精确值；windowFrame 任意值同结果——钉「v1 不消费 windowFrame」
    func test_target_frame_left_half_exact() {
        let expected = SnapFrame(x: 0, y: 25, width: 720, height: 875)
        XCTAssertEqual(
            SnapGeometry.targetFrame(for: .leftHalf, windowFrame: screen0, screenVisibleFrame: screen0),
            expected
        )
        let offscreen = SnapFrame(x: 9999, y: -500, width: 50, height: 50)
        XCTAssertEqual(
            SnapGeometry.targetFrame(for: .leftHalf, windowFrame: offscreen, screenVisibleFrame: screen0),
            expected
        )
    }

    // 2. 右半精确值：x = maxX − w/2 = 1440 − 720 = 720
    func test_target_frame_right_half_exact() {
        XCTAssertEqual(
            SnapGeometry.targetFrame(for: .rightHalf, windowFrame: screen0, screenVisibleFrame: screen0),
            SnapFrame(x: 720, y: 25, width: 720, height: 875)
        )
    }

    // 3. 最大化 == 整 screen 原样（Equatable）
    func test_target_frame_maximize_equals_screen() {
        XCTAssertEqual(
            SnapGeometry.targetFrame(for: .maximize, windowFrame: screen0, screenVisibleFrame: screen0),
            screen0
        )
    }

    // 4. 奇数宽屏 1441 → half 720.5 精确平铺：left.maxX == right.minX（无缝无叠，Review Focus 1）
    func test_target_frame_odd_width_exact_tiling() {
        let oddScreen = SnapFrame(x: 0, y: 25, width: 1441, height: 875)
        let left = SnapGeometry.targetFrame(for: .leftHalf, windowFrame: oddScreen, screenVisibleFrame: oddScreen)
        let right = SnapGeometry.targetFrame(for: .rightHalf, windowFrame: oddScreen, screenVisibleFrame: oddScreen)
        XCTAssertEqual(left, SnapFrame(x: 0, y: 25, width: 720.5, height: 875))
        XCTAssertEqual(right, SnapFrame(x: 720.5, y: 25, width: 720.5, height: 875))
        XCTAssertEqual(left.maxX, right.minX)
    }

    // 5. windowFrame 全 off-screen → 三 target 结果均 ⊆ screen0（夹取由「screen 派生」构造保证）
    func test_target_frame_result_subset_screen() {
        let offscreen = SnapFrame(x: 9999, y: -500, width: 50, height: 50)
        for target in SnapTarget.allCases {
            let r = SnapGeometry.targetFrame(for: target, windowFrame: offscreen, screenVisibleFrame: screen0)
            XCTAssertGreaterThanOrEqual(r.minX, 0)
            XCTAssertLessThanOrEqual(r.maxX, 1440)
            XCTAssertGreaterThanOrEqual(r.minY, 25)
            XCTAssertLessThanOrEqual(r.maxY, 900)
        }
    }

    // 6. 命中：origin (1500, 300) ∈ 第二屏 [1440, 3360) × [0, 1080) → 返回第二屏 visibleFrame 原样
    func test_screen_containing_hit() {
        let second = SnapFrame(x: 1440, y: 0, width: 1920, height: 1080)
        let window = SnapFrame(x: 1500, y: 300, width: 100, height: 100)
        XCTAssertEqual(SnapGeometry.screenContaining(windowFrame: window, screenVisibles: [screen0, second]), second)
    }

    // 7. half-open 边界 + miss nil（Review Focus 2）：minX 闭、maxX 开；y 同语义
    func test_screen_containing_miss_and_half_open_bounds() {
        let second = SnapFrame(x: 1440, y: 0, width: 1920, height: 1080)
        let visibles = [screen0, second]
        // origin (1440, 300)：== 第二屏 minX（闭）→ 第二屏命中；screen0 maxX 半开排除
        XCTAssertEqual(
            SnapGeometry.screenContaining(windowFrame: SnapFrame(x: 1440, y: 300, width: 10, height: 10), screenVisibles: visibles),
            second
        )
        // origin (3360, 300) == 第二屏 maxX（开）→ nil
        XCTAssertNil(
            SnapGeometry.screenContaining(windowFrame: SnapFrame(x: 3360, y: 300, width: 10, height: 10), screenVisibles: visibles)
        )
        // origin (5000, 5000) 两屏外 → nil
        XCTAssertNil(
            SnapGeometry.screenContaining(windowFrame: SnapFrame(x: 5000, y: 5000, width: 10, height: 10), screenVisibles: visibles)
        )
        // y 边界：(100, 25) == screen0 minY（闭）→ screen0；(100, 900) == screen0 maxY（开，无他屏覆盖）→ nil
        XCTAssertEqual(
            SnapGeometry.screenContaining(windowFrame: SnapFrame(x: 100, y: 25, width: 10, height: 10), screenVisibles: visibles),
            screen0
        )
        XCTAssertNil(
            SnapGeometry.screenContaining(windowFrame: SnapFrame(x: 100, y: 900, width: 10, height: 10), screenVisibles: visibles)
        )
    }

    // 8. isSameFrame 逐分量容差：≤ 2.0 true / 2.1 false；width-only 同判；默认容差 = 2（Review Focus 3）
    func test_is_same_frame_tolerance_boundary() {
        let a = SnapFrame(x: 0, y: 0, width: 100, height: 100)
        let b1 = SnapFrame(x: 1.9, y: 0, width: 100, height: 100)
        let b2 = SnapFrame(x: 2.0, y: 0, width: 100, height: 100)
        let b3 = SnapFrame(x: 2.1, y: 0, width: 100, height: 100)
        let b4 = SnapFrame(x: 0, y: 0, width: 102.01, height: 100)
        XCTAssertTrue(SnapGeometry.isSameFrame(a, b1))
        XCTAssertTrue(SnapGeometry.isSameFrame(a, b2))
        XCTAssertFalse(SnapGeometry.isSameFrame(a, b3))
        XCTAssertFalse(SnapGeometry.isSameFrame(a, b4))
        // 默认容差 = 2：不带 tolerance 参数调用与显式 2.0 行为一致
        XCTAssertTrue(SnapGeometry.isSameFrame(a, b2))
        XCTAssertFalse(SnapGeometry.isSameFrame(a, b3))
    }

    // 9. remember → has true + restore 精确值
    func test_snap_history_remember_restore_has() {
        let history = SnapHistory()
        let key = WindowIdentityKey(pid: 100, title: "Safari", subrole: "AXStandardWindow", index: 0)
        let frame = SnapFrame(x: 10, y: 20, width: 300, height: 200)
        history.remember(key: key, frame: frame)
        XCTAssertTrue(history.hasHistory(for: key))
        XCTAssertEqual(history.restoreFrame(for: key), frame)
    }

    // 10. 未知 key → restore nil + has false
    func test_snap_history_restore_nil_when_absent() {
        let history = SnapHistory()
        let key = WindowIdentityKey(pid: 100, title: "Absent", subrole: nil, index: 3)
        XCTAssertNil(history.restoreFrame(for: key))
        XCTAssertFalse(history.hasHistory(for: key))
    }

    // 11. 同 key 覆盖 = latest 胜
    func test_snap_history_overwrite_same_key_latest_wins() {
        let history = SnapHistory()
        let key = WindowIdentityKey(pid: 100, title: "Safari", subrole: "AXStandardWindow", index: 0)
        let f1 = SnapFrame(x: 1, y: 2, width: 3, height: 4)
        let f2 = SnapFrame(x: 5, y: 6, width: 7, height: 8)
        history.remember(key: key, frame: f1)
        history.remember(key: key, frame: f2)
        XCTAssertEqual(history.restoreFrame(for: key), f2)
    }

    // 12. forget 单 key 不影响他 key；clear 全清
    func test_snap_history_forget_and_clear() {
        let history = SnapHistory()
        let k1 = WindowIdentityKey(pid: 1, title: "A", subrole: "AXStandardWindow", index: 0)
        let k2 = WindowIdentityKey(pid: 1, title: "B", subrole: "AXStandardWindow", index: 1)
        let f1 = SnapFrame(x: 1, y: 1, width: 10, height: 10)
        let f2 = SnapFrame(x: 2, y: 2, width: 20, height: 20)
        history.remember(key: k1, frame: f1)
        history.remember(key: k2, frame: f2)
        history.forget(key: k1)
        XCTAssertFalse(history.hasHistory(for: k1))
        XCTAssertNil(history.restoreFrame(for: k1))
        XCTAssertTrue(history.hasHistory(for: k2))
        XCTAssertEqual(history.restoreFrame(for: k2), f2)
        history.clear()
        XCTAssertFalse(history.hasHistory(for: k1))
        XCTAssertFalse(history.hasHistory(for: k2))
        XCTAssertNil(history.restoreFrame(for: k2))
    }

    // 13. isStandardWindow 过滤：仅 "AXStandardWindow" true；dialog/panel/空串/nil 全 false
    func test_is_standard_window_filter() {
        XCTAssertTrue(isStandardWindow(subrole: "AXStandardWindow"))
        XCTAssertFalse(isStandardWindow(subrole: "AXDialog"))
        XCTAssertFalse(isStandardWindow(subrole: "AXSystemDialog"))
        XCTAssertFalse(isStandardWindow(subrole: "AXFloatingWindow"))
        XCTAssertFalse(isStandardWindow(subrole: ""))
        XCTAssertFalse(isStandardWindow(subrole: nil))
    }

    // 14. 四元组等值/哈希：全等 → == 且 hashValue 相等、Set 去重 1；任一字段异 → !=；nil ≠ ""（Review Focus 9）
    func test_identity_key_equality_and_hash() {
        let k1 = WindowIdentityKey(pid: 100, title: "Safari", subrole: "AXStandardWindow", index: 0)
        let k1p = WindowIdentityKey(pid: 100, title: "Safari", subrole: "AXStandardWindow", index: 0)
        XCTAssertEqual(k1, k1p)
        XCTAssertEqual(k1.hashValue, k1p.hashValue)
        XCTAssertEqual(Set([k1, k1p]).count, 1)
        // 任一字段不同 → 不等
        XCTAssertNotEqual(k1, WindowIdentityKey(pid: 101, title: "Safari", subrole: "AXStandardWindow", index: 0))
        XCTAssertNotEqual(k1, WindowIdentityKey(pid: 100, title: "Chrome", subrole: "AXStandardWindow", index: 0))
        XCTAssertNotEqual(k1, WindowIdentityKey(pid: 100, title: "Safari", subrole: "AXDialog", index: 0))
        XCTAssertNotEqual(k1, WindowIdentityKey(pid: 100, title: "Safari", subrole: "AXStandardWindow", index: 1))
        // subrole: nil ≠ subrole: ""——AX 缺失语义钉死
        XCTAssertNotEqual(
            WindowIdentityKey(pid: 100, title: "Safari", subrole: nil, index: 0),
            WindowIdentityKey(pid: 100, title: "Safari", subrole: "", index: 0)
        )
    }

    // 15. Codable 往返：SnapFrame JSON 原值；SnapTarget rawValue 钉死 + 往返
    func test_snap_frame_target_codable_round_trip() throws {
        let frame = SnapFrame(x: 10, y: 20, width: 100, height: 50)
        let frameData = try JSONEncoder().encode(frame)
        XCTAssertEqual(try JSONDecoder().decode(SnapFrame.self, from: frameData), frame)
        // rawValue 钉死
        XCTAssertEqual(SnapTarget(rawValue: "leftHalf"), .leftHalf)
        XCTAssertEqual(SnapTarget(rawValue: "rightHalf"), .rightHalf)
        XCTAssertEqual(SnapTarget(rawValue: "maximize"), .maximize)
        XCTAssertEqual(SnapTarget.leftHalf.rawValue, "leftHalf")
        XCTAssertEqual(SnapTarget.rightHalf.rawValue, "rightHalf")
        XCTAssertEqual(SnapTarget.maximize.rawValue, "maximize")
        let targetData = try JSONEncoder().encode(SnapTarget.maximize)
        XCTAssertEqual(try JSONDecoder().decode(SnapTarget.self, from: targetData), .maximize)
    }

    // 16. snapshot id 随 index 变（List 行稳定）；SnapFrame 派生值钉死；degraded 缺省 false
    func test_window_snapshot_identity_and_derived() {
        let s1 = WindowSnapshot(pid: 100, appName: "Safari", title: "A", subrole: "AXStandardWindow",
                                frame: screen0, index: 0)
        let s2 = WindowSnapshot(pid: 100, appName: "Safari", title: "A", subrole: "AXStandardWindow",
                                frame: screen0, index: 1)
        XCTAssertNotEqual(s1.id, s2.id)
        XCTAssertFalse(s1.degraded)
        // 派生值钉死：(10, 20, 100, 50) → minX 10 / maxX 110 / minY 20 / maxY 70 / midX 60 / midY 45
        let f = SnapFrame(x: 10, y: 20, width: 100, height: 50)
        XCTAssertEqual(f.minX, 10)
        XCTAssertEqual(f.maxX, 110)
        XCTAssertEqual(f.minY, 20)
        XCTAssertEqual(f.maxY, 70)
        XCTAssertEqual(f.midX, 60)
        XCTAssertEqual(f.midY, 45)
    }
}