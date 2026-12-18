import Foundation

/// 预设边界框（P1：PowerToys 惯例）。
public enum Preset: Equatable, Sendable {
    case small, medium, large

    public var box: (width: Int, height: Int) {
        switch self {
        case .small:  return (854, 480)
        case .medium: return (1280, 720)
        case .large:  return (1920, 1080)
        }
    }
}

public enum ResizeTarget: Equatable, Sendable {
    case preset(Preset)
    case custom(width: Int, height: Int)

    public var box: (width: Int, height: Int) {
        switch self {
        case .preset(let preset): return preset.box
        case .custom(let width, let height): return (width, height)
        }
    }
}

public enum OutputFormat: Equatable, Sendable {
    case keepOriginal, jpeg, png
}

/// 缩放规格（设计 D2）。默认值 = P24。
public struct ResizeSpec: Equatable, Sendable {
    public var target: ResizeTarget
    public var format: OutputFormat
    public var jpegQuality: Double               // 0...1，默认 0.9，仅损出生效（P8）

    public init(target: ResizeTarget = .preset(.medium),
                format: OutputFormat = .keepOriginal,
                jpegQuality: Double = 0.9) {
        self.target = target
        self.format = format
        self.jpegQuality = jpegQuality
    }
}

public enum ResizeStatus: Equatable, Sendable {
    case ready, noChange, unsupported, conflict, invalid   // 优先级见 P7
}

public struct ResizeItem: Identifiable, Equatable, Sendable {
    public let sourceURL: URL
    public let outputURL: URL                   // 统一计算（P5），无论状态
    public let sourceSize: CGSize?              // 有效尺寸（P6）；invalid/unsupported 为 nil
    public let targetSize: CGSize?              // 仅 .ready 有值
    public let status: ResizeStatus
    public var id: URL { sourceURL }            // files 已去重 → sourceURL 唯一

    public init(sourceURL: URL, outputURL: URL, sourceSize: CGSize?,
                targetSize: CGSize?, status: ResizeStatus) {
        self.sourceURL = sourceURL
        self.outputURL = outputURL
        self.sourceSize = sourceSize
        self.targetSize = targetSize
        self.status = status
    }
}