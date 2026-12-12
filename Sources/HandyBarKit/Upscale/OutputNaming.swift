import Foundation

/// Builds upscale output paths per spec §5.3:
/// `<name-without-extension>_handybar_<scale>x_<modelID>.<targetFormat>`,
/// written next to the input file.
public enum OutputNaming {
    public static func outputURL(for input: URL, scale: Int, modelID: String, targetFormat: String) -> URL {
        let base = input.deletingPathExtension().lastPathComponent
        let name = "\(base)_handybar_\(scale)x_\(modelID).\(targetFormat)"
        return input.deletingLastPathComponent().appendingPathComponent(name)
    }
}
