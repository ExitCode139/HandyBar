import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

// MARK: - Implementation

/// 8-bit RGB image in the float64 domain of `scripts/parity_check.py`:
/// row-major pixels, values 0...255, 3 channels interleaved.
struct RGBImage {
    let width: Int
    let height: Int
    /// `width * height * 3` values, row-major, RGB per pixel.
    let pixels: [Double]
}

/// PSNR/SSIM mirroring `scripts/parity_check.py` (Wang et al. 2004 SSIM with
/// an 11×11 Gaussian window σ=1.5, data range 255, reflect-padded separable
/// blur, per-channel mean). `ImageMetricsTests` pins the values to the
/// Python implementation's outputs so the Swift golden gates judge the same
/// numbers as the conversion-time parity gate.
enum ImageMetrics {
    // MARK: - Public API

    /// Peak signal-to-noise ratio (dB) of two same-sized RGB images:
    /// `10 · log10(255² / MSE)`. Identical images give `.infinity` (MSE = 0).
    static func psnr(_ a: RGBImage, _ b: RGBImage) -> Double {
        precondition(a.width == b.width && a.height == b.height,
                     "psnr: image dimensions must match")
        precondition(a.pixels.count == b.pixels.count,
                     "psnr: pixel buffers must match")
        var mse = 0.0
        for i in 0..<a.pixels.count {
            let d = a.pixels[i] - b.pixels[i]
            mse += d * d
        }
        mse /= Double(a.pixels.count)
        if mse == 0 { return .infinity }
        return 10.0 * log10((255.0 * 255.0) / mse)
    }

    /// Structural similarity (Wang et al. 2004), mean over the RGB channels.
    /// Identical images give 1.0.
    static func ssim(_ a: RGBImage, _ b: RGBImage) -> Double {
        precondition(a.width == b.width && a.height == b.height,
                     "ssim: image dimensions must match")
        precondition(a.pixels.count == b.pixels.count,
                     "ssim: pixel buffers must match")
        var total = 0.0
        for channel in 0..<3 {
            total += ssimChannel(channelPlane(a, channel), channelPlane(b, channel),
                                 width: a.width, height: a.height)
        }
        return total / 3.0
    }

    // MARK: - Loading

