import Foundation

/// hosts 文件解析/序列化（N2 钉值）。**total**：parse 对任意输入永不抛；
/// 无编辑时 `serialize(parse(f)) == f` 字节级成立（round-trip 钉值）。
public enum HostsFileParser {
    /// 解析全文 → 文档。行按 `\n` 分割（raw 保留行内全部字节，不含 `\n`；
    /// 尾随空行场景由 components 保留的空分段原样覆盖）。分类：
    /// 空行（空/纯空白）/注释行（首个非空白字符 `#`）/畸形行（首 token 非
    /// 合法 IP）→ `verbatim(raw)`；首 token = 合法 IP → `entry`。
    public static func parse(_ text: String) -> HostsDocument {
        HostsDocument(segments: text.components(separatedBy: "\n").map(parseLine))
    }

    /// 序列化：verbatim → 原样；entry.isEdited → canonical `ip\thost1 host2`
    /// （原有 comment 追加 ` #comment`，空格+#）；否则 → raw。join 用 `\n`
    /// （尾随换行由分段中原样保留的空行覆盖——round-trip 钉值）。
    public static func serialize(_ document: HostsDocument) -> String {
        document.segments.map(serializeSegment).joined(separator: "\n")
    }

    // MARK: - 内部

    /// hosts 字段分隔符 = 空格/tab（CRLF 不在 v1 范围——`\r` 留在 raw 内）。
    private static func isFieldSeparator(_ ch: Character) -> Bool {
        ch == " " || ch == "\t"
    }

    private static func parseLine(_ raw: String) -> HostsSegment {
        // 1. 空行（空/纯空白）→ verbatim
        let tokens = raw.split(whereSeparator: isFieldSeparator)
        guard let firstToken = tokens.first else {
            return .verbatim(raw)
        }
        // 2. 注释行（首个非空白字符 `#`）→ verbatim
        //    （首 token 以 # 开头 ⟺ 首个非空白字符为 #）
        if firstToken.hasPrefix("#") {
            return .verbatim(raw)
        }
        // 3. 首 token 非合法 IP → 畸形行 verbatim
        let ip = String(firstToken)
        guard HostsValidator.isValidIPv4(ip) || HostsValidator.isValidIPv6(ip) else {
            return .verbatim(raw)
        }
        // 4. entry：首 token = ip；`#` 起 = comment（含 `#` 本身）；
        //    其余 token（至 `#` 前）= domains
        var comment: String?
        var domainPart = Substring(raw)
        if let hashIndex = raw.firstIndex(of: "#") {
            comment = String(raw[hashIndex...])
            domainPart = raw[..<hashIndex]
        }
        let domains = domainPart
            .split(whereSeparator: isFieldSeparator)
            .dropFirst()  // 首 token（ip 本身）不入 domains
            .map(String.init)
        return .entry(HostsEntry(id: UUID(), ip: ip, domains: domains,
                                 comment: comment, raw: raw, isEdited: false))
    }

    private static func serializeSegment(_ segment: HostsSegment) -> String {
        switch segment {
        case .verbatim(let raw):
            return raw
        case .entry(let entry):
            guard entry.isEdited else { return entry.raw }
            // canonical：ip\thost1 host2 +（有 comment 时）" #comment"
            var line = entry.ip
            if !entry.domains.isEmpty {
                line += "\t" + entry.domains.joined(separator: " ")
            }
            if let comment = entry.comment {
                line += " " + comment
            }
            return line
        }
    }
}