import XCTest
import HandyBarKit
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// ResizePlanner 计划层测试（T1 brief，14 条）：
/// fit-inside 横/纵（P1/P20 floor）/ 自定义框 / 已符合 noChange（含 scale==1.0 边界，P3）/
/// EXIF 方向有效尺寸互换（P6）/ 动图 unsupported（P4）/ 损坏文件 invalid /
/// 退化目标 invalid（P2）/ 输出已存在 conflict / 输出命名按格式（P5）/
/// 优先级 unsupported > noChange（P7）/ 非图片 invalid / floor 钉死 1280×639。
/// 全部 fixture 用临时目录（setUp 建、tearDown 删）程序化生成，不碰真实文件系统。
final class ResizePlannerTests: XCTestCase {
    private var tempDir: URL!
    private var planner: ResizePlanner!

    override func setUp() {
        super.setUp()
        planner = ResizePlanner()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ResizePlannerTests-\(UUID().uuidString)", isDirectory: true)
        tempDir = dir
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // ===== fixture harness（本任务新建，Task 2 复用）=====

    private enum FixtureFormat { case png, jpeg, heic }

    /// 合成渐变图（CGContext + CGGradient，确定性像素，无外部素材）。
    /// 不透明位图（noneSkipLast）——HEIF 编码器对「不透明图带 alpha 通道」会告警。
    private func makeGradient(width: Int, height: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let gradient = CGGradient(colorsSpace: cs,
                                  colors: [CGColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1),
                                           CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)] as CFArray,
                                  locations: nil)!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0),
                               end: CGPoint(x: CGFloat(width), y: 0), options: [])
        return ctx.makeImage()!
    }

    /// 生成 fixture 图片文件（默认临时目录，contentsOf 指定子目录）。
    /// frames > 1 → 多帧 GIF（format 忽略）；orientation 经 CGImageDestination
    /// properties 写入（builder check 2026-12-18 实证：JPEG/HEIC 读回
    /// Orientation=N 且像素保持 raw——见 task-1-report.md）。
    @discardableResult
    private func makeImage(width: Int, height: Int,
                           format: FixtureFormat = .png,
                           orientation: Int? = nil,
                           frames: Int = 1,
                           contentsOf dir: URL? = nil) -> URL {
        let targetDir: URL = dir ?? tempDir
        let frameCount = max(frames, 1)
        let uti: CFString
        let ext: String
        if frameCount > 1 {
            uti = UTType.gif.identifier as CFString
            ext = "gif"
        } else {
            switch format {
            case .png:  uti = UTType.png.identifier as CFString;  ext = "png"
            case .jpeg: uti = UTType.jpeg.identifier as CFString; ext = "jpg"
            case .heic: uti = UTType.heic.identifier as CFString; ext = "heic"
            }
        }
        let url = targetDir.appendingPathComponent("fixture-\(UUID().uuidString).\(ext)")
        let image = makeGradient(width: width, height: height)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, uti, frameCount, nil)!
        for _ in 0..<frameCount {
            if frameCount == 1, let orientation {
                CGImageDestinationAddImage(dest, image,
                                           [kCGImagePropertyOrientation: orientation] as CFDictionary)
            } else {
                CGImageDestinationAddImage(dest, image, nil)
            }
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest), "fixture finalize failed: \(url.path)")
        return url
    }

    /// 在指定目录建普通文件（非图片 fixture 用）
    @discardableResult
    private func makeFile(_ name: String, contents: String = "") -> URL {
        let url = tempDir.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data(contents.utf8)),
                      "fixture creation failed: \(url.path)")
        return url
    }

    /// 读回 fixture 的 Orientation 属性（fixture 自检：写入未生效时测试即红，
    /// 防止 orientation 测试因 fixture 静默降级而假绿）
    private func fixtureOrientation(_ url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        return props[kCGImagePropertyOrientation] as? Int
    }

    // ===== plan 测试（14 条）=====

    // 1. 横向大图 fit-inside：4000×3000 → medium 1280×720 → scale 0.24 → 960×720
    func test_preset_fit_landscape() {
        let file = makeImage(width: 4000, height: 3000, format: .jpeg)
        let items = planner.plan(files: [file], spec: ResizeSpec(target: .preset(.medium)))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(items.first?.sourceSize?.width, 4000)
        XCTAssertEqual(items.first?.sourceSize?.height, 3000)
        XCTAssertEqual(items.first?.targetSize?.width, 960)
        XCTAssertEqual(items.first?.targetSize?.height, 720)
    }

    // 2. 纵向大图 fit-inside：3000×4000 → medium → scale 0.18 → 540×720
    func test_preset_fit_portrait() {
        let file = makeImage(width: 3000, height: 4000, format: .jpeg)
        let items = planner.plan(files: [file], spec: ResizeSpec(target: .preset(.medium)))
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(items.first?.targetSize?.width, 540)
        XCTAssertEqual(items.first?.targetSize?.height, 720)
    }

    // 3. 自定义框 fit-inside：2000×1000 → custom 500×500 → scale 0.25 → 500×250
    func test_custom_box_fit() {
        let file = makeImage(width: 2000, height: 1000, format: .jpeg)
        let items = planner.plan(files: [file],
                                 spec: ResizeSpec(target: .custom(width: 500, height: 500)))
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(items.first?.targetSize?.width, 500)
        XCTAssertEqual(items.first?.targetSize?.height, 250)
    }

    // 4. 两边均 ≤ 框 → noChange（绝不放大，P3），不产 targetSize
    func test_already_fits_is_nochange() {
        let file = makeImage(width: 800, height: 400, format: .jpeg)
        let items = planner.plan(files: [file], spec: ResizeSpec(target: .preset(.small)))
        XCTAssertEqual(items.first?.status, .noChange)
        XCTAssertEqual(items.first?.sourceSize?.width, 800)
        XCTAssertEqual(items.first?.sourceSize?.height, 400)
        XCTAssertNil(items.first?.targetSize)
    }

    // 5. scale == 1.0 边界（854×480 == small 框）→ noChange（P3：≥ 1.0 即不放大）
    func test_exact_box_size_is_nochange() {
        let file = makeImage(width: 854, height: 480, format: .jpeg)
        let items = planner.plan(files: [file], spec: ResizeSpec(target: .preset(.small)))
        XCTAssertEqual(items.first?.status, .noChange)
        XCTAssertNil(items.first?.targetSize)
    }

    // 6. EXIF 方向：raw 4000×3000 + orientation 6 → 有效尺寸 3000×4000（P6）
    //    → medium scale 0.18 → 540×720。fixture 自检 Orientation == 6。
    func test_orientation_swap_effective_dimensions() {
        let file = makeImage(width: 4000, height: 3000, format: .jpeg, orientation: 6)
        XCTAssertEqual(fixtureOrientation(file), 6, "orientation fixture write failed")
        let items = planner.plan(files: [file], spec: ResizeSpec(target: .preset(.medium)))
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(items.first?.sourceSize?.width, 3000)   // 有效（旋转后）尺寸
        XCTAssertEqual(items.first?.sourceSize?.height, 4000)
        XCTAssertEqual(items.first?.targetSize?.width, 540)
        XCTAssertEqual(items.first?.targetSize?.height, 720)
    }

    // 7. 动图（2 帧 GIF）→ unsupported（P4），不产 targetSize/sourceSize
    func test_animated_is_unsupported() {
        let file = makeImage(width: 800, height: 600, frames: 2)
        // fixture 自检：帧数 == 2
        let source = CGImageSourceCreateWithURL(file as CFURL, nil)
        XCTAssertEqual(source.map { CGImageSourceGetCount($0) }, 2, "animated fixture failed")
        let items = planner.plan(files: [file], spec: ResizeSpec())
        XCTAssertEqual(items.first?.status, .unsupported)
        XCTAssertNil(items.first?.targetSize)
        XCTAssertNil(items.first?.sourceSize)
    }

    // 8. 垃圾字节文件（.jpg 扩展名）→ invalid；outputURL 仍按 P5 统一计算
    func test_corrupt_file_is_invalid() {
        let file = makeFile("corrupt.jpg", contents: "this is definitely not a jpeg")
        let items = planner.plan(files: [file], spec: ResizeSpec())
        XCTAssertEqual(items.first?.status, .invalid)
        XCTAssertNil(items.first?.sourceSize)
        XCTAssertNil(items.first?.targetSize)
        XCTAssertEqual(items.first?.outputURL,
                       tempDir.appendingPathComponent("corrupt-resized.jpg"))
    }

    // 9. 退化目标：1×5000 → medium → floor(1×0.144)=0 → invalid（P2）
    func test_degenerate_target_is_invalid() {
        let file = makeImage(width: 1, height: 5000, format: .png)
        let items = planner.plan(files: [file], spec: ResizeSpec(target: .preset(.medium)))
        XCTAssertEqual(items.first?.status, .invalid)
        XCTAssertNil(items.first?.targetSize)
    }

    // 10. 输出已存在于磁盘 → conflict（P5 后缀保证源 ≠ 目标，无需同文件排除）
    func test_conflict_output_exists_on_disk() {
        let file = makeImage(width: 4000, height: 3000, format: .jpeg)
        let stem = file.deletingPathExtension().lastPathComponent
        let output = file.deletingLastPathComponent()
            .appendingPathComponent("\(stem)-resized.jpg")
        XCTAssertTrue(FileManager.default.createFile(atPath: output.path, contents: Data()))
        let items = planner.plan(files: [file], spec: ResizeSpec(target: .preset(.medium)))
        XCTAssertEqual(items.first?.status, .conflict)
        XCTAssertEqual(items.first?.outputURL, output)
    }

    // 11. 输出命名按格式（P5）：keepOriginal 大小写原样；jpeg → .jpg；png → .png；
    //     目录 = 源目录
    func test_output_naming_per_format() {
        // HEIC 源，改名 photo.HEIC（大写扩展名）
        let heic = makeImage(width: 2000, height: 1500, format: .heic)
        let photoHEIC = tempDir.appendingPathComponent("photo.HEIC")
        try! FileManager.default.moveItem(at: heic, to: photoHEIC)

        let keep = planner.plan(files: [photoHEIC], spec: ResizeSpec())
        XCTAssertEqual(keep.first?.outputURL, tempDir.appendingPathComponent("photo-resized.HEIC"))
        XCTAssertEqual(keep.first?.outputURL.deletingLastPathComponent(), tempDir)  // 源目录

        // 同一 HEIC 源 + jpeg 格式 → 扩展名由 spec 决定（.jpg，非 .heic）
        let asJpeg = planner.plan(files: [photoHEIC], spec: ResizeSpec(format: .jpeg))
        XCTAssertEqual(asJpeg.first?.outputURL, tempDir.appendingPathComponent("photo-resized.jpg"))

        // PNG 源 + png 格式 → .png
        let png = makeImage(width: 2000, height: 1500, format: .png)
        let picPNG = tempDir.appendingPathComponent("pic.png")
        try! FileManager.default.moveItem(at: png, to: picPNG)
        let asPng = planner.plan(files: [picPNG], spec: ResizeSpec(format: .png))
        XCTAssertEqual(asPng.first?.outputURL, tempDir.appendingPathComponent("pic-resized.png"))
    }

    // 12. 优先级（P7）：400×300 多帧 GIF → small（854×480 本可 noChange）→ unsupported
    func test_priority_unsupported_over_nochange() {
        let file = makeImage(width: 400, height: 300, frames: 2)
        let items = planner.plan(files: [file], spec: ResizeSpec(target: .preset(.small)))
        XCTAssertEqual(items.first?.status, .unsupported)
    }

    // 13. 非图片文件（.txt）→ invalid（源不可读）
    func test_nonimage_file_is_invalid() {
        let file = makeFile("notes.txt", contents: "hello")
        let items = planner.plan(files: [file], spec: ResizeSpec())
        XCTAssertEqual(items.first?.status, .invalid)
        XCTAssertNil(items.first?.sourceSize)
        XCTAssertEqual(items.first?.outputURL,
                       tempDir.appendingPathComponent("notes-resized.txt"))
    }

    // 14. floor 钉死（P20）：2001×1000 → medium → 1280×639（round 会得 640）
    func test_floor_rounding() {
        let file = makeImage(width: 2001, height: 1000, format: .png)
        let items = planner.plan(files: [file], spec: ResizeSpec(target: .preset(.medium)))
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(items.first?.targetSize?.width, 1280)
        XCTAssertEqual(items.first?.targetSize?.height, 639)
    }
}