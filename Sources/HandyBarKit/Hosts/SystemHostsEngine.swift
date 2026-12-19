import Foundation

/// 真实 hosts 引擎（N4/N5）：
/// - **读**：FileManager 直读 /etc/hosts（644 全局可读，无需提权）；
///   失败 → `.unknown(message)`。
/// - **写**：content → 用户临时文件 `hosts-<UUID>.tmp`（0644）→ NSAppleScript
///   `do shell script "cp '<temp>' /etc/hosts && dscacheutil -flushcache && killall -HUP mDNSResponder" with administrator privileges`
///   ——**`cp` 就地写入保 root:wheel 644 inode（绝不用 `mv`）**；临时文件无论
///   成败删除（defer）。错误经 N5 映射（-128 → `.authCanceled`；其余 →
///   `.shellFailed(errorMessage)`）。
/// A1 诚实披露：R1 spike 授权框需人工 Touch ID/密码，子代理不可执行——
/// 取消码/所有权保持/刷新退出码 = owner 验收 §9 实证项；映射按文档写、
/// 首次实跑校正（L2）。
public final class SystemHostsEngine: HostsEngine {
    /// N4 钉死路径：/etc/hosts（读 644 全局可读；写 = cp 就地写入保 inode）。
    public static let hostsPath = "/etc/hosts"

    public init() {}

    /// N4 读取：FileManager 直读（UTF-8）；失败 → `.unknown(message)`。
    public func read() throws -> String {
        do {
            return try String(contentsOfFile: Self.hostsPath, encoding: .utf8)
        } catch {
            throw HostsError.unknown(error.localizedDescription)
        }
    }

    /// N4 写入：临时文件（0644）→ 提权脚本 cp 就地写 + DNS 刷新；
    /// 临时文件无论成败删除（defer）。脚本错误经 N5 映射抛 `.authCanceled`/
    /// `.shellFailed`；内部 IO 抛 `.unknown`。
    public func write(_ content: String) throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hosts-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        do {
            try content.write(to: tempURL, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: tempURL.path)
        } catch {
            throw HostsError.unknown(error.localizedDescription)
        }
        try runScript(Self.writeScript(tempPath: tempURL.path))
    }

    // MARK: - 纯函数可测面

    /// N4 钉死脚本文本（测试 21 直钉）：`cp` 就地写入（保 root:wheel 644
    /// inode，**绝不用 `mv`**——会换 inode 带跑权限位）+ dscacheutil 刷新 +
    /// mDNSResponder HUP；`with administrator privileges` 提权。
    public static func writeScript(tempPath: String) -> String {
        "do shell script \"cp '\(tempPath)' /etc/hosts && dscacheutil -flushcache && killall -HUP mDNSResponder\" with administrator privileges"
    }

    /// N5 错误映射（纯函数化，测试 22 直钉；先例 SystemAppearanceEngine.mapScriptError）：
    /// `NSAppleScriptErrorNumber` == -128（errUserCanceled，授权框取消）→
    /// `.authCanceled`；其余 → `.shellFailed(errorMessage)`，message 缺失兜底文案。
    public static func mapAppleScriptError(_ info: [String: Any]) -> HostsError {
        let code = (info[NSAppleScript.errorNumber] as? NSNumber)?.intValue
        if code == -128 { return .authCanceled }
        let message = info[NSAppleScript.errorMessage] as? String
        return .shellFailed(message ?? "AppleScript execution failed (no error message)")
    }

    // MARK: - Private

    /// 执行脚本：按 NSAppleScript 契约，失败 ⟹ errorInfo 非空（先例
    /// SystemAppearanceEngine.runScript 同构）。errorInfo 非空 → 映射抛错；
    /// 为空 → 成功（无错误信息即无失败信号，A1 对称诚实）。
    private func runScript(_ source: String) throws {
        guard let script = NSAppleScript(source: source) else {
            throw HostsError.unknown("NSAppleScript(source:) returned nil")
        }
        var errorInfo: NSDictionary?
        _ = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            throw Self.mapAppleScriptError(errorInfo as? [String: Any] ?? [:])
        }
    }
}