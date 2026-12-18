import Foundation
import ImageIO
import CoreGraphics
import os

/// 缩放计划器（设计 D3）：plan = 纯逻辑 + 只读磁盘探测（fileExists），不写盘；
/// apply/undo = ImageIO 磁盘层（Task 2 追加）。plan 本身零日志——纯产出（P23），
/// 日志留给 apply/undo 的失败项（A1：不伪造、不静默吞错）。
public struct ResizePlanner: Sendable {
    /// 日志约定（沿 PowerRename/Upscaler 先例）；plan 本身零日志——纯产出，
    /// 日志留给 apply/undo 的失败项（P23）。
    private static let logger = Logger(subsystem: "com.exitcode139.handybar",
                                      category: "ImageResizer")

    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// 逐项计划（设计 D3 + 钉值 P2–P7/P20）。读头不读全图。按 files 顺序逐项。
    public func plan(files: [URL], spec: ResizeSpec) -> [ResizeItem] {
        var items: [ResizeItem] = []
        items.reserveCapacity(files.count)
        for url in files {
            items.append(planItem(url, spec: spec))
        }
        return items
    }

    private func planItem(_ url: URL, spec: ResizeSpec) -> ResizeItem {
        // 2. outputURL 统一计算（P5），无论状态
        let outputURL = Self.outputURL(for: url, spec: spec)

        // 1. 源不可读（不存在/无法识别）→ invalid
        //    注（builder check 2026-12-18）：垃圾字节/空文件 source 非 nil 但
        //    count = 0、properties nil → 落入下方属性缺失分支，同样 invalid。
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return ResizeItem(sourceURL: url, outputURL: outputURL,
                              sourceSize: nil, targetSize: nil, status: .invalid)
        }

        // 3. 动图（P4：CGImageSourceGetCount > 1）→ unsupported，先于尺寸判定（P7）
        guard CGImageSourceGetCount(source) <= 1 else {
            return ResizeItem(sourceURL: url, outputURL: outputURL,
                              sourceSize: nil, targetSize: nil, status: .unsupported)
        }

        // 4. 读头属性：像素宽/高缺失或 0 → invalid；方向 ≥ 5 → 有效尺寸互换（P6）
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let rawW = props?[kCGImagePropertyPixelWidth] as? Int, rawW > 0,
              let rawH = props?[kCGImagePropertyPixelHeight] as? Int, rawH > 0 else {
            return ResizeItem(sourceURL: url, outputURL: outputURL,
                              sourceSize: nil, targetSize: nil, status: .invalid)
        }
        let orientation = props?[kCGImagePropertyOrientation] as? Int ?? 1
        let (effW, effH) = orientation >= 5 ? (rawH, rawW) : (rawW, rawH)
        let sourceSize = CGSize(width: effW, height: effH)

        // 5. fit-inside 绝不放大（P3）：scale ≥ 1.0 → noChange
        let box = spec.target.box
        let scale = min(Double(box.width) / Double(effW), Double(box.height) / Double(effH))
        guard scale < 1.0 else {
            return ResizeItem(sourceURL: url, outputURL: outputURL,
                              sourceSize: sourceSize, targetSize: nil, status: .noChange)
        }

        // 6. floor 取整（P20，保不超框）；退化目标（P2）→ invalid
        let tw = Int(floor(Double(effW) * scale))
        let th = Int(floor(Double(effH) * scale))
        guard tw >= 1, th >= 1 else {
            return ResizeItem(sourceURL: url, outputURL: outputURL,
                              sourceSize: nil, targetSize: nil, status: .invalid)
        }
        let targetSize = CGSize(width: tw, height: th)

        // 7. 输出已存在 → conflict（P5 后缀保证源 ≠ 目标，无需同文件排除）
        guard !fileManager.fileExists(atPath: outputURL.path) else {
            return ResizeItem(sourceURL: url, outputURL: outputURL,
                              sourceSize: sourceSize, targetSize: targetSize, status: .conflict)
        }

