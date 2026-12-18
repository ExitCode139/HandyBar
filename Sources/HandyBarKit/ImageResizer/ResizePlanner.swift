import Foundation
import ImageIO

/// 缩放计划器（设计 D3）：plan = 纯逻辑 + 只读磁盘探测（fileExists），不写盘；
/// apply/undo = ImageIO 磁盘层（Task 2 追加）。plan 本身零日志——纯产出（P23），
/// 日志留给 apply/undo 的失败项（A1：不伪造、不静默吞错）。
public struct ResizePlanner: Sendable {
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