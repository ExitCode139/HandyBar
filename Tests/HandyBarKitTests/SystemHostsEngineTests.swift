import XCTest
import HandyBarKit

/// SystemHostsEngine 纯函数测试（2 例，N4/N5 钉值）：写脚本文本 + 错误码映射。
/// 不触真实 /etc/hosts 与授权框——R1 spike 授权框需人工 Touch ID/密码，子代理
/// 不可执行；取消码/所有权保持/刷新退出码 = owner 验收 §9 实证项（A1 诚实披露，
/// 映射偏差首跑校正，L2）。
final class SystemHostsEngineTests: XCTestCase {
    // 21. 写脚本文本钉值（N4）：cp 就地写（绝不用 mv）+ dscacheutil 刷新 +
    //     mDNSResponder HUP + with administrator privileges
    func test_write_script_text() {
        let script = SystemHostsEngine.writeScript(tempPath: "/var/folders/T/hosts-ABC123.tmp")
        XCTAssertTrue(script.contains("cp '/var/folders/T/hosts-ABC123.tmp' /etc/hosts"),
                      "N4: cp 就地写入钉值，实际: \(script)")
        XCTAssertTrue(script.contains("dscacheutil -flushcache"))
        XCTAssertTrue(script.contains("killall -HUP mDNSResponder"))
        XCTAssertTrue(script.contains("with administrator privileges"))
        XCTAssertFalse(script.contains("mv "),
                       "N4: 绝不用 mv（换 inode 带跑 root:wheel 权限位）")
    }

    // 22. 错误映射（N5）：-128 → .authCanceled；其余码 → .shellFailed(errorMessage)；
    //     message 缺失 → 兜底非空文案
    func test_error_mapping_documented() {
        let canceledInfo: [String: Any] = [NSAppleScript.errorNumber: -128]
        XCTAssertEqual(SystemHostsEngine.mapAppleScriptError(canceledInfo), .authCanceled)

        let failureInfo: [String: Any] = [
            NSAppleScript.errorNumber: 1,
            NSAppleScript.errorMessage: "shell command exited with status: 1",
        ]
        XCTAssertEqual(SystemHostsEngine.mapAppleScriptError(failureInfo),
                       .shellFailed("shell command exited with status: 1"))

        let noMessageInfo: [String: Any] = [NSAppleScript.errorNumber: 2]
        guard case .shellFailed(let fallback) = SystemHostsEngine.mapAppleScriptError(noMessageInfo)
        else {
            XCTFail("message 缺失仍应映射 .shellFailed（兜底文案），实际偏离")
            return
        }
        XCTAssertFalse(fallback.isEmpty)
    }
}