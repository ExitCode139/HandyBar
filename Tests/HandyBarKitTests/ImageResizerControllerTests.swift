import XCTest
import HandyBarKit
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// ImageResizerController 状态机测试（T3 brief，10 条）：
/// addFiles 目录过滤（顶层常规文件/不递归/.app 忽略）/ 去重（P2 先例）/ items 随
/// spec 重算（P12 计算属性）/ applyReady files 不变 + 重算全 conflict（P11，Review
/// Focus 3）/ summary 计数诚实（Review Focus 2）/ undo 删生成文件 + 槽作废（P10）/
/// 二次 apply 替换撤销槽（P10）/ removeFiles 剔行清 summary（P15）/ 无 ready no-op。
/// 全部 fixture 用临时目录（setUp 建、tearDown 删）程序化生成，不碰真实文件系统；
/// 控制器用真实 ImageResizerController + 真实 ResizePlanner（沿
/// PowerRenameControllerTests 先例——不 mock）。
///
/// fixture harness：T1 makeImage 系是 ResizePlannerTests 的实例方法，跨测试类
/// 不可共享（裁决⑨备选路径）→ 本文件内最小复刻（渐变合成 + 确定性像素，
/// orientation/heic 变体未用未复刻）。
@MainActor
final class ImageResizerControllerTests: XCTestCase {
    private var tempDir: URL!
    private var controller: ImageResizerController!