        // 8. ready
        return ResizeItem(sourceURL: url, outputURL: outputURL,
                          sourceSize: sourceSize, targetSize: targetSize, status: .ready)
    }

    /// P5 输出命名：源目录 / (stem + "-resized" + "." + ext)。
    /// keepOriginal → 源 pathExtension 原样（含大小写）；jpeg → jpg；png → png。
    private static func outputURL(for url: URL, spec: ResizeSpec) -> URL {
        let ext: String
        switch spec.format {
        case .keepOriginal: ext = url.pathExtension
        case .jpeg:         ext = "jpg"
        case .png:          ext = "png"
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().appendingPathComponent("\(stem)-resized.\(ext)")
    }
}

/// 单项执行结果（沿 RenameApplyOutcome 同构）。
public struct ResizeApplyOutcome: Equatable, Sendable {
    public let sourceURL: URL
    public let outputURL: URL
    public let succeeded: Bool
    public let failureReason: String?   // 错误描述；Logger 用，UI 只呈现计数
}

/// 一次成功批次的生成文件记录（撤销依据）。
public struct ResizeBatch: Equatable, Sendable {
    public let outputs: [URL]           // apply 成功项输出 URL，按 items 顺序
    public var isEmpty: Bool { outputs.isEmpty }
}

extension ResizePlanner {
    /// 执行 .ready 项（P9 内部过滤）。部分失败不阻塞整批（逐项结果 + Logger
    /// 诚实记录，A1）。spec 由调用方传入（T3 控制器 @Published spec）——必选
    /// 参数不设默认值：静默默认会在调用方遗漏时以错误格式/质量落盘，违反 A1
    /// 诚实（2026-12-18 裁决⑥）。
    /// 不重新探测冲突——plan 之后的磁盘变化由 destination 创建/finalize 失败
    /// 如实暴露（测试 19 即此路径）。
    @discardableResult
    public func apply(_ items: [ResizeItem], spec: ResizeSpec) -> (results: [ResizeApplyOutcome], batch: ResizeBatch) {
        var results: [ResizeApplyOutcome] = []
        var outputs: [URL] = []
        for item in items where item.status == .ready {
            // ready 必有 targetSize（plan 不变量）；手工构造项缺失 → failed 如实（A1 防御）
            guard let target = item.targetSize, target.width >= 1, target.height >= 1 else {
                Self.logApplyFailure(item, "missing target size")
                results.append(ResizeApplyOutcome(sourceURL: item.sourceURL, outputURL: item.outputURL,
                                                  succeeded: false, failureReason: "missing target size"))
                continue
            }
            let tw = Int(target.width)
            let th = Int(target.height)

            // 解码（Review Focus 4）：源头 + thumbnail 子采样解码——内存有界，
            // 禁全图解码；WithTransform = 方向烘入（D5）
            guard let source = CGImageSourceCreateWithURL(item.sourceURL as CFURL, nil) else {
                Self.logApplyFailure(item, "source not readable")
                results.append(ResizeApplyOutcome(sourceURL: item.sourceURL, outputURL: item.outputURL,
                                                  succeeded: false, failureReason: "source not readable"))
                continue
            }
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(tw, th),
            ]
            guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
                Self.logApplyFailure(item, "thumbnail decode failed")
                results.append(ResizeApplyOutcome(sourceURL: item.sourceURL, outputURL: item.outputURL,
                                                  succeeded: false, failureReason: "thumbnail decode failed"))
                continue
            }