    /// Decodes any decodable image into RGB (alpha is dropped, not composited;
    /// opaque images — the engine's outputs and the goldens — are exact).
    /// Returns nil for files that aren't decodable images.
    static func loadRGB(_ url: URL) -> RGBImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &buffer, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var pixels = [Double](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            pixels[i * 3] = Double(buffer[i * 4])
            pixels[i * 3 + 1] = Double(buffer[i * 4 + 1])
            pixels[i * 3 + 2] = Double(buffer[i * 4 + 2])
        }
        return RGBImage(width: width, height: height, pixels: pixels)
    }

    // MARK: - Internals (mirror parity_check.py)

    private static let ssimC1 = (0.01 * 255.0) * (0.01 * 255.0)
    private static let ssimC2 = (0.003 * 255.0) * (0.003 * 255.0)

    private static func channelPlane(_ image: RGBImage, _ channel: Int) -> [Double] {
        var plane = [Double](repeating: 0, count: image.width * image.height)
        for i in 0..<plane.count {
            plane[i] = image.pixels[i * 3 + channel]
        }
        return plane
    }

    /// Normalized 1-D Gaussian kernel (the 11×11 SSIM window profile).
    private static func gaussianKernel(size: Int = 11, sigma: Double = 1.5) -> [Double] {
        var kernel = [Double](repeating: 0, count: size)
        let center = Double(size - 1) / 2.0
        var sum = 0.0
        for i in 0..<size {
            let x = Double(i) - center
            kernel[i] = exp(-(x * x) / (2.0 * sigma * sigma))
            sum += kernel[i]
        }
        return kernel.map { $0 / sum }
    }

    /// Mirror-reflects an out-of-range index into `0..<n` (numpy 'reflect'
    /// semantics: the edge pixel is not repeated), matching
    /// `TileProcessor.reflectIndex` and parity_check's reflect pad mode.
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

    /// Separable Gaussian blur of one channel plane (11×11 window), mirroring
    /// `_blur` in parity_check.py: reflect-padded (edge-padded when an axis is
    /// too small), vertical pass aligned with the original rows, then a
    /// 'valid' horizontal pass. Tap accumulation order matches numpy's.
    private static func blurChannel(_ plane: [Double], width: Int, height: Int) -> [Double] {
        let kernel = gaussianKernel()
        let pad = kernel.count / 2
        let paddedW = width + 2 * pad
        let paddedH = height + 2 * pad
        let useReflect = min(width, height) > pad

        var padded = [Double](repeating: 0, count: paddedW * paddedH)
        for py in 0..<paddedH {
            let syRaw = py - pad
            for px in 0..<paddedW {
                let sxRaw = px - pad
                let value: Double
                if sxRaw >= 0, sxRaw < width, syRaw >= 0, syRaw < height {
                    value = plane[syRaw * width + sxRaw]
                } else if useReflect {
                    value = plane[reflectIndex(syRaw, height) * width + reflectIndex(sxRaw, width)]
                } else {
                    value = plane[min(max(syRaw, 0), height - 1) * width + min(max(sxRaw, 0), width - 1)]
                }
                padded[py * paddedW + px] = value
            }
        }

        // Vertical pass: output row i aligns with original row i (parity_check).
        var vertical = [Double](repeating: 0, count: height * paddedW)
        for j in 0..<kernel.count {
            for y in 0..<height {
                let srcBase = (j + y) * paddedW
                let dstBase = y * paddedW
                for x in 0..<paddedW {
                    vertical[dstBase + x] += kernel[j] * padded[srcBase + x]
                }
            }
        }

        // Horizontal pass: 'valid' windows over the vertically blurred result.
        var out = [Double](repeating: 0, count: height * width)
        for j in 0..<kernel.count {
            for y in 0..<height {
                let vBase = y * paddedW
                let oBase = y * width
                for x in 0..<width {
                    out[oBase + x] += kernel[j] * vertical[vBase + j + x]
                }
            }
        }
        return out
    }

    /// Mean SSIM over one channel plane (Wang et al. 2004 local statistics).
    private static func ssimChannel(_ x: [Double], _ y: [Double],
                                    width: Int, height: Int) -> Double {
        let muX = blurChannel(x, width: width, height: height)
        let muY = blurChannel(y, width: width, height: height)
        let sigmaXX = blurChannel(x.map { $0 * $0 }, width: width, height: height)
        let sigmaYY = blurChannel(y.map { $0 * $0 }, width: width, height: height)
        let sigmaXY = blurChannel(zip(x, y).map { $0 * $1 }, width: width, height: height)

        var sum = 0.0
        for i in 0..<x.count {
            let varX = sigmaXX[i] - muX[i] * muX[i]
            let varY = sigmaYY[i] - muY[i] * muY[i]
            let covXY = sigmaXY[i] - muX[i] * muY[i]
            let numerator = (2.0 * muX[i] * muY[i] + ssimC1) * (2.0 * covXY + ssimC2)
            let denominator = (muX[i] * muX[i] + muY[i] * muY[i] + ssimC1) * (varX + varY + ssimC2)
            sum += numerator / denominator
        }
        return sum / Double(x.count)
    }
}

// MARK: - Tests (written first; see task-6 brief step 1)

/// Pins the Swift PSNR/SSIM implementations to `scripts/parity_check.py`
/// (Wang et al. 2004, 11×11 Gaussian window σ=1.5, data range 255) so the
/// Swift-side golden gates judge the same numbers as the Python conversion
/// gate. Reference values below were computed with the Python implementation
/// on the deterministic LCG pair in `makeLCGPair()` (2026-12-13).
final class ImageMetricsTests: XCTestCase {
    private static let pythonPSNR_noisyPair = 16.82907471975375
    private static let pythonSSIM_noisyPair = 0.913248429151583
    private static let pythonPSNR_offset10 = 28.25382681099718

    // MARK: - Deterministic fixtures

    /// Two 16×16×3 LCG noise images plus a constant-shifted copy of the first.
    /// Mirrors the Python reference computation exactly (same seed, same LCG).
    private func makeLCGPair() -> (a: RGBImage, b: RGBImage, shifted: RGBImage) {
        var state = 20261213
        func lcg(_ count: Int) -> [Double] {
            (0..<count).map { _ in
                state = (1103515245 * state + 12345) % 2_147_483_648
                return Double(state % 256)
            }
        }
        let side = 16
        let count = side * side * 3
        let a = RGBImage(width: side, height: side, pixels: lcg(count))
        let shiftedPixels = zip(a.pixels, lcg(count)).map { min($0.0 + 10.0, 255.0) }
        let noisyPixels = zip(a.pixels, lcg(count)).map { min(max($0.0 + $0.1 - 128.0, 0.0), 255.0) }
        return (a,
                RGBImage(width: side, height: side, pixels: noisyPixels),
                RGBImage(width: side, height: side, pixels: shiftedPixels))
    }

