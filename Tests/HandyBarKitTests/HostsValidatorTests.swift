import XCTest
import HandyBarKit

/// hosts 校验器测试（9 例，计划钉值 §Task 1 Step 3）。门在编辑边界语义
/// （N3）：IPv4 四段 ≤255 / IPv6 inet_pton(AF_INET6)（zone id 拒——macOS
/// 实测接受 %zone，钉值要求拒 → 显式守卫）/ hostname RFC 1123（下划线拒）。
final class HostsValidatorTests: XCTestCase {
    // 11. IPv4 合法：0.0.0.0/127.0.0.1/255.255.255.255/192.168.1.1
    func test_ipv4_valid() {
        for s in ["0.0.0.0", "127.0.0.1", "255.255.255.255", "192.168.1.1"] {
            XCTAssertTrue(HostsValidator.isValidIPv4(s), "应合法: \(s)")
        }
    }

    // 12. IPv4 拒：越界段/段数错/非数字/空
    func test_ipv4_rejects() {
        for s in ["999.1.1.1", "256.0.0.1", "1.2.3", "1.2.3.4.5", "abc", ""] {
            XCTAssertFalse(HostsValidator.isValidIPv4(s), "应拒: \(s)")
        }
    }

    // 13. IPv6 收：inet_pton(AF_INET6) 接受的标准形式
    func test_ipv6_accepts() {
        for s in ["::1", "::", "fe80::1", "0:0:0:0:0:0:0:1", "2001:db8::ff00:42:8329"] {
            XCTAssertTrue(HostsValidator.isValidIPv6(s), "应合法: \(s)")
        }
    }

    // 14. IPv6 拒：双 ::/zone id/IPv4 点分串/非数字/空
    func test_ipv6_rejects() {
        for s in ["1::2::3", "fe80::1%en0", "127.0.0.1", "abc", ""] {
            XCTAssertFalse(HostsValidator.isValidIPv6(s), "应拒: \(s)")
        }
    }

    // 15. hostname 合法（RFC 1123）
    func test_hostname_valid() {
        for s in ["localhost", "example.com", "dev.local", "a-b.example.com", "sub.domain.example.com"] {
            XCTAssertTrue(HostsValidator.isValidHostname(s), "应合法: \(s)")
        }
    }

    // 16. hostname 拒：标签首尾连字符
    func test_hostname_rejects_hyphen_edges() {
        XCTAssertFalse(HostsValidator.isValidHostname("-foo.com"))
        XCTAssertFalse(HostsValidator.isValidHostname("foo-.com"))
    }

    // 17. hostname 拒：下划线（owner 裁决语境：编辑边界拒；存量不重验）
    func test_hostname_rejects_underscore() {
        XCTAssertFalse(HostsValidator.isValidHostname("dev_server.local"))
    }

    // 18. hostname 拒：空标签/前导点/尾点/空串
    func test_hostname_rejects_empty_labels() {
        for s in ["foo..com", ".foo", "foo.", ""] {
            XCTAssertFalse(HostsValidator.isValidHostname(s), "应拒: \(s)")
        }
    }

    // 19. hostname 长度界：标签 63 OK/64 拒；总长 253 OK/254 拒
    func test_hostname_length_bounds() {
        XCTAssertTrue(HostsValidator.isValidHostname(String(repeating: "a", count: 63)))
        XCTAssertFalse(HostsValidator.isValidHostname(String(repeating: "a", count: 64)))
        // 多标签构造专打总长规则（各标签均 ≤63，仅总长越界）
        let ok253 = [63, 63, 63, 61].map { String(repeating: "a", count: $0) }.joined(separator: ".")
        XCTAssertEqual(ok253.count, 253)
        XCTAssertTrue(HostsValidator.isValidHostname(ok253))
        let bad254 = [63, 63, 63, 62].map { String(repeating: "a", count: $0) }.joined(separator: ".")
        XCTAssertEqual(bad254.count, 254)
        XCTAssertFalse(HostsValidator.isValidHostname(bad254))
    }
}