import CoreGraphics
import CoreImage
import CoreML
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Phase 1's real engine: ImageIO decode → `TileProcessor` tiling → Core ML
/// RealESRGAN prediction → crop/quantize → encode.
///
/// Model contract (see `Sources/HandyBar/Resources/ModelManifest.json` and
/// the task-5 report §6): input feature `"tile"` `[1,3,512,512]` float RGB in
/// 0...1; output `"output"` `[1,3,2048,2048]` float. Each pad-extended tile
/// is mapped onto the fixed 512×512 model window — center-reflect-padded when
/// it fits (numpy 'reflect' semantics, a SECOND independent reflect pass on
/// top of TileProcessor's border ring), or center-cropped when the padded
/// tile exceeds 512 (border tiles) — and the 4x prediction is cropped back to
/// the padded tile. Quantization mirrors the torch reference: clamp [0,1] →
/// ×255 → round-half-to-even → uint8. With default tiling parameters,
/// `Fixtures/gradient_64.png` therefore reproduces the committed goldens
/// (the Task 6 parity/E2E tests gate this).
///
/// Scale handling: 4 is native; 2 upscales 4x (tiles planned at 4x) and then
/// Lanczos-downsamples the merged canvas by 0.5; any other factor throws
/// `.unsupportedScale`. Memory profile (verified against `TileProcessor.process`,
/// updated 2026-12-15 — Phase 2 地基① band blend landed): `process` now
/// accumulates in horizontal bands (`bandH` input rows at a time) instead of
/// whole-canvas buffers — source (4 B/input pixel) + output canvas (64) +
/// band-local Float buffers (~20 @ bandH 256) + bounded carry-over cache
/// (worst case ~+5–17) ≈ 78–105 B/input pixel @ scale 4 (the old full-canvas
/// 384 B/input pixel profile is retired). A 24 MP photo now peaks at ~2.6–2.7
/// GB resident (measured, `TileProcessorMemoryTests`; the old profile was
/// ~9.3 GB) — it fits an 8 GB machine. The queue's soft warning fires above
/// 30 MP (`UpscaleLimits`). The former Phase 1 memory limitation (Phase 1
/// spec §6) is resolved by Phase 2 地基① — see
/// `docs/superpowers/specs/2026-12-14-handybar-phase2-streaming-blend-design.md`.
public final class CoreMLEngine: ProgressReportingUpscaleEngine, @unchecked Sendable {
    /// The converted models are fixed at 512×512 input / 4x output.
    static let modelSide = 512
    static let nativeScale = 4

    private let model: MLModel

