import XCTest
import HandyBarKit

/// awake 控制器状态机测试（设计 §5 测试矩阵 9 例 + 评审结转第 10 例：
/// 激活中重建失败分支）。全部经 MockAwakeEngine 驱动：断言只验证控制器
/// 行为与引擎调用记录，不依赖真实 IOPM（真引擎冒烟归 Task 2）。
@MainActor
final class AwakeControllerTests: XCTestCase {
    private var engine: MockAwakeEngine!
    private var controller: AwakeController!

    override func setUp() {
        super.setUp()
        engine = MockAwakeEngine()
        controller = AwakeController(engine: engine)
    }

    // 1. 无限期激活/取消
    func test_activate_indefinite_holds_and_deactivate_releases() {
        controller.activate()
        XCTAssertTrue(controller.isActive)
        XCTAssertNil(controller.remaining)
        XCTAssertTrue(engine.isHeld)
        XCTAssertEqual(engine.acquireCalls, [true])   // 默认 allowDisplaySleep=false → block=true
        controller.deactivate()
        XCTAssertFalse(controller.isActive)
        XCTAssertNil(controller.remaining)
        XCTAssertNil(controller.lastError)
        XCTAssertFalse(engine.isHeld)
        XCTAssertEqual(engine.releaseCount, 1)
    }

    // 2. 定时激活 expiresAt 计算（startedAt + 30×60）
    func test_activate_timed_computes_expiresAt() {
        controller.selectDuration(.minutes(30))
        let before = Date()
        controller.activate()
        guard case let .active(duration, _, expiresAt) = controller.state else {
            return XCTFail("expected active state")
        }
        XCTAssertEqual(duration, .minutes(30))
        let delta = (expiresAt ?? before).timeIntervalSince(before)
        XCTAssertEqual(delta, 1800, accuracy: 1.0)
        XCTAssertNotNil(controller.remaining)
    }

    // 3. tick → 剩余更新（激活后 10 分钟、30 分钟时长 → remaining ≈ 1200）
    func test_tick_updates_remaining() {
        controller.selectDuration(.minutes(30))
        controller.activate()
        guard let started = controller.startedAt else {
            return XCTFail("expected startedAt while active")
        }
        controller.tick(at: started.addingTimeInterval(600))
        XCTAssertEqual(controller.remaining ?? -1, 1200, accuracy: 0.001)
    }

    // 4. 到期自动 deactivate + release
    func test_expiry_auto_deactivates_and_releases() {
        controller.selectDuration(.minutes(30))
        controller.activate()
        guard let expires = controller.expiresAt else {
            return XCTFail("expected expiresAt while active")
        }
        controller.tick(at: expires)
        XCTAssertFalse(controller.isActive)
        XCTAssertNil(controller.remaining)
        XCTAssertFalse(engine.isHeld)
        XCTAssertEqual(engine.releaseCount, 1)
    }

    // 5. 激活中切实显示器睡眠 → 按新参数重建（acquire 第二次，block=false）
    func test_allowDisplaySleep_toggle_while_active_reacquires() {
        controller.activate()
        controller.setAllowDisplaySleep(true)
        XCTAssertEqual(engine.acquireCalls, [true, false])
        XCTAssertTrue(controller.allowDisplaySleep)
        XCTAssertTrue(engine.isHeld)          // 替换语义：仍持有
        XCTAssertTrue(controller.isActive)    // 状态保持 active
    }

    // 6. 未激活切开关 → 仅记录，零引擎调用
    func test_allowDisplaySleep_toggle_while_inactive_records_only() {
        controller.setAllowDisplaySleep(true)
        XCTAssertTrue(controller.allowDisplaySleep)
        XCTAssertEqual(engine.acquireCalls, [])
        XCTAssertEqual(engine.releaseCount, 0)
    }

    // 7. acquire 失败 → 保持 inactive + 如实报错（A1）
    func test_acquire_failure_stays_inactive_with_error() {
        engine.failAcquire = true
        controller.activate()
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(controller.lastError, .acquireFailed)
        XCTAssertFalse(engine.isHeld)
    }

    // 8. 时长边界钳制（0 → 1 分钟；9999 → 1440 分钟）
    func test_duration_bounds_clamped() {
        controller.selectDuration(.minutes(0))
        controller.activate()
        XCTAssertEqual(controller.activeDuration, .minutes(1))
        controller.deactivate()
        controller.selectDuration(.minutes(9999))
        controller.activate()
        XCTAssertEqual(controller.activeDuration, .minutes(1440))
    }

    // 9. 激活中切时长 → 仅簿记（expiresAt 重置为 now+新时长），零引擎调用
    func test_selectDuration_while_active_updates_bookkeeping_only() {
        controller.selectDuration(.minutes(30))
        controller.activate()
        let callsBefore = engine.acquireCalls.count
        let startedAt = controller.startedAt
        let now = Date()
        // selectDuration 内部以 Date() 为基准——用接近的 now 断言 delta
        controller.selectDuration(.minutes(60))
        XCTAssertEqual(engine.acquireCalls.count, callsBefore)   // 不触碰引擎
        XCTAssertEqual(engine.releaseCount, 0)
        XCTAssertEqual(controller.activeDuration, .minutes(60))
        XCTAssertEqual(controller.startedAt, startedAt)          // startedAt 保持会话起始（语义边界 §2）
        guard let expires = controller.expiresAt else {
            return XCTFail("expected expiresAt after re-selection")
        }
        XCTAssertGreaterThan(expires.timeIntervalSince(now), 3500)  // > 58 分钟余量
    }

    // 10. 激活中重建失败 → deactivate（状态诚实）+ lastError（语义边界 §6，A1）
    func test_allowDisplaySleep_reacquire_failure_while_active_deactivates() {
        controller.activate()
        engine.failAcquire = true
        controller.setAllowDisplaySleep(true)
        XCTAssertFalse(controller.isActive)                    // 诚实回 inactive
        XCTAssertEqual(controller.lastError, .acquireFailed)
        XCTAssertFalse(engine.isHeld)
        XCTAssertEqual(engine.releaseCount, 1)                 // deactivate 释放了旧持有
        XCTAssertTrue(controller.allowDisplaySleep)            // 开关记录不受失败影响（生产语义：先置值再重建）
    }
}
