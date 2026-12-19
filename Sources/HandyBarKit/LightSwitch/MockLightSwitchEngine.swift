import Foundation

/// `LightSwitchEngine` 的测试替身：可变 mode + 调用记录 + 失败缝。
/// 成功 setMode 即应用 mode（与真实引擎语义一致：写入后回读得到新值），
/// 失败（`errorToThrow` 非 nil）抛错且 mode 不变（A1 路径，测试 6/7 用）。
public final class MockLightSwitchEngine: LightSwitchEngine {
    /// `currentMode` 报告的模式（nil = 读不到）。测试可直接改写。
    public var mode: AppearanceMode?
    /// 每次 setMode 的参数（按调用顺序）。
    public private(set) var setModeCalls: [AppearanceMode] = []
    /// 测试缝：非 nil → setMode 抛出该错误（mode 不变）。
    public var errorToThrow: LightSwitchError?

    public init(mode: AppearanceMode? = nil) {
        self.mode = mode
    }

    public var currentMode: AppearanceMode? { mode }

    public func setMode(_ mode: AppearanceMode) throws {
        setModeCalls.append(mode)
        if let errorToThrow { throw errorToThrow }
        self.mode = mode
    }
}