    /// Default compute: CPU + GPU. The shipped models are fp32, which the ANE
    /// cannot run — `.cpuAndNeuralEngine` therefore meant CPU-only and was
    /// ~14× slower than the GPU path (owner-machine benchmark 2026-12-13:
    /// 27.1 s → 1.92 s per 512² fp32 tile). `.cpuAndGPU` keeps routing
    /// deterministic; because GPU fp32 kernels differ from CPU at the
    /// epsilon level, the parity/E2E PSNR gates re-verify output fidelity.
    public init(modelURL: URL, compute: MLComputeUnits = .cpuAndGPU) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = compute
        self.model = try MLModel(contentsOf: modelURL, configuration: configuration)
    }

    public var id: String { "coreml" }

    // MARK: - UpscaleEngine

    /// Forwards to the progress variant with an empty callback.
    public func upscale(input: URL, scale: Int, modelID: String, output: URL) async throws -> URL {
        try await upscale(input: input, scale: scale, modelID: modelID, output: output) { _ in }
    }

    public func upscale(input: URL, scale: Int, modelID: String, output: URL,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard scale == Self.nativeScale || scale == 2 else {
            throw UpscaleError.unsupportedScale(scale)
        }
        let (source, width, height) = try Self.decodeRGBA8(input)

        do {
            // Tiles are always planned/rendered at the model's native 4x;
            // scale 2 downsamples the merged canvas afterwards.
            let specs = TileProcessor.plan(width: width, height: height, scale: Self.nativeScale)
            let total = Double(specs.count)
            var completedTiles = 0
            let inputBuffer = try ModelInputBuffer()

            let canvas4x = try TileProcessor.process(source: source, width: width, height: height,
                                                     scale: Self.nativeScale) { spec, padded in
                // Cooperative cancellation at tile boundaries.
                try Task.checkCancellation()
                let tile = try self.renderTile(spec, padded: padded, input: inputBuffer)
                completedTiles += 1
                progress(Double(completedTiles) / total)
                return tile
            }

            let canvas4xImage = try Self.cgImage(fromRGBA8: canvas4x,
                                                 width: width * Self.nativeScale,
                                                 height: height * Self.nativeScale)
            let finalImage = scale == 2 ? try Self.downsampleHalf(canvas4xImage) : canvas4xImage
            try Self.encode(finalImage, to: output)
            return output
        } catch {
            // No partial output survives a failed (or cancelled) run.
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    // MARK: - Tiling / prediction

    /// Maps one pad-extended tile through the model and returns it upscaled
    /// 4x as contiguous RGBA8 `((w+2p)*4)²` bytes — TileProcessor's render
    /// contract. Per axis, the padded tile is placed inside the 512×512 model
    /// window: centered with numpy-'reflect' padding when it fits, or the
    /// window is a 512-px center crop of the tile when it exceeds 512 (only
    /// the core is ever consumed by TileProcessor, so prediction misses at
    /// the tile's outer edges are edge-replicated).
    private func renderTile(_ spec: TileSpec, padded: Data, input: ModelInputBuffer) throws -> Data {
        let tileW = Int(spec.inputRect.width)
        let tileH = Int(spec.inputRect.height)
        let pad = spec.padAmount
        let srcW = tileW + 2 * pad // padded tile size
        let srcH = tileH + 2 * pad
        let side = Self.modelSide

        // Per-axis placement of the padded tile inside the model window.
        let xFits = srcW <= side
        let yFits = srcH <= side
        let xOff = xFits ? (side - srcW) / 2 : 0 // tile origin in model space
        let yOff = yFits ? (side - srcH) / 2 : 0
        let xWin = xFits ? 0 : (srcW - side) / 2 // crop-window origin in tile space
        let yWin = yFits ? 0 : (srcH - side) / 2

        // Fill the fp32 [1,3,512,512] input: padded RGB / 255, NCHW — the
        // torch reference pairs uint8/255 float32 with the model exactly so.
        let pixels = input.pixels
        let planeSize = side * side
        padded.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: UInt8.self)
            for my in 0..<side {
                let sy = yFits ? Self.reflectIndex(my - yOff, srcH) : yWin + my
                let rowBase = sy * srcW * 4
                let planeBase = my * side
                for mx in 0..<side {
                    let sx = xFits ? Self.reflectIndex(mx - xOff, srcW) : xWin + mx
                    let px = rowBase + sx * 4
                    let dst = planeBase + mx
                    pixels[dst] = Float(src[px]) / 255.0
                    pixels[planeSize + dst] = Float(src[px + 1]) / 255.0
                    pixels[2 * planeSize + dst] = Float(src[px + 2]) / 255.0
                }
            }
        }

        // Predict (autoreleasepool: each prediction allocates a ~50 MB fp32
        // output multiarray; nothing may outlive this scope).
        let featureProvider = try MLDictionaryFeatureProvider(dictionary: ["tile": input.array])
        let prediction = try autoreleasepool {
            try self.model.prediction(from: featureProvider)
        }
        let output = try Self.checkedOutputArray(from: prediction)

        // Crop the 4x prediction back to the padded tile and quantize
        // (clamp [0,1] → ×255 → round-half-to-even → uint8), alpha 255.
        let outW = srcW * Self.nativeScale
        let outH = srcH * Self.nativeScale
        var result = Data(count: outW * outH * 4)
        result.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: UInt8.self)
            for oy in 0..<outH {
                let py = oy >> 2 // padded-tile row this output pixel belongs to
                let subY = oy & 3 // sub-row within that row's 4x prediction block
                // The prediction is 4x the model input: padded-tile row `py`
                // sits at model input row (yOff + py), whose prediction block
                // starts at ×4 — plus this pixel's sub-row offset.
                let my = (yFits ? yOff + py : min(max(py - yWin, 0), side - 1))
                    * Self.nativeScale + subY
                let rowBase = oy * outW
                for ox in 0..<outW {
                    let px = ox >> 2
                    let subX = ox & 3
                    let mx = (xFits ? xOff + px : min(max(px - xWin, 0), side - 1))
                        * Self.nativeScale + subX
                    let di = (rowBase + ox) * 4
                    dst[di] = Self.quantize(output, channel: 0, row: my, col: mx)
                    dst[di + 1] = Self.quantize(output, channel: 1, row: my, col: mx)
                    dst[di + 2] = Self.quantize(output, channel: 2, row: my, col: mx)
                    dst[di + 3] = 255
                }
            }
        }
        return result
    }

    /// Validates the prediction's `"output"` feature against the documented
    /// `[1,3,2048,2048]` contract and returns a typed view of its storage.
    private static func checkedOutputArray(from prediction: MLFeatureProvider) throws -> ModelOutput {
        guard let array = prediction.featureValue(for: "output")?.multiArrayValue else {
            throw CoreMLEngineError.missingOutputFeature
        }
        let shape = array.shape.map { $0.intValue }
        let side = 2048
        guard shape == [1, 3, side, side],
              array.strides.map({ $0.intValue }) == [3 * side * side, side * side, side, 1] else {
            throw CoreMLEngineError.unexpectedOutputShape(shape)
        }
        let capacity = 3 * side * side
        switch array.dataType {
        case .float32:
            return .float32(array.dataPointer.bindMemory(to: Float.self, capacity: capacity))
        case .float16:
            // Kept for future fp16-precision models (all shipped models are fp32).
            return .float16(array.dataPointer.bindMemory(to: Float16.self, capacity: capacity))
        default:
            throw CoreMLEngineError.unsupportedOutputDataType(String(describing: array.dataType))
        }
    }

    /// Torch-reference quantization: clamp [0,1] → ×255 → round-half-to-even
    /// → uint8 (matches `(out * 255.0).round().astype(np.uint8)`).
    @inline(__always)
    private static func quantize(_ output: ModelOutput, channel: Int, row: Int, col: Int) -> UInt8 {
        let v = min(max(output.value(channel: channel, row: row, col: col), 0.0), 1.0)
        return UInt8(clamping: Int((v * 255.0).rounded(.toNearestOrEven)))
    }

    /// Mirror-reflects an out-of-range index into `0..<n` (numpy 'reflect'
    /// semantics: the edge pixel is not repeated). Mirrors
    /// `TileProcessor.reflectIndex` and the conversion script's golden
    /// geometry (task-5 report §6, second reflect pass).
    private static func reflectIndex(_ i: Int, _ n: Int) -> Int {
        precondition(n > 0)
        if n == 1 { return 0 }
        var v = i
        while true {
            if v < 0 {
                v = -v
            } else if v >= n {
                v = 2 * (n - 1) - v
            } else {
                return v
            }
        }
    }

    // MARK: - Image I/O

    /// ImageIO decode into contiguous RGBA8 (`width*height*4` bytes);
    /// undecodable input throws `.unsupportedFormat`.
    private static func decodeRGBA8(_ url: URL) throws -> (data: Data, width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw UpscaleError.unsupportedFormat(url)
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw UpscaleError.unsupportedFormat(url)
        }
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &buffer, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw UpscaleError.unsupportedFormat(url)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (Data(buffer), width, height)
    }

    /// Wraps contiguous RGBA8 bytes as a CGImage (opaque — engine outputs
    /// always carry alpha 255).
    private static func cgImage(fromRGBA8 data: Data, width: Int, height: Int) throws -> CGImage {
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else {
            throw CoreMLEngineError.cgImageCreationFailed
        }
        return image
    }

    /// Scale 2: Lanczos 0.5 downsample of the merged 4x canvas
    /// (`CILanczosScaleTransform`, per the brief).
    private static func downsampleHalf(_ image: CGImage) throws -> CGImage {
        guard let filter = CIFilter(name: "CILanczosScaleTransform") else {
            throw CoreMLEngineError.ciRenderingFailed
        }
        filter.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
        filter.setValue(0.5, forKey: kCIInputScaleKey)
        filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard let scaled = filter.outputImage,
              let result = CIContext().createCGImage(scaled, from: scaled.extent) else {
            throw CoreMLEngineError.ciRenderingFailed
        }
        return result
    }

    /// Encodes the final image into `output`'s format (same table as
    /// `MockUpscaleEngine`); write failures surface as `.writeFailed`.
    private static func encode(_ image: CGImage, to output: URL) throws {
        let typeIdentifier: String
        switch output.pathExtension.lowercased() {
        case "png": typeIdentifier = UTType.png.identifier
        case "jpg", "jpeg": typeIdentifier = UTType.jpeg.identifier
        case "heic": typeIdentifier = UTType.heic.identifier
        case "tiff": typeIdentifier = UTType.tiff.identifier
        case "webp": typeIdentifier = "org.webmproject.webp" // no UTType.webp static in this SDK
        default: throw UpscaleError.unsupportedFormat(output)
        }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL,
                                                                typeIdentifier as CFString, 1, nil) else {
            throw UpscaleError.writeFailed(output)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw UpscaleError.writeFailed(output)
        }
    }

    // MARK: - Types

    /// Reusable fp32 `[1,3,512,512]` model input buffer, allocated once per
    /// upscale run and refilled (fully) per tile.
    private final class ModelInputBuffer {
        let array: MLMultiArray
        let pixels: UnsafeMutablePointer<Float>

        init() throws {
            let side = CoreMLEngine.modelSide
            array = try MLMultiArray(shape: [1, 3, side, side].map { NSNumber(value: $0) },
                                     dataType: .float32)
            guard array.strides.map({ $0.intValue }) == [3 * side * side, side * side, side, 1] else {
                throw CoreMLEngineError.nonContiguousModelInput
            }
            pixels = array.dataPointer.bindMemory(to: Float.self, capacity: 3 * side * side)
        }
    }

    /// Typed view over a validated prediction's contiguous `[1,3,2048,2048]`
    /// storage (fp32 today; fp16 kept for future fp16-precision models).
    private enum ModelOutput {
        case float32(UnsafePointer<Float>)
        case float16(UnsafePointer<Float16>)

        private static let planeSize = 2048 * 2048

        func value(channel: Int, row: Int, col: Int) -> Float {
            let index = channel * Self.planeSize + row * 2048 + col
            switch self {
            case .float32(let pixels): return pixels[index]
            case .float16(let pixels): return Float(pixels[index])
            }
        }
    }

    /// Contract violations inside the engine (the model doesn't honor the
    /// documented tile/output contract). Deliberately NOT `UpscaleError`
    /// cases — the public error enum is unchanged per the task brief.
    private enum CoreMLEngineError: Error, CustomStringConvertible {
        case nonContiguousModelInput
        case missingOutputFeature
        case unexpectedOutputShape([Int])
        case unsupportedOutputDataType(String)
        case cgImageCreationFailed
        case ciRenderingFailed

        var description: String {
            switch self {
            case .nonContiguousModelInput:
                return "Core ML model input array is unexpectedly non-contiguous"
            case .missingOutputFeature:
                return "model prediction has no \"output\" multiarray feature"
            case .unexpectedOutputShape(let shape):
                return "model output shape \(shape), expected [1, 3, 2048, 2048]"
            case .unsupportedOutputDataType(let type):
                return "model output data type \(type), expected float32/float16"
            case .cgImageCreationFailed:
                return "cannot wrap the upscaled canvas as a CGImage"
            case .ciRenderingFailed:
                return "Core Image Lanczos downsample failed"
            }
        }
    }
}