import Foundation

/// Input-acceptance rules for the upscaler UI: which dropped/picked files may
/// enter the batch queue at all. The whitelist mirrors the approved drop-zone
/// contract (PNG / JPG / HEIC / TIFF / WebP); WebP is decode-only downstream.
///
/// Kept in the Kit so the rule is unit-testable without an app-target test
/// bundle (Task 9 TDD note) and can't drift from engine expectations.
public enum UpscaleInputFilter {
    /// Accepted input path extensions, lowercase.
    public static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "webp"]

    /// True when `url`'s path extension is in `supportedExtensions`
    /// (case-insensitive). URLs without an extension are rejected.
    public static func hasSupportedExtension(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// `urls` that pass `hasSupportedExtension`, preserving input order.
    public static func supportedURLs(from urls: [URL]) -> [URL] {
        urls.filter { hasSupportedExtension($0) }
    }
}