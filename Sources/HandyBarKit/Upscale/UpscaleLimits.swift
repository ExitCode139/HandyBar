import Foundation
import ImageIO

/// Pixel-count thresholds and header-only image probing used by the batch
/// queue's soft-warning path.
public enum UpscaleLimits {
    /// Images above this pixel count get a soft warning in the UI; processing
    /// still proceeds (spec's "large image" guidance). Calibrated for scale-4
    /// upscales: post-Phase-2 streaming blend peaks ~80–90 B/input pixel, so
    /// 30 MP ≈ 2.4–2.7 GB stays within an 8 GB machine's budget while 50 MP
    /// (~4–4.5 GB) is already tight there. Revisit if an x8 model lands
    /// (per-pixel cost ×4).
    public static let softWarningPixelCount = 30_000_000

    /// True when `width × height` exceeds `softWarningPixelCount`. Uses
    /// `Double` arithmetic so absurd dimensions cannot overflow `Int`.
    public static func exceedsSoftWarning(width: Int, height: Int) -> Bool {
        Double(width) * Double(height) > Double(softWarningPixelCount)
    }

    /// Reads pixel dimensions from the image header only — no full decode.
    /// Returns nil for files that aren't decodable images.
    public static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (width, height)
    }
}