import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// License-clean stand-in for Phase 1's Core ML engine: ImageIO decode →
/// Core Image `CILanczosScaleTransform` → re-encode into the output file's
/// format. No machine learning involved; used by tests and as a fallback.
public struct MockUpscaleEngine: UpscaleEngine {
    public init() {}

    public var id: String { "mock" }

    public func upscale(input: URL, scale: Int, modelID: String, output: URL) async throws -> URL {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw UpscaleError.unsupportedFormat(input)
        }

        let filter = CIFilter(name: "CILanczosScaleTransform")
        filter?.setValue(CIImage(cgImage: cgImage), forKey: kCIInputImageKey)
        filter?.setValue(CGFloat(scale), forKey: kCIInputScaleKey)
        filter?.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard let scaled = filter?.outputImage else {
            throw UpscaleError.unsupportedFormat(input)
        }

        let context = CIContext()
        guard let upscaled = context.createCGImage(scaled, from: scaled.extent) else {
            throw UpscaleError.unsupportedFormat(input)
        }

        let typeIdentifier: String
        switch output.pathExtension.lowercased() {
        case "png": typeIdentifier = UTType.png.identifier
        case "jpg", "jpeg": typeIdentifier = UTType.jpeg.identifier
        case "heic": typeIdentifier = UTType.heic.identifier
        case "tiff": typeIdentifier = UTType.tiff.identifier
        case "webp": typeIdentifier = "org.webmproject.webp" // no UTType.webp static in this SDK
        default: throw UpscaleError.unsupportedFormat(output)
        }

        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, typeIdentifier as CFString, 1, nil) else {
            throw UpscaleError.unsupportedFormat(output)
        }
        CGImageDestinationAddImage(destination, upscaled, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw UpscaleError.unsupportedFormat(output)
        }
        return output
    }
}

extension MockUpscaleEngine: ProgressReportingUpscaleEngine {
    /// The mock does real work in one shot, so it reports completion only.
    public func upscale(input: URL, scale: Int, modelID: String, output: URL,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let url = try await upscale(input: input, scale: scale, modelID: modelID, output: output)
        progress(1.0)
        return url
    }
}
