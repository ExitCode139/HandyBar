import Foundation
import ImageIO

/// Pixel-count thresholds and header-only image probing used by the batch
/// queue's soft-warning path.
public enum UpscaleLimits {
    /// Images above this pixel count get a soft warning in the UI; processing
    /// still proceeds (spec's "large image" guidance).
    public static let softWarningPixelCount = 50_000_000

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