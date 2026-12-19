import Darwin
import Foundation

/// hosts 校验（N3 钉值）。门在编辑边界；保存不重验全表（owner 裁决）。
public enum HostsValidator {
    /// IPv4：4 段纯数字且整数值 ≤255（`0.0.0.0`/`255.255.255.255` 合法；
    /// `999.1.1.1`/`256.x` 拒）。
    public static func isValidIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty,
                  part.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
                return false
            }
            guard let value = Int(part), value <= 255 else { return false }
        }
        return true
    }

    /// IPv6：`inet_pton(AF_INET6)` 接受（Darwin C 库）。IPv4 点分串对
    /// AF_INET6 拒（inet_pton 语义）。zone id（`fe80::1%en0`）拒——macOS
    /// inet_pton 实测接受 `%zone` 后缀（2026-12-19 探针 rc=1），N3 钉值要求
    /// 拒 → 显式 `%` 守卫（合法 IPv6 地址不可能含 `%`，无误伤）。
    public static func isValidIPv6(_ s: String) -> Bool {
        guard !s.isEmpty, !s.contains("%") else { return false }
        var address = in6_addr()
        let result = s.withCString { ptr -> Int32 in
            inet_pton(AF_INET6, ptr, &address)
        }
        return result == 1
    }

    /// hostname（RFC 1123）：每标签首尾 `[A-Za-z0-9]`、中间可含 `-`、
    /// 标签 ≤63、总长 ≤253；下划线拒；空标签/前导点/尾点拒。
    public static func isValidHostname(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 253 else { return false }
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard label.count <= 63,
                  let first = label.first, let last = label.last else {
                return false  // 超长标签 / 空标签
            }
            guard isHostnameAlphaNumeric(first), isHostnameAlphaNumeric(last) else {
                return false  // 标签首尾须字母数字（拒 -foo / foo-）
            }
            guard label.allSatisfy({ $0 == "-" || isHostnameAlphaNumeric($0) }) else {
                return false  // 其余字符拒（含下划线）
            }
        }
        return true
    }

    private static func isHostnameAlphaNumeric(_ ch: Character) -> Bool {
        ("a"..."z").contains(ch) || ("A"..."Z").contains(ch) || ("0"..."9").contains(ch)
    }
}