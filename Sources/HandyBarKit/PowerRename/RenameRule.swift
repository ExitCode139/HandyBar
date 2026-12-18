import Foundation

/// 重命名规则（设计 D2）：basename 上的字面/正则全量替换。
public struct RenameRule: Equatable, Sendable {
    public var find: String
    public var replace: String
    public var useRegex: Bool
    public init(find: String = "", replace: String = "", useRegex: Bool = false) {
        self.find = find
        self.replace = replace
        self.useRegex = useRegex
    }
}

public enum RenameStatus: Equatable, Sendable {
    case ready, noChange, conflict, invalid, ruleError
}

public struct RenameItem: Identifiable, Equatable, Sendable {
    public let oldURL: URL
    public let newName: String        // 提议 basename；ruleError 时为 ""
    public let status: RenameStatus
    public var id: URL { oldURL }     // files 已去重 → oldURL 唯一
    public init(oldURL: URL, newName: String, status: RenameStatus) {
        self.oldURL = oldURL
        self.newName = newName
        self.status = status
    }
}