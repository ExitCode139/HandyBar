import Foundation
import IOKit
import IOKit.pwr_mgt

/// 薄 IOPM 封装（设计 §4.1）：持系统/显示两个断言 ID；`acquire` 替换已有持有；
/// 任一条创建失败 → 释放已建部分、不留持有、返回 false（契约 §替换语义）。
/// 常量按契约钉死值：系统睡眠 = "PreventUserIdleSystemSleep"；显示睡眠 =
/// "PreventUserIdleDisplaySleep"（D6：替代 10.7 起废弃的 kIOPMAssertionTypeNoDisplaySleep，
/// 语义一致）；level = kIOPMAssertionLevelOn（255）。
public final class IOPMAwakeEngine: AwakeEngine {
    private var systemAssertion: IOPMAssertionID?
    private var displayAssertion: IOPMAssertionID?

    public init() {}

    public var isHeld: Bool { systemAssertion != nil }

    @discardableResult
    public func acquire(blockDisplaySleep: Bool) -> Bool {
        release()   // 替换语义
        var systemID: IOPMAssertionID = 0
        guard IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,   // "PreventUserIdleSystemSleep"（importer 浮为 String，显式桥接）
                IOPMAssertionLevel(kIOPMAssertionLevelOn),                  // 255（importer 浮为 Int，显式转 level）
                Self.assertionName as CFString,
                &systemID) == kIOReturnSuccess else { return false }
        systemAssertion = systemID
        guard blockDisplaySleep else { return true }
        var displayID: IOPMAssertionID = 0
        guard IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,  // "PreventUserIdleDisplaySleep"（D6）
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                Self.assertionName as CFString,
                &displayID) == kIOReturnSuccess else {
            IOPMAssertionRelease(systemID)   // 回滚，不留半套
            systemAssertion = nil
            return false
        }
        displayAssertion = displayID
        return true
    }

    public func release() {
        if let id = displayAssertion { IOPMAssertionRelease(id); displayAssertion = nil }
        if let id = systemAssertion { IOPMAssertionRelease(id); systemAssertion = nil }
    }

    private static let assertionName = "HandyBar Awake"
}