            // 精确尺寸：thumbnail 比例/取整可能与 (tw, th) 不一致 → CGBitmapContext
            // 重绘到精确尺寸（CoreMLEngine 先例）；相等 → 直用（优化）
            var finalImage = decoded
            if decoded.width != tw || decoded.height != th {
                guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    Self.logApplyFailure(item, "bitmap context creation failed")
                    results.append(ResizeApplyOutcome(sourceURL: item.sourceURL, outputURL: item.outputURL,
                                                      succeeded: false, failureReason: "bitmap context creation failed"))
                    continue
                }
                ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: CGFloat(tw), height: CGFloat(th)))
                guard let exact = ctx.makeImage() else {
                    Self.logApplyFailure(item, "exact-size redraw failed")
                    results.append(ResizeApplyOutcome(sourceURL: item.sourceURL, outputURL: item.outputURL,
                                                      succeeded: false, failureReason: "exact-size redraw failed"))
                    continue
                }
                finalImage = exact
            }

            // 编码类型（D5）：keepOriginal → 源类型透传；jpeg/png 固定。
            // 损出（P8）：jpeg 必设 / keepOriginal 且源 ∈ {jpeg, heic} 设（clamp
            // 0...1）；png 绝不设。
            let typeIdentifier: CFString
            var destinationProperties: [CFString: Any] = [:]
            switch spec.format {
            case .keepOriginal:
                guard let sourceType = CGImageSourceGetType(source) else {
                    Self.logApplyFailure(item, "source type unknown")
                    results.append(ResizeApplyOutcome(sourceURL: item.sourceURL, outputURL: item.outputURL,
                                                      succeeded: false, failureReason: "source type unknown"))
                    continue
                }
                typeIdentifier = sourceType
                let sourceTypeStr = sourceType as String
                if sourceTypeStr == "public.jpeg" || sourceTypeStr == "public.heic" {
                    destinationProperties[kCGImageDestinationLossyCompressionQuality] =
                        Self.clampedQuality(spec.jpegQuality)
                }
            case .jpeg:
                typeIdentifier = "public.jpeg" as CFString
                destinationProperties[kCGImageDestinationLossyCompressionQuality] =
                    Self.clampedQuality(spec.jpegQuality)
            case .png:
                typeIdentifier = "public.png" as CFString    // 绝不设质量键（P8）
            }

            guard let destination = CGImageDestinationCreateWithURL(item.outputURL as CFURL,
                                                                    typeIdentifier, 1, nil) else {
                Self.logApplyFailure(item, "cannot create image destination")
                results.append(ResizeApplyOutcome(sourceURL: item.sourceURL, outputURL: item.outputURL,
                                                  succeeded: false, failureReason: "cannot create image destination"))
                continue
            }
            // 质量键经 AddImage options 下发（builder check 2026-12-18 实证：
            // CGImageDestinationSetProperties 通道对 JPEG 质量为 no-op——0.2 与
            // 0.95 产出字节数恒等于无质量基线；AddImage options 通道方向性成立）
            CGImageDestinationAddImage(destination, finalImage,
                                       destinationProperties.isEmpty ? nil : destinationProperties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                Self.logApplyFailure(item, "encode failed (finalize)")
                results.append(ResizeApplyOutcome(sourceURL: item.sourceURL, outputURL: item.outputURL,
                                                  succeeded: false, failureReason: "encode failed (finalize)"))
                continue
            }

            results.append(ResizeApplyOutcome(sourceURL: item.sourceURL, outputURL: item.outputURL,
                                              succeeded: true, failureReason: nil))
            outputs.append(item.outputURL)
        }
        return (results, ResizeBatch(outputs: outputs))
    }

    /// 逆序撤销（P10）：删除生成的文件；不存在 → failed 结果如实（不伪造）。
    /// 空批次 → [] 幂等。batch 仅记录输出 URL（无源），outcome 两端即同一 URL
    /// （被删除的生成文件）。
    @discardableResult
    public func undo(_ batch: ResizeBatch) -> [ResizeApplyOutcome] {
        var outcomes: [ResizeApplyOutcome] = []
        for output in batch.outputs.reversed() {
            let name = output.lastPathComponent
            guard fileManager.fileExists(atPath: output.path) else {
                Self.logger.error("undo skipped: \(name, privacy: .public) not found (undoFailed)")
                outcomes.append(ResizeApplyOutcome(sourceURL: output, outputURL: output,
                                                   succeeded: false, failureReason: "output not found"))
                continue
            }
            do {
                try fileManager.removeItem(at: output)
                outcomes.append(ResizeApplyOutcome(sourceURL: output, outputURL: output,
                                                   succeeded: true, failureReason: nil))
            } catch {
                Self.logger.error("undo delete failed: \(name, privacy: .public): \(String(describing: error), privacy: .public) (undoFailed)")
                outcomes.append(ResizeApplyOutcome(sourceURL: output, outputURL: output,
                                                   succeeded: false, failureReason: error.localizedDescription))
            }
        }
        return outcomes
    }

    /// 质量 clamp（P8：0...1）
    private static func clampedQuality(_ quality: Double) -> Double {
        min(max(quality, 0), 1)
    }

    /// apply 失败项 Logger（P23：仅失败路径；plan 零日志）
    private static func logApplyFailure(_ item: ResizeItem, _ reason: String) {
        Self.logger.error("apply failed: \(item.sourceURL.lastPathComponent, privacy: .public): \(reason, privacy: .public) (applyFailed)")
    }
}