    /// Smooth gradient base + deterministic uniform noise of ±30 (amplitude
    /// chosen so MSE ≈ 300 → PSNR ≈ 37 dB, well under both gates).
    private func makeSmoothPlusNoise() -> (clean: RGBImage, noisy: RGBImage) {
        let width = 64, height = 64
        var clean = [Double](repeating: 0, count: width * height * 3)
        var state = 987654321
        for y in 0..<height {
            for x in 0..<width {
                state = (1103515245 * state + 12345) % 2_147_483_648
                let noise = Double(state % 61) - 30.0 // uniform-ish in [-30, 30]
                let i = (y * width + x) * 3
                clean[i] = min(max(128.0 + 0.8 * Double(x - width / 2) + noise, 0.0), 255.0)
                clean[i + 1] = min(max(64.0 + 0.5 * Double(y - height / 2) - noise, 0.0), 255.0)
                clean[i + 2] = min(max(192.0 + 0.3 * Double(x + y - width) + noise, 0.0), 255.0)
            }
        }
        // "Clean" reference: the same image without noise (recompute base).
        var pristine = [Double](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 3
                pristine[i] = 128.0 + 0.8 * Double(x - width / 2)
                pristine[i + 1] = 64.0 + 0.5 * Double(y - height / 2)
                pristine[i + 2] = 192.0 + 0.3 * Double(x + y - width)
            }
        }
        return (RGBImage(width: width, height: height, pixels: pristine),
                RGBImage(width: width, height: height, pixels: clean))
    }

    // MARK: - Tests

    func test_identical_images_give_infinite_psnr_and_unit_ssim() {
        let (a, _, _) = makeLCGPair()
        XCTAssertEqual(ImageMetrics.psnr(a, a), .infinity)
        XCTAssertEqual(ImageMetrics.ssim(a, a), 1.0, accuracy: 1e-12)
    }

    func test_noisy_pair_matches_python_reference_values() {
        let (a, b, shifted) = makeLCGPair()
        XCTAssertEqual(ImageMetrics.psnr(a, b), Self.pythonPSNR_noisyPair, accuracy: 1e-9)
        XCTAssertEqual(ImageMetrics.ssim(a, b), Self.pythonSSIM_noisyPair, accuracy: 1e-9)
        XCTAssertEqual(ImageMetrics.psnr(a, shifted), Self.pythonPSNR_offset10, accuracy: 1e-9)
    }

    func test_known_noise_falls_below_both_parity_gates() {
        let (clean, noisy) = makeSmoothPlusNoise()
        let psnr = ImageMetrics.psnr(clean, noisy)
        let ssim = ImageMetrics.ssim(clean, noisy)
        XCTAssertLessThan(psnr, 45.0, "±30 noise must sit below the fp32 PSNR gate")
        XCTAssertLessThan(ssim, 0.98, "±30 noise must sit below the fp16 SSIM gate")
    }

    func test_load_rgb_decodes_png_and_drops_alpha() throws {
        // 4×3 opaque RGBA PNG with known pixel values. Engine outputs and the
        // committed goldens are opaque, so this is the exact round-trip the
        // metric gates rely on: alpha is dropped (RGB-only output), values
        // survive verbatim. (Semi-transparent inputs would decode into the
        // premultiplied domain — out of scope for the golden gates.)
        let width = 4, height = 3
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                bytes[i] = UInt8(x * 10)
                bytes[i + 1] = UInt8(y * 20)
                bytes[i + 2] = UInt8(255 - x)
                bytes[i + 3] = 255 // opaque: premultiplied == straight, exact round-trip
            }
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagemetrics-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let pngURL = dir.appendingPathComponent("sample.png")

        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(pngURL as CFURL,
                                                                UTType.png.identifier as CFString,
                                                                1, nil)
        else {
            XCTFail("cannot build sample PNG")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            XCTFail("cannot write sample PNG")
            return
        }

        let loaded = try XCTUnwrap(ImageMetrics.loadRGB(pngURL))
        XCTAssertEqual(loaded.width, width)
        XCTAssertEqual(loaded.height, height)
        XCTAssertEqual(loaded.pixels.count, width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 3
                XCTAssertEqual(loaded.pixels[i], Double(x * 10))
                XCTAssertEqual(loaded.pixels[i + 1], Double(y * 20))
                XCTAssertEqual(loaded.pixels[i + 2], Double(255 - x))
            }
        }
    }

    func test_load_rgb_returns_nil_for_non_image() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagemetrics-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let textURL = dir.appendingPathComponent("not-image.png")
        try? "definitely not an image".write(to: textURL, atomically: true, encoding: .utf8)
        XCTAssertNil(ImageMetrics.loadRGB(textURL))
    }
}