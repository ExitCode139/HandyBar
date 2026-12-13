import Foundation

/// Builds upscale output paths per spec §5.3:
/// `<name-without-extension>_handybar_<scale>x_<modelID>.<targetFormat>`,
/// written next to the input file. If that path already exists, a numeric
/// suffix (`-1`, `-2`, …) is inserted before the extension to avoid
/// overwriting a previous result.
public enum OutputNaming {
    public static func outputURL(for input: URL, scale: Int, modelID: String, targetFormat: String) -> URL {
        let base = input.deletingPathExtension().lastPathComponent
        let directory = input.deletingLastPathComponent()
        let stem = "\(base)_handybar_\(scale)x_\(modelID)"
        var candidate = directory.appendingPathComponent("\(stem).\(targetFormat)")
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(stem)-\(suffix).\(targetFormat)")
            suffix += 1
        }
        return candidate
    }
}
