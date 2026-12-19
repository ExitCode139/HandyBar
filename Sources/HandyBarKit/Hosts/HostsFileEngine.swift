import Foundation

/// hosts 引擎协议（N4/N5 接口，计划 §0）：读写缝——真实引擎
/// （`SystemHostsEngine`，提权 cp 写）与测试替身（`MockHostsEngine`）
/// 均隔离在此协议后；controller 只依赖本协议。
public protocol HostsEngine {
    /// 读全文。失败 → 抛 `HostsError`（IO 类 = `.unknown`）。
    func read() throws -> String
    /// 写全文（真实引擎 = 提权 cp + DNS 刷新）。失败 → 抛 `HostsError`。
    func write(_ content: String) throws
}

/// 写入结果状态（N6/N8）：正常成功（`.saved`/`.restored`）或降级警告
/// （`.flushWarning` = 写回读一致但刷新环节失败——cp 已写，A1 不误报失败）。
public enum HostsStatus: Equatable { case saved, restored, flushWarning }

/// hosts 模块错误（N5 钉值）。引擎内部 IO = `.unknown`；编辑边界校验 =
/// `.invalidIP`/`.invalidHostname`（controller 置，非引擎抛）；提权写错误 =
/// `.authCanceled`/`.shellFailed`（N5 映射，首跑校正 L2）。
public enum HostsError: Error, Equatable {
    /// AppleScript -128（errUserCanceled，授权框取消）
    case authCanceled
    /// 其余脚本错误（含 shell 非零退出）；携带 errorMessage
    case shellFailed(String)
    /// 引擎内部 IO（临时文件/读取失败）
    case unknown(String)
    /// 编辑边界校验：IP 非法（controller 置，非引擎抛）
    case invalidIP(String)
    /// 编辑边界校验：hostname 非法（controller 置，非引擎抛）
    case invalidHostname(String)
}