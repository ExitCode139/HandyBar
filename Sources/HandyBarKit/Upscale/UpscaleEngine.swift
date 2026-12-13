import Foundation

/// Failure modes shared by all upscale engines.
public enum UpscaleError: Error {
    /// The input (or requested output) format could not be decoded/encoded.
    case unsupportedFormat(URL)
    /// The requested model/variant identifier is not available.
    case modelNotFound(String)
    /// The upscaled result could not be written to the output URL.
    case writeFailed(URL)
    /// The requested upscale factor is not supported.
    case unsupportedScale(Int)
}

/// Interface an image upscaler implements; Phase 1's Core ML engine
/// (e.g. `"coreml-x4plus"`) and the Phase 0 `"mock"` engine share it.
public protocol UpscaleEngine: Sendable {
    /// Stable engine identifier used in output naming and settings.
    var id: String { get }

    /// Upscales `input` by `scale`× and writes the result to `output`.
    /// - Parameter modelID: Model/variant identifier, kept for provenance.
    /// - Returns: The `output` URL that was written.
    func upscale(input: URL, scale: Int, modelID: String, output: URL) async throws -> URL
}

/// An `UpscaleEngine` that can additionally report progress as a 0...1
/// fraction while running. The batch queue consumes this; plain engines keep
/// the original method only.
public protocol ProgressReportingUpscaleEngine: UpscaleEngine {
    func upscale(input: URL, scale: Int, modelID: String, output: URL,
                 progress: @escaping @Sendable (Double) -> Void) async throws -> URL
}
