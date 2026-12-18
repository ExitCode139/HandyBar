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

    // ===== apply/undo 读回 helper（Task 2 新建）=====

    /// 读回图片像素尺寸（apply 输出断言用）
    private func pixelSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, w > 0,
              let h = props[kCGImagePropertyPixelHeight] as? Int, h > 0 else {
            return nil
        }
        return CGSize(width: w, height: h)
    }

    /// 读回文件类型标识（CGImageSourceGetType）
    private func imageType(of url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceGetType(source) as String?
    }

    /// 输出是否可解码（像素可读断言用）
    private func canDecode(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    /// 磁盘文件大小（字节）；读取失败返回 0
    private func fileSize(of url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    // ===== apply/undo 测试（9 条，Task 2）=====

    // 15. 12MP 大图子采样路径（Review Focus 4）：4000×3000 JPEG → medium → apply →
    //     输出存在 + 像素尺寸 960×720（读回）+ batch.outputs == [ready 项 outputURL]
    func test_apply_large_image_success() {
        let file = makeImage(width: 4000, height: 3000, format: .jpeg)
        let spec = ResizeSpec(target: .preset(.medium))
        let items = planner.plan(files: [file], spec: spec)
        XCTAssertEqual(items.first?.status, .ready)

        let (results, batch) = planner.apply(items, spec: spec)
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results.first?.succeeded == true)
        XCTAssertNil(results.first?.failureReason)
        guard let output = batch.outputs.first else { return XCTFail("no successful output") }
        XCTAssertEqual(output, items[0].outputURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(pixelSize(of: output), CGSize(width: 960, height: 720))
    }

    // 16. 格式转换（Review Focus 5）：JPEG 源 → jpeg spec → 输出类型 == jpeg；
    //     JPEG 源 → png spec → 输出 png + 可解码 + 尺寸正确（png 绝不设质量键路径）
    func test_apply_converts_format_and_png_is_lossless() {
        let jpeg = makeImage(width: 2000, height: 1500, format: .jpeg)

        // jpeg spec → 输出类型 jpeg
        let jpegSpec = ResizeSpec(target: .preset(.medium), format: .jpeg)
        let (resJ, batchJ) = planner.apply(planner.plan(files: [jpeg], spec: jpegSpec), spec: jpegSpec)
        XCTAssertTrue(resJ.first?.succeeded == true)
        guard let jpegOut = batchJ.outputs.first else { return XCTFail("jpeg output missing") }
        XCTAssertEqual(imageType(of: jpegOut), UTType.jpeg.identifier)

        // png spec → 输出 png（与 jpeg 输出异名，无冲突）；像素可读 + 尺寸正确
        let pngSpec = ResizeSpec(target: .preset(.medium), format: .png)
        let (resP, batchP) = planner.apply(planner.plan(files: [jpeg], spec: pngSpec), spec: pngSpec)
        XCTAssertTrue(resP.first?.succeeded == true)
        guard let pngOut = batchP.outputs.first else { return XCTFail("png output missing") }
        XCTAssertEqual(imageType(of: pngOut), UTType.png.identifier)
        XCTAssertEqual(pixelSize(of: pngOut), CGSize(width: 960, height: 720))
        XCTAssertTrue(canDecode(pngOut), "png output not decodable")
    }

    // 17. 方向烘入（D5/WithTransform，Review Focus 1）：orientation 6 fixture
    //     （raw 4000×3000）→ medium → 输出 540×720（有效尺寸目标，证明烘入 + 精确
    //     绘制）+ 输出 orientation 属性缺失或 == 1
    func test_apply_bakes_orientation() {
        let file = makeImage(width: 4000, height: 3000, format: .jpeg, orientation: 6)
        XCTAssertEqual(fixtureOrientation(file), 6, "orientation fixture write failed")
        let spec = ResizeSpec(target: .preset(.medium))
        let items = planner.plan(files: [file], spec: spec)
        XCTAssertEqual(items.first?.targetSize, CGSize(width: 540, height: 720))

        let (results, batch) = planner.apply(items, spec: spec)
        XCTAssertTrue(results.first?.succeeded == true)
        guard let output = batch.outputs.first else { return XCTFail("no successful output") }
        XCTAssertEqual(pixelSize(of: output), CGSize(width: 540, height: 720))
        let orientation = fixtureOrientation(output)
        XCTAssertTrue(orientation == nil || orientation == 1,
                      "output should carry no orientation (or 1), got \(String(describing: orientation))")
    }

    // 18. 质量方向性：同一合成渐变（makeGradient 确定性 → 两份字节同内容源）→
    //     jpegQuality 0.2 vs 0.95 → size(0.2) < size(0.95)；若实测不稳定降级为
    //     可读性断言（controller 授权，§9）
    func test_apply_quality_directional() {
        let low = makeImage(width: 2000, height: 1500, format: .jpeg)
        let high = makeImage(width: 2000, height: 1500, format: .jpeg)
        let specLow = ResizeSpec(target: .preset(.medium), format: .jpeg, jpegQuality: 0.2)
        let specHigh = ResizeSpec(target: .preset(.medium), format: .jpeg, jpegQuality: 0.95)

        let (_, batchLow) = planner.apply(planner.plan(files: [low], spec: specLow), spec: specLow)
        let (_, batchHigh) = planner.apply(planner.plan(files: [high], spec: specHigh), spec: specHigh)
        guard let lowOut = batchLow.outputs.first, let highOut = batchHigh.outputs.first else {
            return XCTFail("outputs missing")
        }
        let sizeLow = fileSize(of: lowOut)
        let sizeHigh = fileSize(of: highOut)
        XCTAssertGreaterThan(sizeHigh, 0, "high-quality output empty")
        XCTAssertLessThan(sizeLow, sizeHigh, "quality 0.2 output should be smaller than 0.95")
    }

    // 19. 部分失败不阻塞整批（A1，沿 PowerRename T2 #16 模式）：两个 .ready 项，
    //     其一 outputURL 预建成目录 → destination 创建失败 → 该项 failed +
    //     failureReason 非 nil，其余成功
    func test_apply_partial_failure_does_not_block() {
        let f1 = makeImage(width: 1000, height: 800, format: .jpeg)
        let f2 = makeImage(width: 1000, height: 800, format: .jpeg)
        let spec = ResizeSpec(target: .custom(width: 500, height: 500))
        let items = planner.plan(files: [f1, f2], spec: spec)
        XCTAssertEqual(items.map(\.status), [.ready, .ready])
        // plan 之后把第二项 outputURL 预建成目录 → apply 时落盘如实失败
        try! FileManager.default.createDirectory(at: items[1].outputURL, withIntermediateDirectories: false)

        let (results, batch) = planner.apply(items, spec: spec)
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results[0].succeeded)
        XCTAssertNil(results[0].failureReason)
        XCTAssertFalse(results[1].succeeded)
        XCTAssertNotNil(results[1].failureReason)
        XCTAssertEqual(batch.outputs, [items[0].outputURL])
    }

    // 20. 只动 .ready（P9）：混入 noChange/unsupported/conflict/invalid →
    //     仅 ready 执行，非 ready 输出不在磁盘生成
    func test_apply_ignores_non_ready_items() {
        let ready = makeImage(width: 4000, height: 3000, format: .jpeg)
        let noChange = makeImage(width: 100, height: 100, format: .jpeg)
        let animated = makeImage(width: 800, height: 600, frames: 2)
        let corrupt = makeFile("corrupt.jpg", contents: "this is definitely not a jpeg")
        let conflictSrc = makeImage(width: 4000, height: 3000, format: .jpeg)
        // 预建 conflict 项输出为空文件 → conflict（P5）
        let conflictOutput = conflictSrc.deletingLastPathComponent()
            .appendingPathComponent("\(conflictSrc.deletingPathExtension().lastPathComponent)-resized.jpg")
        XCTAssertTrue(FileManager.default.createFile(atPath: conflictOutput.path, contents: Data()))

        let spec = ResizeSpec(target: .preset(.medium))
        let items = planner.plan(files: [ready, noChange, animated, corrupt, conflictSrc], spec: spec)
        XCTAssertEqual(items.map(\.status), [.ready, .noChange, .unsupported, .invalid, .conflict])

        let (results, batch) = planner.apply(items, spec: spec)
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results.first?.succeeded == true)
        XCTAssertEqual(batch.outputs.count, 1)
        // 非 ready 项输出不在磁盘生成（noChange/unsupported/invalid）
        for index in 1...3 {
            XCTAssertFalse(FileManager.default.fileExists(atPath: items[index].outputURL.path),
                           "non-ready output should not exist: \(items[index].outputURL.lastPathComponent)")
        }
        // conflict 项输出 = 预建空文件 → apply 不得触碰（仍存在且 0 字节，不覆盖不删除）
        XCTAssertTrue(FileManager.default.fileExists(atPath: items[4].outputURL.path),
                      "conflict output must remain on disk")
        XCTAssertEqual(fileSize(of: items[4].outputURL), 0,
                       "conflict output must remain untouched")
    }

    // 21. undo 删除生成文件 + 源文件完好（fileExists 断言——与 rename undo 的本质区别）
    func test_undo_deletes_outputs() {
        let f1 = makeImage(width: 4000, height: 3000, format: .jpeg)
        let f2 = makeImage(width: 2000, height: 1500, format: .jpeg)
        let spec = ResizeSpec(target: .preset(.medium))
        let items = planner.plan(files: [f1, f2], spec: spec)
        XCTAssertEqual(items.map(\.status), [.ready, .ready])
        let (_, batch) = planner.apply(items, spec: spec)
        XCTAssertEqual(batch.outputs.count, 2)

        let outcomes = planner.undo(batch)
        XCTAssertEqual(outcomes.count, 2)
        XCTAssertTrue(outcomes.allSatisfy { $0.succeeded })
        for output in batch.outputs {
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path),
                           "output should be deleted: \(output.lastPathComponent)")
        }
        // 源文件完好（P11：apply 后 files 不变）
        XCTAssertTrue(FileManager.default.fileExists(atPath: f1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: f2.path))
    }

    // 22. undo 对缺失输出如实报告（A1）：apply 2 项 → 磁盘删 1 个输出 → undo →
    //     该项 failed（not found 如实）、另一项删除成功；逆序（P10）：
    //     outcomes 顺序 = batch 逆序
    func test_undo_missing_output_skipped() {
        let f1 = makeImage(width: 4000, height: 3000, format: .jpeg)
        let f2 = makeImage(width: 2000, height: 1500, format: .jpeg)
        let spec = ResizeSpec(target: .preset(.medium))
        let items = planner.plan(files: [f1, f2], spec: spec)
        let (_, batch) = planner.apply(items, spec: spec)
        XCTAssertEqual(batch.outputs.count, 2)
        // 磁盘删第一个输出
        XCTAssertNoThrow(try FileManager.default.removeItem(at: batch.outputs[0]))

        let outcomes = planner.undo(batch)
        XCTAssertEqual(outcomes.count, 2)
        // 逆序：outcomes[0] ↔ outputs[1]（删除成功）、outcomes[1] ↔ outputs[0]（缺失 → failed）
        XCTAssertTrue(outcomes[0].succeeded)
        XCTAssertNil(outcomes[0].failureReason)
        XCTAssertFalse(outcomes[1].succeeded)
        XCTAssertNotNil(outcomes[1].failureReason)
        XCTAssertFalse(FileManager.default.fileExists(atPath: batch.outputs[1].path))
    }

    // 23. 空批次幂等（P10）：无 ready 项 → 空 batch → undo → []
    func test_undo_empty_batch_is_noop() {
        let small = makeImage(width: 100, height: 100, format: .jpeg)
        let spec = ResizeSpec(target: .preset(.small))
        let items = planner.plan(files: [small], spec: spec)
        XCTAssertEqual(items.first?.status, .noChange)
        let (_, batch) = planner.apply(items, spec: spec)
        XCTAssertTrue(batch.isEmpty)
        let outcomes = planner.undo(batch)
        XCTAssertTrue(outcomes.isEmpty)
    }
}