import XCTest
import HandyBarKit

/// hosts 解析/序列化测试（10 例，计划钉值 §Task 1 Step 3）。纯函数测试：
/// fixture 内嵌不读真实 /etc/hosts（defaultFile = 真实文件 2026-12-19 实测
/// 逐字；battery = 内联注释/多域名/不规则空格/畸形行/空行/尾随空行）。
/// v1 LF 范围——fixture 不含 CRLF（边缘留 known-limitation 候选）。
final class HostsFileParserTests: XCTestCase {
    /// fixture 钉值：真实 /etc/hosts（2026-12-19 实测逐字，213 字节含尾换行）。
    /// 第 7/8 行 IP 与域名间 = 单 tab；第 9 行 `::1` 后 = 13 空格。
    private let defaultFile = """
    ##
    # Host Database
    #
    # localhost is used to configure the loopback interface
    # when the system is booting.  Do not change this entry.
    ##
    127.0.0.1\tlocalhost
    255.255.255.255\tbroadcasthost
    ::1             localhost

    """

    /// fixture 钉值：battery——内联注释/多域名/不规则空格/畸形行/空行/注释行/
    /// 尾随空行（文件以 `\n\n` 结尾）。
    private let batteryFile = [
        "1.2.3.4 a.com # note",
        "1.2.3.4 a.com b.com",
        "127.0.0.1    localhost",
        "not-an-ip localhost",
        "",
        "# 注",
        "",
        "",
    ].joined(separator: "\n")

    // 1. defaultFile → 6 verbatim（注释行）+ 3 entry + 尾随空分段（文件以
    //    换行结束 → components 保留的 ""，即尾部换行的 verbatim 载体）；
    //    字段逐一断言
    func test_parse_default_file() {
        let doc = HostsFileParser.parse(defaultFile)
        XCTAssertEqual(doc.segments.count, 10)  // 9 行 + 尾随 "" 分段
        XCTAssertEqual(doc.entries.count, 3)
        for (index, segment) in doc.segments.prefix(6).enumerated() {
            guard case .verbatim = segment else {
                XCTFail("segments[\(index)] 应为 verbatim（注释行）")
                continue
            }
        }
        guard case .verbatim(let trailing) = doc.segments[9] else {
            XCTFail("segments[9] 应为 verbatim（尾随换行的空分段）")
            return
        }
        XCTAssertEqual(trailing, "")

        let e0 = doc.entries[0]
        XCTAssertEqual(e0.ip, "127.0.0.1")
        XCTAssertEqual(e0.domains, ["localhost"])
        XCTAssertNil(e0.comment)
        XCTAssertEqual(e0.raw, "127.0.0.1\tlocalhost")
        XCTAssertFalse(e0.isEdited)

        let e1 = doc.entries[1]
        XCTAssertEqual(e1.ip, "255.255.255.255")
        XCTAssertEqual(e1.domains, ["broadcasthost"])
        XCTAssertNil(e1.comment)
        XCTAssertEqual(e1.raw, "255.255.255.255\tbroadcasthost")
        XCTAssertFalse(e1.isEdited)

        let e2 = doc.entries[2]
        XCTAssertEqual(e2.ip, "::1")
        XCTAssertEqual(e2.domains, ["localhost"])
        XCTAssertNil(e2.comment)
        XCTAssertEqual(e2.raw, "::1" + String(repeating: " ", count: 13) + "localhost")
        XCTAssertFalse(e2.isEdited)
    }

    // 2. 空行/注释行 → verbatim，不进 entries
    func test_blank_and_comment_lines_verbatim() {
        let doc = HostsFileParser.parse(batteryFile)
        XCTAssertEqual(doc.entries.count, 3)  // 仅三条 IP 行成 entry
        for index in [4, 6, 7] {             // 空行
            guard case .verbatim(let raw) = doc.segments[index] else {
                XCTFail("segments[\(index)] 应为 verbatim（空行）")
                continue
            }
            XCTAssertEqual(raw, "")
        }
        guard case .verbatim(let commentRaw) = doc.segments[5] else {
            XCTFail("segments[5] 应为 verbatim（注释行）")
            return
        }
        XCTAssertEqual(commentRaw, "# 注")
    }

