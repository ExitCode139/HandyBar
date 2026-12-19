import Foundation

/// `HostsEngine` 测试替身（沿 MockLightSwitchEngine 先例）：可变 content +
/// 读/写失败缝 + 写入记录 + N6 回读裁决场景开关。成功 write 即应用 content
/// （与真实引擎语义一致：写入后回读得到新值）。
public final class MockHostsEngine: HostsEngine {
    /// 「盘上」内容——read 返回它；测试可直接改写。
    public var content: String
    /// 测试缝：非 nil → read 抛出该错误。
    public var readError: HostsError?
    /// 测试缝：非 nil → write 抛出该错误。
    public var writeError: HostsError?
    /// N6 回读裁决场景开关：true = 先应用内容再抛错（模拟「cp 已写成功、
    /// 刷新环节失败」——回读一致 → 判成功降级警告）；默认 false = 失败不改
    /// 内容（回读不一致 → 判失败）。
    public var applyContentOnWriteError: Bool = false
    /// 每次 write 的参数（按调用顺序）。
    public private(set) var writtenContents: [String] = []

    public init(content: String = "") {
        self.content = content
    }

    public func read() throws -> String {
        if let readError { throw readError }
        return content
    }

    public func write(_ content: String) throws {
        writtenContents.append(content)
        if let writeError {
            if applyContentOnWriteError { self.content = content }
            throw writeError
        }
        self.content = content
    }
}