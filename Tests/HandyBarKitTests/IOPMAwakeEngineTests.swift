import XCTest
import HandyBarKit

/// IOPMAwakeEngine 真 API 冒烟（设计 §5 测试矩阵）：任何 Mac 可跑、
/// 无权限要求；断言短暂持有即刻释放，对系统无害。与 AwakeControllerTests
/// （Mock 驱动状态机）互补——本套验证真实 IOPM 行为的持有/释放翻转。
final class IOPMAwakeEngineTests: XCTestCase {
    private var engine: IOPMAwakeEngine!

    override func setUp() {
        super.setUp()
        engine = IOPMAwakeEngine()
    }

    override func tearDown() {
        engine.release()   // 防御：任何用例失败路径也不留持有
        super.tearDown()
    }

    // 1. acquire(false) → 持有 → release → 释放
    func test_acquire_release_roundtrip() {
        XCTAssertTrue(engine.acquire(blockDisplaySleep: false))
        XCTAssertTrue(engine.isHeld)
        engine.release()
        XCTAssertFalse(engine.isHeld)
    }

    // 2. acquire(true)（含显示断言）→ 持有 → release → 释放
    func test_acquire_with_display_blocking() {
        XCTAssertTrue(engine.acquire(blockDisplaySleep: true))
        XCTAssertTrue(engine.isHeld)
        engine.release()
        XCTAssertFalse(engine.isHeld)
    }

    // 3. 替换语义：acquire(true) 后再 acquire(false) → 仍持有，release 后释放
    func test_acquire_replaces_existing_hold() {
        XCTAssertTrue(engine.acquire(blockDisplaySleep: true))
        XCTAssertTrue(engine.acquire(blockDisplaySleep: false))
        XCTAssertTrue(engine.isHeld)
        engine.release()
        XCTAssertFalse(engine.isHeld)
    }

    // 4. 幂等契约：未持有时 release() 不崩溃
    func test_release_when_not_held_is_safe() {
        XCTAssertFalse(engine.isHeld)
        engine.release()
        XCTAssertFalse(engine.isHeld)
    }
}