    // 3. 畸形行（首 token 非合法 IP）→ verbatim
    func test_malformed_line_verbatim() {
        let doc = HostsFileParser.parse("not-an-ip localhost")
        XCTAssertEqual(doc.entries.count, 0)
        guard case .verbatim(let raw) = doc.segments[0] else {
            XCTFail("畸形行应为 verbatim")
            return
        }
        XCTAssertEqual(raw, "not-an-ip localhost")
    }

    // 4. round-trip 钉值（N2）：无编辑 serialize(parse(f)) == f 字节级
    func test_round_trip_default_file_byte_identical() {
        XCTAssertEqual(HostsFileParser.serialize(HostsFileParser.parse(defaultFile)), defaultFile)
    }

    // 5. round-trip 钉值：battery（含尾随空行场景）同样字节级成立
    func test_round_trip_fixture_battery_byte_identical() {
        XCTAssertEqual(HostsFileParser.serialize(HostsFileParser.parse(batteryFile)), batteryFile)
    }

    // 6. 内联注释：comment 含 `#` 原样保留
    func test_inline_comment_preserved() {
        let doc = HostsFileParser.parse("1.2.3.4 a.com # note")
        XCTAssertEqual(doc.entries.count, 1)
        let entry = doc.entries[0]
        XCTAssertEqual(entry.ip, "1.2.3.4")
        XCTAssertEqual(entry.domains, ["a.com"])
        XCTAssertEqual(entry.comment, "# note")  // 含 # 本身
    }

    // 7. 多域名解析
    func test_multiple_domains_parsed() {
        let doc = HostsFileParser.parse("1.2.3.4 a.com b.com")
        XCTAssertEqual(doc.entries.count, 1)
        XCTAssertEqual(doc.entries[0].domains, ["a.com", "b.com"])
        XCTAssertNil(doc.entries[0].comment)
    }

    // 8. 未编辑条目 raw 原样：不规则空格 serialize 后不变
    func test_unedited_entry_raw_verbatim() {
        let text = "127.0.0.1    localhost"
        let doc = HostsFileParser.parse(text)
        XCTAssertEqual(doc.entries.count, 1)
        XCTAssertFalse(doc.entries[0].isEdited)
        XCTAssertEqual(doc.entries[0].raw, text)
        XCTAssertEqual(HostsFileParser.serialize(doc), text)
    }

    // 9. 编辑后条目 canonical 序列化：`ip\th1 h2` + ` #comment`
    func test_edited_entry_canonical_serialization() {
        var doc = HostsFileParser.parse("1.2.3.4 h1 h2 #note")
        guard case .entry(var entry) = doc.segments[0] else {
            XCTFail("segments[0] 应为 entry")
            return
        }
        entry.isEdited = true
        doc.segments[0] = .entry(entry)
        XCTAssertEqual(HostsFileParser.serialize(doc), "1.2.3.4\th1 h2 #note")
    }

    // 10. total 钉值：垃圾 fixture（二进制样/`###`/`1.2.3`/纯空白）→ 不抛、
    //     全部 verbatim、round-trip 同样成立
    func test_parse_never_throws_on_garbage() {
        let garbage = "###\n1.2.3\n\u{0}\u{1}\u{2} junk\n   \t \nnot-an-ip localhost\n"
        let doc = HostsFileParser.parse(garbage)
        XCTAssertEqual(doc.segments.count, 6)  // 5 垃圾行 + 尾随 "" 分段
        XCTAssertEqual(doc.entries.count, 0)
        for (index, segment) in doc.segments.enumerated() {
            guard case .verbatim = segment else {
                XCTFail("segments[\(index)] 应为 verbatim（垃圾行）")
                continue
            }
        }
        XCTAssertEqual(HostsFileParser.serialize(doc), garbage)
    }
}