    override func setUp() {
        super.setUp()
        controller = ImageResizerController(planner: ResizePlanner())
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImageResizerControllerTests-\(UUID().uuidString)", isDirectory: true)
        tempDir = dir
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // ===== fixture harness（T1 最小复刻，见类头注）=====

    private enum FixtureFormat { case png, jpeg }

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
    /// frames > 1 → 多帧 GIF（format 忽略）。
    @discardableResult
    private func makeImage(width: Int, height: Int,
                           format: FixtureFormat = .png,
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
            }
        }
        let url = targetDir.appendingPathComponent("fixture-\(UUID().uuidString).\(ext)")
        let image = makeGradient(width: width, height: height)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, uti, frameCount, nil)!
        for _ in 0..<frameCount {
            CGImageDestinationAddImage(dest, image, nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest), "fixture finalize failed: \(url.path)")
        return url
    }

    /// 在（临时目录或指定子目录）建普通文件（非图片/去重用 fixture）
    @discardableResult
    private func makeFile(_ name: String, in dir: URL? = nil) -> URL {
        let url = (dir ?? tempDir).appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data()),
                      "fixture creation failed: \(url.path)")
        return url
    }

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

    // ===== 测试（10 条）=====

    // 1. 目录入口过滤（沿 PowerRename P4 先例）：目录 → 仅顶层常规文件入列（不
    //    递归）；.app 包目录忽略。fixture：folder/{img1, img2, sub/img3,
    //    Fake.app/dummy}；addFiles 同时传入 folder 与 Fake.app → 只有 img1/img2 入列
    func test_addfiles_filters_directories_to_toplevel_regular_files() {
        let dir = tempDir.appendingPathComponent("folder", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let img1 = makeImage(width: 100, height: 100, format: .jpeg, contentsOf: dir)
        let img2 = makeImage(width: 200, height: 150, format: .jpeg, contentsOf: dir)
        let sub = dir.appendingPathComponent("sub", isDirectory: true)
        try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        _ = makeImage(width: 100, height: 100, format: .jpeg, contentsOf: sub)  // 若递归会入列——断言排除
        let fakeApp = dir.appendingPathComponent("Fake.app", isDirectory: true)
        try! FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        _ = makeFile("dummy.txt", in: fakeApp)

        controller.addFiles([dir, fakeApp])     // fakeApp 直接传入 → 包目录忽略

        XCTAssertEqual(Set(controller.files), Set([img1.standardizedFileURL, img2.standardizedFileURL]))
        XCTAssertFalse(controller.files.contains(sub))
        XCTAssertFalse(controller.files.contains(fakeApp))
        XCTAssertFalse(controller.files.contains(dir))
    }

    // 2. 去重（沿 PowerRename P2 先例）：同文件两次 → 单条；不同目录同 basename
    //    → 两条；跨调用去重
    func test_addfiles_dedupes() {
        let a = makeFile("a.jpg")
        controller.addFiles([a, a])
        XCTAssertEqual(controller.files, [a.standardizedFileURL])

        let dir2 = tempDir.appendingPathComponent("dir2", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        let a2 = makeFile("a.jpg", in: dir2)    // 不同路径同 basename
        controller.addFiles([a2])
        XCTAssertEqual(controller.files.count, 2)

        controller.addFiles([a])                // 已在列 → 不再入列
        XCTAssertEqual(controller.files.count, 2)
    }

    // 3. items 随 spec 重算（P12 计算属性）：加 4000×3000 图 + 默认 spec（P24
    //    medium）→ items[0] ready + targetSize 960×720
    func test_items_derive_from_spec() {
        let a = makeImage(width: 4000, height: 3000, format: .jpeg)
        controller.addFiles([a])
        let items = controller.items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.sourceURL, a.standardizedFileURL)
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(items.first?.sourceSize, CGSize(width: 4000, height: 3000))
        XCTAssertEqual(items.first?.targetSize, CGSize(width: 960, height: 720))
    }

    // 4. applyReady 后 files 不变 + 重算全 conflict（P11，Review Focus 3）：
    //    磁盘输出存在（像素 960×720 读回）；files 不变；items 重算 → conflict；
    //    summary 1/0/0；canUndo true
    func test_applyready_keeps_files_and_marks_conflict_on_replan() {
        let a = makeImage(width: 4000, height: 3000, format: .jpeg)
        controller.addFiles([a])
        controller.applyReady()

        // 磁盘：输出存在且像素尺寸正确（P5 命名 keepOriginal → .jpg）
        let output = a.deletingLastPathComponent()
            .appendingPathComponent("\(a.deletingPathExtension().lastPathComponent)-resized.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(pixelSize(of: output), CGSize(width: 960, height: 720))
        // files 不变（P11：源完好，与 PowerRename 的本质区别）
        XCTAssertEqual(controller.files, [a.standardizedFileURL])
        // items 重算 → 输出已存在 → 全 conflict（诚实行为，设计 D4）
        XCTAssertEqual(controller.items.map(\.status), [.conflict])
        // summary 计数 + 撤销槽
        XCTAssertEqual(controller.summary?.resized, 1)
        XCTAssertEqual(controller.summary?.skipped, 0)
        XCTAssertEqual(controller.summary?.failed, 0)
        XCTAssertTrue(controller.canUndo)
    }

    // 5. summary skipped 计数（Review Focus 2）：混入 noChange + unsupported +
    //    conflict + 1 ready → apply → resized=1 skipped=3 failed=0
    func test_applyready_counts_skipped() {
        let ready = makeImage(width: 4000, height: 3000, format: .jpeg)
        let noChange = makeImage(width: 100, height: 100, format: .jpeg)      // < medium 框 → noChange
        let animated = makeImage(width: 800, height: 600, frames: 2)          // 多帧 GIF → unsupported
        let conflictSrc = makeImage(width: 4000, height: 3000, format: .jpeg)
        // 预建 conflict 项输出（P5 命名）→ conflict
        let conflictOutput = conflictSrc.deletingLastPathComponent()
            .appendingPathComponent("\(conflictSrc.deletingPathExtension().lastPathComponent)-resized.jpg")
        XCTAssertTrue(FileManager.default.createFile(atPath: conflictOutput.path, contents: Data()))

        controller.addFiles([ready, noChange, animated, conflictSrc])
        XCTAssertEqual(controller.items.map(\.status), [.ready, .noChange, .unsupported, .conflict])
        controller.applyReady()

        XCTAssertEqual(controller.summary?.resized, 1)
        XCTAssertEqual(controller.summary?.skipped, 3)
        XCTAssertEqual(controller.summary?.failed, 0)
        // files 不变（P11）；磁盘：仅 ready 项生成输出；conflict 输出保持预建空文件
        XCTAssertEqual(controller.files.count, 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ready
            .deletingLastPathComponent()
            .appendingPathComponent("\(ready.deletingPathExtension().lastPathComponent)-resized.jpg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: noChange
            .deletingLastPathComponent()
            .appendingPathComponent("\(noChange.deletingPathExtension().lastPathComponent)-resized.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: conflictOutput.path))
        XCTAssertEqual((try? FileManager.default.attributesOfItem(atPath: conflictOutput.path)[.size] as? Int) ?? -1, 0,
                       "conflict output must remain untouched")
    }

    // 6. undo 删生成文件 + 槽作废（P10）：undo 后输出消失；files 不变（源完好）；
    //    canUndo false；再调 undoLastBatch no-op
    func test_undo_deletes_and_consumes_slot() {
        let a = makeImage(width: 4000, height: 3000, format: .jpeg)
        controller.addFiles([a])
        controller.applyReady()
        XCTAssertTrue(controller.canUndo)

        controller.undoLastBatch()
        let output = a.deletingLastPathComponent()
            .appendingPathComponent("\(a.deletingPathExtension().lastPathComponent)-resized.jpg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path),
                       "output should be deleted: \(output.lastPathComponent)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path), "source must remain")
        XCTAssertEqual(controller.files, [a.standardizedFileURL])             // files 不变
        XCTAssertFalse(controller.canUndo)
        XCTAssertEqual(controller.summary?.resized, 1)                        // 删除成功数
        XCTAssertEqual(controller.summary?.skipped, 0)
        XCTAssertEqual(controller.summary?.failed, 0)

        // 再调 no-op：summary/files/canUndo 均不变
        let summaryResized = controller.summary?.resized
        let summaryFailed = controller.summary?.failed
        controller.undoLastBatch()
        XCTAssertEqual(controller.summary?.resized, summaryResized)
        XCTAssertEqual(controller.summary?.failed, summaryFailed)
        XCTAssertFalse(controller.canUndo)
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
    }

    // 7. 二次 apply 替换撤销槽（P10）：apply 文件 A → removeFiles → addFiles 文件 B
    //    → apply → 只能撤销 B，A 不可撤销。注：同文件二次 apply 会 conflict
    //    （P11），故用不同文件构造第二批
    func test_second_apply_replaces_undo_slot() {
        let fileA = makeImage(width: 4000, height: 3000, format: .jpeg)
        controller.addFiles([fileA])
        controller.applyReady()                     // 批次 A：A-resized.jpg 生成
        XCTAssertTrue(controller.canUndo)
        let outputA = fileA.deletingLastPathComponent()
            .appendingPathComponent("\(fileA.deletingPathExtension().lastPathComponent)-resized.jpg")

        controller.removeFiles(at: IndexSet(integer: 0))
        XCTAssertEqual(controller.files, [])

        let fileB = makeImage(width: 2000, height: 1500, format: .jpeg)
        controller.addFiles([fileB])
        controller.applyReady()                     // 批次 B：替换槽
        XCTAssertTrue(controller.canUndo)
        let outputB = fileB.deletingLastPathComponent()
            .appendingPathComponent("\(fileB.deletingPathExtension().lastPathComponent)-resized.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputB.path))

        controller.undoLastBatch()                 // 只撤销 B
        XCTAssertFalse(controller.canUndo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputB.path),
                       "batch B output must be deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputA.path),
                       "batch A output stays (slot replaced, not undoable)")
        XCTAssertEqual(controller.files, [fileB.standardizedFileURL])         // undo 不动 files
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileB.path))
    }

    // 8. removeFiles（P15）：按索引剔行；summary 置 nil（陈旧）；items 自动重算
    func test_removefiles_drops_row_and_clears_summary() {
        let a = makeImage(width: 4000, height: 3000, format: .jpeg)
        let b = makeImage(width: 2000, height: 1500, format: .jpeg)
        controller.addFiles([a, b])
        controller.applyReady()
        XCTAssertEqual(controller.summary?.resized, 2)
        XCTAssertNotNil(controller.summary)

        controller.removeFiles(at: IndexSet(integer: 0))
        XCTAssertEqual(controller.files, [b.standardizedFileURL])             // 剔的是第 0 行
        XCTAssertNil(controller.summary)                                     // 陈旧 summary 清除
        XCTAssertEqual(controller.items.count, 1)                            // items 自动重算
        XCTAssertEqual(controller.items.first?.sourceURL, b.standardizedFileURL)
    }

    // 9. 无 ready 项 no-op（防御性）：全 noChange → applyReady → summary nil、
    //    磁盘零变化、canUndo false
    func test_applyready_without_ready_is_noop() {
        let small = makeImage(width: 100, height: 100, format: .jpeg)        // < medium 框 → noChange
        controller.addFiles([small])
        XCTAssertEqual(controller.items.map(\.status), [.noChange])
        controller.applyReady()

        XCTAssertNil(controller.summary)                // no-op 不写 summary
        XCTAssertFalse(controller.canUndo)
        XCTAssertEqual(controller.files, [small.standardizedFileURL])
        XCTAssertTrue(FileManager.default.fileExists(atPath: small.path))
        let phantomOutput = small.deletingLastPathComponent()
            .appendingPathComponent("\(small.deletingPathExtension().lastPathComponent)-resized.jpg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: phantomOutput.path),
                       "no output should be generated")
    }

    // 10. spec 变化触发 items 重算（P12）：medium → large → small，targetSize
    //     钉值断言（4000×3000：medium 960×720 / large 1440×1080 / small 640×480）
    func test_spec_change_recomputes_items() {
        let a = makeImage(width: 4000, height: 3000, format: .jpeg)
        controller.addFiles([a])

        // 默认 spec = medium（P24）
        XCTAssertEqual(controller.items.first?.targetSize, CGSize(width: 960, height: 720))

        controller.spec = ResizeSpec(target: .preset(.large))
        XCTAssertEqual(controller.items.first?.status, .ready)
        XCTAssertEqual(controller.items.first?.targetSize, CGSize(width: 1440, height: 1080))

        controller.spec = ResizeSpec(target: .preset(.small))
        XCTAssertEqual(controller.items.first?.status, .ready)
        XCTAssertEqual(controller.items.first?.targetSize, CGSize(width: 640, height: 480))
    }
}