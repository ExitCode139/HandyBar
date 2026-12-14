# HandyBar Phase 1 · 图片放大器 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

> **收口注记（2026-12-14）：** Task 1–10 全部 Steps 已勾选（逐任务通过评审；实施/评审记录在 `.superpowers/sdd/2026-12-13-handybar-phase1-upscaler/` ledger，本地 gitignored）。计划内部分历史表述已被 owner 裁决取代（fp32 + `.cpuAndGPU` 出厂配置、队列只承载 active work、基线以 `Fixtures/perf-baseline.json` 为权威等）——以两规格中的〔更新 2026-12-14〕后注与本文件各步〔实现/后记〕括注为准。

**Goal:** 把面板里的「图片放大」从占位变成真实可用的 AI 放大：RealESRGAN → Core ML 转换管线 + TileProcessor + BatchQueue + CoreMLEngine + 独立窗口 UI，收口于 parity/golden E2E 全绿 + 性能基线。

**Architecture:** 引擎逻辑全部在 `HandyBarKit`（可测类型），UI 只做绑定（主规格 §6.1）。转换管线是仓库内 Python 脚本（torch MPS 一次性转换 + parity oracle），模型产物走 GitHub Releases，git 只存脚本/小型 golden/哈希清单。UI 形态 = 独立窗口（owner 拍板），交互稿先行。

**Tech Stack:** Swift 5 / SwiftUI（MenuBarExtra + Window scene）/ Core ML（coremltools 转换的 RealESRGAN fp16/fp32）/ ImageIO + Core Image / XCTest / Python 3（torch + coremltools 仅转换机；numpy + pillow 仅 parity/CI）/ xcodegen / GitHub Actions macos arm64。

**Spec:** `docs/superpowers/specs/2026-12-13-handybar-phase1-upscaler-design.md`（上游：`docs/superpowers/specs/2026-12-12-handybar-design.md` §5.3/5.4/5.5/6/9）

## Global Constraints

- macOS 14.0+、arm64 only、Swift 5 语言模式、`CODE_SIGNING_ALLOWED=NO`（无签名本地开发）。
- 输出命名 `<原名>_handybar_<倍率>x_<模型ID>.<扩展名>`；冲突加 `-1`/`-2` 后缀（扩展名前）。
- 输入格式：PNG/JPEG/HEIC/TIFF/WebP（ImageIO 可解码即可）；无硬分辨率上限；>50MP（50,000,000 px）软警告。
- 输出格式 v1 仅 png/jpg（UI 选项）；WebP 只解码不编码。
- 模型：仅官方 BSD-3 权重自行转换——RealESRGAN_x4plus（fp16 ~33MB）+ anime_6B（~9MB）捆绑；realesr-general-x4v3（~2.4MB）按需下载。
- Parity：fp16 SSIM ≥ 0.98 / fp32 对照 PSNR ≥ 45dB；**fp16 先行，不达标按模型转 fp32；fp32 仍不达标 = 真 bug，停下排查，绝不调阈值**（owner 拍板）。
- 计算单元 `.cpuAndNeuralEngine` + 回退；parity 数值判定在 CPU 对照下。
- Tiling：tile 512、overlap/pad 16–32px、反射填充、线性混合（参数 builder 调优，seam 测试钉死行为）。
- 模型输入契约：feature `"tile"` `[1,3,512,512]` fp16 RGB → output `"output"` `[1,3,2048,2048]` fp16（4x 原生）；scale 2 = 4x 推理 + Lanczos 0.5 下采样；其他 scale 抛 `.unsupportedScale`。
- 取消：协作式 Task 取消，引擎在 tile 边界检查，取消后**不留半成品输出文件**。
- 队列：持久化 JSON 于 Application Support；重启后 `running` → `interrupted`，**不自动续跑**；单任务失败不阻塞队列；maxConcurrent 默认 1。
- 许可干净：零 Upscayl（AGPL）代码/资源；fixture/golden 全部自生成（现有 `Fixtures/gradient_64.png` 沿用）。
- 大文件不进 git：模型与完整尺寸 golden → GitHub Releases；仓库只存脚本、小型 golden（≤256×256）、哈希清单。
- CI 不安装/运行 torch；parity/E2E 用 ≤512×512 fixture；性能回归仅警告不阻塞。
- TDD：TileProcessor/BatchQueue/parity/golden 测试先行；UI 绑定层后行。
- 本地化 day-1：所有新 UI 文案 en + zh-Hans 进 String Catalog，`Scripts/check_localization.py` 守门。
- 交互稿先行：UI 代码（Task 9）前必须有 owner 批准的交互稿（Task 8）。
- Owner 交接点：GitHub Release 发布由 owner 执行（agent 不擅自用 owner GitHub 凭据）。
- 全程保持既有绿：KitTests 11 个、脚本单测 8 个、本地化 parity、`UpscaleEngine` 协议与 `MockUpscaleEngine` 既有行为不变。

## Review Focus

规格暗示、但没有任何任务测试会主动覆盖、最可能咬到真实用户的输入/失效模式（每条都已在对应任务的步骤里钉上测试）：

1. **拖入非图片/损坏文件**（如改名的 .txt、截断的 png）→ 明确的 `.unsupportedFormat` 失败，条目可见错误信息，队列继续跑其他条目（Task 3 队列失败隔离 + Task 6 引擎解码测试）。
2. **输出目录不存在/不可写** → `.writeFailed` 明确报错，不静默、不崩溃（Task 3）。
3. **队列持久化 JSON 损坏后重启** → 干净启动、队列重置、不崩溃循环（Task 3）。
4. **放大中途取消** → 不留半成品输出文件，条目状态 `cancelled`，队列继续（Task 3 + Task 6）。
5. **模型下载哈希不符/中断** → 报错可重试，缓存里不留半截模型（Task 4）。
6. **>50MP 大图** → 软警告但照常处理，不硬失败（Task 3 谓词测试 + Task 9 UI 展示）。

---

## File Structure

| 文件 | 职责 | 任务 |
|------|------|------|
| `Sources/HandyBarKit/Upscale/UpscaleEngine.swift` | 扩展 `UpscaleError`（+3 case） | 1 |
| `Sources/HandyBarKit/Upscale/OutputNaming.swift` | 冲突后缀硬化 | 1 |
| `Tests/HandyBarKitTests/OutputNamingTests.swift` | 冲突用例 | 1 |
| `Sources/HandyBarKit/Upscale/TileProcessor.swift` | tile 规划 + 反射 pad + 线性混合（纯几何/缓冲，无 ML） | 2 |
| `Tests/HandyBarKitTests/TileProcessorTests.swift` | 覆盖/pad/seam/恒等测试 | 2 |
| `Sources/HandyBarKit/Upscale/UpscaleLimits.swift` | >50MP 软警告谓词 | 3 |
| `Sources/HandyBarKit/Upscale/BatchQueue.swift` | 进度协议 + 队列状态机/持久化/取消/失败隔离 | 3 |
| `Tests/HandyBarKitTests/BatchQueueTests.swift` | 状态机/恢复/取消/隔离/警告测试（含 FakeEngine） | 3 |
| `Sources/HandyBarKit/Upscale/MockUpscaleEngine.swift` | 追加进度协议 conform（增量，不改既有行为） | 3 |
| `Sources/HandyBarKit/Upscale/ModelManager.swift` | Manifest 类型 + 捆绑定位 + 下载校验 | 4 |
| `Tests/HandyBarKitTests/ModelManagerTests.swift` | manifest 解析/定位/下载/哈希测试 | 4 |
| `Scripts/fetch_models.py` | 构建前置：Releases 拉模型 + SHA-256 校验 | 4 |
| `Scripts/parity_check.py` | PSNR/SSIM 比对 CLI（numpy+pillow） | 4 |
| `Tests/Scripts/test_fetch_models.py`、`test_parity_check.py` | 脚本单测 | 4 |
| `Scripts/convert_models.py` | torch MPS → coremltools 转换 + 参考输出 + manifest 生成 | 5 |
| `Fixtures/golden_x4plus_256.png`、`golden_anime_6B_256.png` | 小型 golden（torch 参考，256×256） | 5 |
| `Sources/HandyBar/Resources/ModelManifest.json` | 模型清单（哈希/体积/出处/许可） | 5 |
| `NOTICE` | RealESRGAN BSD-3 出处更新 | 5 |
| `Sources/HandyBarKit/Upscale/CoreMLEngine.swift` | 真实引擎（加载/predict/tiling/取消/进度/2x 下采样） | 6 |
| `Tests/HandyBarKitTests/Support/ImageMetrics.swift` | PSNR/SSIM Swift 实现（测试支撑） | 6 |
| `Tests/HandyBarKitTests/CoreMLEngineParityTests.swift` | 模型在场则跑 parity，否则 XCTSkip | 6 |
| `Tests/HandyBarKitTests/GoldenE2ETests.swift` | fixture → 完整管线 → golden 比对 + 批量/取消/恢复 | 6 |
| `Sources/HandyBarKit/Settings/SettingsStore.swift` | + 输出目录/默认模型/默认倍率 | 7 |
| `Tests/HandyBarKitTests/SettingsStoreTests.swift` | 新属性 round-trip/默认值 | 7 |
| `Sources/HandyBar/App/SettingsView.swift` | 设置区 UI | 7 |
| （交互稿产物，owner 批准记录） | 放大窗口交互稿 | 8 |
| `Sources/HandyBar/Upscaler/UpscalerController.swift` | 模型解析 + 队列桥接 + 警告聚合（薄） | 9 |
| `Sources/HandyBar/Upscaler/UpscalerWindow.swift` | 窗口 UI（拖入/列表/控制/进度/取消） | 9 |
| `Sources/HandyBar/App/HandyBarApp.swift` | + Window scene + 激活处理 | 9 |
| `Sources/HandyBar/App/HandyBarPanelView.swift` | 可用模块行点击 → 开窗口 | 9 |
| `Sources/HandyBar/Resources/ModelManifest.json` 消费 + `Resources/Models/`（gitignored） | 清单解码 + 捆绑验证 | 9 |
| `.github/workflows/ci.yml` | fetch 步骤 + parity/E2E job + nightly perf | 10 |
| `Fixtures/perf-baseline.json` | 性能基线（owner 机实测记录） | 10 |

---

### Task 1: OutputNaming 冲突硬化 + UpscaleError 扩展

**Files:**
- Modify: `Sources/HandyBarKit/Upscale/UpscaleEngine.swift`（`UpscaleError` enum）
- Modify: `Sources/HandyBarKit/Upscale/OutputNaming.swift`
- Test: `Tests/HandyBarKitTests/OutputNamingTests.swift`

**Interfaces:**
- Consumes: 无（起点任务）。
- Produces:
  - `UpscaleError` 新增：`case modelNotFound(String)`、`case writeFailed(URL)`、`case unsupportedScale(Int)`（既有 `.unsupportedFormat(URL)` 不变）。
  - `OutputNaming.outputURL(for:scale:modelID:targetFormat:)` 签名不变，改为冲突感知：目标已存在时追加 `-1`、`-2`…（扩展名之前）。

- [x] **Step 1: 写失败测试**——在 `OutputNamingTests` 追加：

```swift
func test_collision_appends_numeric_suffix() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("handybar-naming-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let input = dir.appendingPathComponent("photo.png")
    try Data().write(to: input)
    let target = dir.appendingPathComponent("photo_handybar_4x_x4plus.png")
    try Data().write(to: target) // 已存在 → 应得 -1 后缀
    let out = OutputNaming.outputURL(for: input, scale: 4, modelID: "x4plus", targetFormat: "png")
    XCTAssertEqual(out.lastPathComponent, "photo_handybar_4x_x4plus-1.png")
}
```

- [x] **Step 2: 跑测试确认失败**——`xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarKitTests/OutputNamingTests CODE_SIGNING_ALLOWED=NO`；Expected: FAIL（当前直接覆盖返回同名）。
- [x] **Step 3: 实现**——`outputURL` 内用 `FileManager.default.fileExists(atPath:)` 循环探测 `<name>-N.<ext>`（N 从 1 起）直到不存在；`UpscaleError` 加三个 case。
- [x] **Step 4: 跑测试确认通过**（含既有 2 个用例）。
- [x] **Step 5: Commit**——`git add Sources/HandyBarKit/Upscale/ Tests/HandyBarKitTests/OutputNamingTests.swift && git commit -m "feat: collision-safe output naming + extended UpscaleError cases"`。

---

### Task 2: TileProcessor（tiling 几何 + 混合）

**Files:**
- Create: `Sources/HandyBarKit/Upscale/TileProcessor.swift`
- Test: `Tests/HandyBarKitTests/TileProcessorTests.swift`

**Interfaces:**
- Consumes: 无（纯几何，不依赖 ML/引擎）。
- Produces（Task 6 依赖）:

```swift
public struct TileSpec: Sendable, Equatable {
    public let inputRect: CGRect   // 源图整数像素裁剪区（clamp 在图内）
    public let outputRect: CGRect  // 放大画布中的目标区（= inputRect.size × scale）
    public let padAmount: Int      // 每边反射 pad 像素数（0 = 无需 pad）
}
public enum TileProcessor {
    public static func plan(width: Int, height: Int, scale: Int,
                            tileSize: Int = 512, overlap: Int = 24) -> [TileSpec]
    /// source/输出均为连续 RGBA8 `Data`。render 收到 tile 的 pad 后源像素
    /// （尺寸 = (inputRect.size + 2×pad) × scale 的输入侧），返回该 pad 区
    /// 放大后的 RGBA8 像素；process 负责把各 tile 结果按线性权重混合进
    /// 整幅放大画布（width×scale × height×scale）。
    public static func process(source: Data, width: Int, height: Int, scale: Int,
                               tileSize: Int = 512, overlap: Int = 24,
                               render: (TileSpec, Data) throws -> Data) throws -> Data
}
```

- [x] **Step 1: 写失败测试**——`TileProcessorTests`（XCTest）至少覆盖：

```swift
func test_plan_covers_canvas_exactly_once_in_core_regions() // 1000×800 @512/24：核心outputRect 互不重叠，且核心并集 = 整幅画布
func test_plan_single_tile_for_small_image_with_padding()   // 64×64：1 个 tile，padAmount 覆盖边界
func test_border_tiles_reflection_pad()                     // 边界 tile 的 padAmount > 0 且 inputRect 不越界
func test_process_identity_render_round_trips()             // render = 对 pad 区做最近邻×scale：合并结果 == 期望整幅放大图（逐像素相等）
func test_process_seam_continuity()                         // render 给每 tile 注入不同常数偏移：合并后跨 tile 边界最大像素差 ≤ 混合权重容忍值（线性混合下相邻 tile 贡献按距离加权）
```

- [x] **Step 2: 跑测试确认失败**（`-only-testing:HandyBarKitTests/TileProcessorTests`；编译错误即红）。
- [x] **Step 3: 实现**——`plan`：按 `tileSize - overlap` 步长切分（边界 tile 收缩对齐），输出矩形 ×scale；`padAmount` = min(overlap/2, 到边界距离)。`process`：分配输出画布 + 权重累积缓冲（Float），每个 tile 结果按「距 tile 核心边界的距离」线性加权累加，最后归一写回 RGBA8。overlap 默认 24（16–32 区间内，builder 可调，测试钉行为）。
- [x] **Step 4: 跑测试确认通过**。
- [x] **Step 5: Commit**——`feat: TileProcessor tiling geometry with reflection padding and linear blend`。

---

### Task 3: ProgressReportingUpscaleEngine 协议 + BatchQueue

**Files:**
- Create: `Sources/HandyBarKit/Upscale/UpscaleLimits.swift`
- Create: `Sources/HandyBarKit/Upscale/BatchQueue.swift`
- Modify: `Sources/HandyBarKit/Upscale/MockUpscaleEngine.swift`（追加 conform，既有行为/测试不动）
- Test: `Tests/HandyBarKitTests/BatchQueueTests.swift`（含 `FakeUpscaleEngine`）

**Interfaces:**
- Consumes: Task 1 的 `OutputNaming`（冲突感知）与 `UpscaleError`。
- Produces（Task 6/9 依赖）:

```swift
public protocol ProgressReportingUpscaleEngine: UpscaleEngine {
    func upscale(input: URL, scale: Int, modelID: String, output: URL,
                 progress: @escaping @Sendable (Double) -> Void) async throws -> URL
}
public enum UpscaleLimits {
    public static let softWarningPixelCount = 50_000_000
    public static func exceedsSoftWarning(width: Int, height: Int) -> Bool
}
public enum QueueItemState: String, Codable, Sendable { case queued, running, completed, failed, cancelled, interrupted }
public struct QueueItem: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let inputURL: URL; public let scale: Int; public let modelID: String
    public let outputURL: URL; public let outputFormat: String
    public var state: QueueItemState; public var progress: Double
    public var errorMessage: String?; public var softWarning: Bool
}
public final class BatchQueue: ObservableObject {
    @Published public private(set) var items: [QueueItem]
    public init(engineFactory: @escaping (String) throws -> ProgressReportingUpscaleEngine,
                storeURL: URL, maxConcurrent: Int = 1, fileManager: FileManager = .default)
    public func enqueue(input: URL, scale: Int, modelID: String,
                        outputFormat: String = "png", outputDirectory: URL? = nil) throws -> QueueItem
    public func start(); public func cancel(id: UUID); public func retry(id: UUID); public func clearCompleted()
}
```

- [x] **Step 1: 写失败测试**——`BatchQueueTests` 用 `FakeUpscaleEngine`（实现进度协议；可注入：立即完成/延迟+可取消/抛错/写坏输出）。用例至少：

```swift
func test_enqueue_resolves_output_with_naming_and_directory_override()
func test_enqueue_soft_warning_over_50mp()            // 用 UpscaleLimits 谓词路径（注入假尺寸或构造 header）
func test_start_runs_items_up_to_max_concurrent()
func test_failure_isolation_one_bad_input_others_continue()   // Review Focus #1
func test_unwritable_output_directory_fails_item_with_writeFailed() // Review Focus #2
func test_cancel_mid_run_leaves_no_partial_output_and_continues()   // Review Focus #4
func test_persistence_roundtrip_and_running_becomes_interrupted_on_reload() // Review Focus #3（interrupted 不自动跑）
func test_corrupt_store_json_starts_clean()          // Review Focus #3
func test_retry_failed_item()
```

- [x] **Step 2: 跑测试确认失败**（编译错误即红）。
- [x] **Step 3: 实现**——协议 + `UpscaleLimits` + 队列：状态机（queued→running→completed/failed/cancelled；running 重载→interrupted；interrupted/failed 可 retry→queued）；输出 = `OutputNaming.outputURL(for:scale:modelID:targetFormat:outputFormat)`，`outputDirectory` 非 nil 时同名写入该目录（不存在/不可写 → 条目 `.writeFailed` 失败，不阻塞队列）；>50MP：enqueue 时 `CGImageSourceCopyPropertiesAtIndex` 读尺寸（不解码全图）置 `softWarning`；持久化：每次状态变化写 JSON（storeURL 注入）；并发：`start()` 按 maxConcurrent 把 queued 提升为 running，Task handle 存字典供 cancel；取消 → `CancellationError` → `cancelled` 且删除半成品输出。`MockUpscaleEngine` 追加进度协议 conform（完成前回调 `progress(1.0)`；既有测试不动）。
- [x] **Step 4: 跑测试确认通过** + 全量 KitTests 仍绿（既有 11 个不回归）。
- [x] **Step 5: Commit**——`feat: BatchQueue with persistence, cancellation, failure isolation; progress engine protocol`。

---

### Task 4: ModelManifest + ModelManager + fetch_models.py + parity_check.py

**Files:**
- Create: `Sources/HandyBarKit/Upscale/ModelManager.swift`
- Test: `Tests/HandyBarKitTests/ModelManagerTests.swift`
- Create: `Scripts/fetch_models.py`、`Scripts/parity_check.py`
- Test: `Tests/Scripts/test_fetch_models.py`、`Tests/Scripts/test_parity_check.py`

**Interfaces:**
- Consumes: Task 1 的 `UpscaleError.modelNotFound`。
- Produces（Task 5/6/9 依赖）:

```swift
public struct ModelManifestEntry: Codable, Sendable, Equatable {
    public let id: String            // "x4plus" | "anime-6b" | "general-x4v3"
    public let fileName: String      // "RealESRGAN_x4plus.mlmodelc" 等
    public let kind: String          // "bundled" | "download"
    public let sha256: String        // 发布 zip 资产的 SHA-256
    public let sizeBytes: Int64
    public let sourceURL: String     // 官方权重出处（许可元数据）
    public let license: String       // "BSD-3"
}
public struct ModelManifest: Codable, Sendable { public let version: Int; public let models: [ModelManifestEntry] }
public final class ModelManager {
    public init(manifest: ModelManifest,
                bundledLocator: @escaping (String) -> URL?,   // fileName → bundle/本地 URL
                cacheDirectory: URL,
                session: URLSession = .shared)
    public func entry(for id: String) throws -> ModelManifestEntry       // 无 → .modelNotFound(id)
    public func modelURL(for id: String) async throws -> URL             // bundled→locator；download→缓存校验或原子下载
}
```

`Scripts/fetch_models.py` CLI：`--manifest <path> --dest <dir> [--tag <tag>]`；对 kind=bundled 条目：dest 已存在且 zip 哈希匹配 → skip；否则从 `https://github.com/ExitCode139/HandyBar/releases/download/<tag>/<fileName>.zip` 下载 → 校验 SHA-256 → 解压到 dest。纯函数：`asset_url(tag, file_name)`、`sha256_of(path)`、`needs_fetch(dest_path, expected_sha)`。
`Scripts/parity_check.py` CLI：`<coreml_dir_or_file> <reference_dir_or_file> [--min-psnr 45] [--min-ssim 0.98]`；exit 0 达标 / 1 不达标（打印每图 PSNR/SSIM）/ 2 用法或 IO 错误。依赖 numpy + pillow（CI 可 pip，torch 禁止）。纯函数：`psnr(a, b)`、`ssim(a, b)`。

- [x] **Step 1: 写失败测试**——Swift（内联 manifest JSON + 注入 locator + `URLProtocol` mock 下载）：

```swift
func test_manifest_decodes_v1()
func test_entry_unknown_id_throws_modelNotFound()
func test_bundled_resolves_via_locator()
func test_download_success_verifies_sha_and_writes_cache()
func test_download_hash_mismatch_errors_and_leaves_no_cache_file() // Review Focus #5
func test_cached_valid_model_skips_network()                        // 请求计数 = 0
```

Python（unittest，与现有 8 个同风格）：`asset_url` 拼接、`sha256_of` 已知向量、`needs_fetch` 三态、file:// 下载+校验+解压集成、`psnr` 相同图 → 极大值/inf、`ssim` 相同图 → 1.0、已知偏移图的 PSNR ≈ 公式值、CLI exit code 1/2 路径。

- [x] **Step 2: 跑测试确认失败**（Swift 编译错误；Python `ModuleNotFoundError`/断言红）。
- [x] **Step 3: 实现**——ModelManager：bundled 走 locator；download 查缓存（`cacheDirectory/fileName`，存在则校验 sha 后直接用）→ 缺失则原子下载（tmp + 校验 + rename，最多 2 次尝试，无断点续传——2.4MB 文件重下即可，此为本计划裁决）；fetch_models.py/parity_check.py 按上述 CLI。
- [x] **Step 4: 跑测试确认通过** + 全量脚本单测仍绿（8 个不回归）。
- [x] **Step 5: Commit**——`feat: ModelManager with manifest/hash-verified downloads; fetch + parity scripts`。

---

### Task 5: 模型转换管线执行 + parity 判定 + owner Release 交接

**Files:**
- Create: `Scripts/convert_models.py`
- Create: `Fixtures/golden_x4plus_256.png`、`Fixtures/golden_anime_6B_256.png`（torch 参考输出，256×256）
- Create: `Sources/HandyBar/Resources/ModelManifest.json`
- Modify: `NOTICE`、`.gitignore`（+ `.venv-convert/`、`Sources/HandyBar/Resources/Models/`、`.pth` 缓存目录）

**Interfaces:**
- Consumes: Task 4 的 manifest schema（`ModelManifest`/`ModelManifestEntry` 字段即 JSON 结构）。
- Produces（Task 6/10 依赖）: 三个模型的 `.mlmodelc`（x4plus/anime_6B/general-x4v3，fp16 或按裁决 fp32）、`ModelManifest.json`（含真实 sha256/size）、两个 256×256 golden、GitHub Release `models-v1`（owner 发布，assets = `<fileName>.zip` ×3 + `METADATA`）。
- 模型 ID 钉死：`x4plus`、`anime-6b`、`general-x4v3`。

- [x] **Step 1: 建转换环境**——仓库内 `python3 -m venv .venv-convert`，`pip install torch coremltools pillow numpy`（GB 级下载，owner 已批准 agent 执行；不动系统 Python）。验证 `torch.backends.mps.is_available()` 为 True。
- [x] **Step 2: 写 `convert_models.py`**——CLI `--models x4plus,anime-6b,general-x4v3 --pth-cache <dir> --out <dir> --goldens <dir> --manifest <path>`：下载官方 `.pth`（URL 钉死在脚本内，出处=官方 release，BSD-3）；coremltools 转 ML Program：固定输入 `"tile"` `[1,3,512,512]` fp16、输出 `"output"`、compute precision fp16；`.mlmodel` → 编译 `.mlmodelc`；torch MPS 参考推理：`Fixtures/gradient_64.png`（既有，64×64）→ 256×256 参考输出写 `--goldens`；生成 `ModelManifest.json`（sha256 = 打包 zip 的哈希；kind：x4plus/anime-6b = bundled，general-x4v3 = download；sourceURL/license 填官方出处）。
- [x] **Step 3: 执行转换**——三个模型全部转换；产物落 `Sources/HandyBar/Resources/Models/`（gitignored）。
- [x] **Step 4: parity 判定（owner 裁决口径）**——对每个模型跑 `parity_check.py <coreml 输出> <torch 参考>`（golden 输入 64×64 + 一张 512×512 合成图）：fp16 SSIM ≥ 0.98 达标；不达标的模型**重转 fp32** 再判；fp32 仍不达标 → **停下，报告 owner（真 bug），不调阈值**。记录每模型最终精度（fp16/fp32）进 manifest（`ModelManifestEntry` 加 `precision: String` 字段——同步更新 Task 4 的 Swift 类型与测试）。
- [x] **Step 5: 提交小文件**——goldens（256×256，许可干净：输入是自生成 gradient）+ `ModelManifest.json` + `NOTICE` 更新（RealESRGAN BSD-3、权重出处、coremltools/torch 致谢）+ `.gitignore`。**不提交** .pth/.mlmodelc/venv。
- [x] **Step 6: owner 交接——发布 Release**——agent 准备好 assets（3 个 `<fileName>.zip` + METADATA 含许可+哈希）与发布说明草稿，**暂停请 owner 发布** `models-v1` tag（或 owner 安装 gh CLI 后授权 agent 操作）。Release 未发布不阻塞本地开发（fetch/CI 在 Task 10 才依赖它）。
- [x] **Step 7: 验证捆绑链路**——`python3 Scripts/fetch_models.py --manifest Sources/HandyBar/Resources/ModelManifest.json --dest Sources/HandyBar/Resources/Models --tag models-v1`（本地已有产物则验证 skip 路径）→ `xcodegen generate` → build → `ls` 产物 .app 的 `Contents/Resources/` 确认 `.mlmodelc` 完整拷入（若 Xcode 把目录拍平：改用 zip 容器或 build phase 拷贝，记录处置）。

---

### Task 6: CoreMLEngine + Swift parity + golden E2E

**Files:**
- Create: `Sources/HandyBarKit/Upscale/CoreMLEngine.swift`
- Create: `Tests/HandyBarKitTests/Support/ImageMetrics.swift`
- Create: `Tests/HandyBarKitTests/CoreMLEngineParityTests.swift`
- Create: `Tests/HandyBarKitTests/GoldenE2ETests.swift`

**Interfaces:**
- Consumes: Task 2 `TileProcessor`、Task 3 `ProgressReportingUpscaleEngine`、Task 5 的 `.mlmodelc` 产物与 golden、Task 1 错误 case。
- Produces（Task 9 依赖）:

```swift
public final class CoreMLEngine: ProgressReportingUpscaleEngine {
    public init(modelURL: URL, compute: MLModelComputeUnit = .cpuAndNeuralEngine) throws
    public var id: String { "coreml" }
    // 两个 upscale 重载：base 转发到 progress 版（空回调）
}
```

- [x] **Step 1: 写失败测试**——`ImageMetrics`（相同图 PSNR 极大/SSIM=1.0；已知噪声图低于阈值）；`CoreMLEngineParityTests`：模型路径 = `Sources/HandyBar/Resources/Models/RealESRGAN_x4plus.mlmodelc`（`#filePath` 推仓库根），**缺席 XCTSkip**；在场则：`Fixtures/gradient_64.png` → scale 4 → 对比 `Fixtures/golden_x4plus_256.png`，fp16 判 SSIM ≥ 0.98（manifest `precision == "fp32"` 的模型判 PSNR ≥ 45dB）；anime_6B 同构用例。`GoldenE2ETests`：BatchQueue + CoreMLEngine 完整管线——单图输出与 golden 达标；2 图批量全完成；中途取消无半成品；重载后 interrupted 可 retry。
- [x] **Step 2: 跑测试确认失败**（parity 用例此时应 XCTSkip 或红——模型未转换完时 skip 属预期；E2E 编译红）。
- [x] **Step 3: 实现 CoreMLEngine**——ImageIO 解码（失败 → `.unsupportedFormat`）→ RGBA8 缓冲 → `TileProcessor.process`，render 闭包内：pad 区 → `[1,3,512,512]` fp16 multiarray（feature `"tile"`）→ `predict`（autoreleasepool 包裹、输出缓冲复用）→ 取回 RGBA8；scale 4 原生；scale 2 → 4x 合并后 `CILanczosScaleTransform` 0.5；其他 → `.unsupportedScale`；每 tile 完成 `try Task.checkCancellation()` + `progress(completed/total)`；抛出时删除已创建的部分输出文件；scale 上限/内存注意：4x 输出缓冲 = 输入 px × 16 bytes（50MP → ~800MB，软警告已覆盖 UX，计划记录为已知约束）。〔后记 2026-12-14：此处内存数字低估 ~24×——实际剖面 ~384 B/输入像素（画布 64 + 混合累积器 320），24 MP ≈ 9.3 GB，软警告仅 >50MP 触发；已知限制已记入 Phase 1 规格 §6 与 `CoreMLEngine` 头注（修正版）〕
- [x] **Step 4: 跑测试确认通过**——本机有模型则 parity/E2E 真跑；CI 语义由 Task 10 接（fetch 后不 skip）。
- [x] **Step 5: Commit**——`feat: CoreMLEngine with tiling, cancellation, progress; parity + golden E2E tests`。

---

### Task 7: 设置扩展（输出目录 / 默认模型 / 默认倍率）

**Files:**
- Modify: `Sources/HandyBarKit/Settings/SettingsStore.swift`
- Test: `Tests/HandyBarKitTests/SettingsStoreTests.swift`
- Modify: `Sources/HandyBar/App/SettingsView.swift`
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（新 key 全双语）

**Interfaces:**
- Consumes: 无（与 Task 3–6 并行无依赖；Task 9 消费）。
- Produces: `SettingsStore` 新增 `@Published`：`outputDirectoryPath: String?`（nil = 写输入旁边）、`defaultModelID: String`（默认 `"x4plus"`）、`defaultScale: Int`（默认 4）、`defaultOutputFormat: String`（默认 `"png"`，选项 png/jpg）。UserDefaults keys：`settings.outputDirectory` / `settings.defaultModel` / `settings.defaultScale` / `settings.defaultOutputFormat`。

- [x] **Step 1: 写失败测试**——round-trip（set → 新 store 实例读出）、默认值（空 UserDefaults → nil/"x4plus"/4/"png"）、`outputDirectoryPath` 写回。
- [x] **Step 2: 跑测试确认失败**（编译错误）。
- [x] **Step 3: 实现**——Store 属性（didSet 写回，仿既有三属性）；SettingsView 增「放大」区：输出目录（`.fileImporter` 选目录 → 存 path；显示当前值 + 清除按钮）、默认模型 Picker（x4plus/anime-6b/general-x4v3，显示名走本地化 key）、默认倍率 Picker（2x/4x）、输出格式 Picker（png/jpg）。新文案 key 全双语（en + zh-Hans）。
- [x] **Step 4: 跑测试确认通过** + `Scripts/check_localization.py` 绿 + build 绿。
- [x] **Step 5: Commit**——`feat: upscaler settings (output dir, default model, default scale)`。

---

### Task 8: 放大窗口交互稿（owner 评审门控）

**Files:** 无代码。产物 = 可评审交互稿（visual companion 浏览器页）+ owner 批准记录（写入本计划复选框与 progress.md）。

**Interfaces:**
- Consumes: Task 7 的设置项（输出目录 ⚙ 入口）；设计文档 §5.3 草图（窗口版）。
- Produces: owner 批准的窗口交互稿 → Task 9 按稿实现。

- [x] **Step 1: 出交互稿**——visual companion 会话出稿，至少覆盖：拖入区（空态/有文件态）、文件列表（queued/running 进度条/failed 错误/cancelled/**interrupted 徽标 + 恢复按钮**）、模型选择、倍率 2x/4x、开始/取消、输出目录行（⚙ 进设置）、>50MP 软警告样式、空队列态。产物：`docs/design/upscale-window-v1.html`（5 帧静态评审页；空队列态并入空态，稿上标注）。
- [x] **Step 2: owner 评审**——稿子交 owner；收集修改意见迭代直至批准。v1 一次通过，无修改意见。
- [x] **Step 3: 记录批准**——勾选并写入 progress.md（含会话号/日期）。**HARD GATE：未批准不进 Task 9。**
  - **批准记录**：owner 于 2026-12-13 回复「通过」批准 v1（控制器会话 `ses_d962cceaeffeW8v9Lv2dDEUJmP`）。稿上标注的可否决点（已中断不自动续跑、逐文件取消 + 全部取消、空队列并入空态、五格式输入提示）均未否决。v1 即 Task 9 实现规格。

---

### Task 9: 放大窗口 UI + 面板接线 + 模型捆绑

**Files:**
- Create: `Sources/HandyBar/Upscaler/UpscalerController.swift`
- Create: `Sources/HandyBar/Upscaler/UpscalerWindow.swift`
- Modify: `Sources/HandyBar/App/HandyBarApp.swift`（+ `Window` scene）
- Modify: `Sources/HandyBar/App/HandyBarPanelView.swift`（可用行点击）
- Modify: `Sources/HandyBar/Resources/Localizable.xcstrings`（新 key 全双语）
- Modify: `.gitignore`（若 Task 5 未加 `Resources/Models/`）

**Interfaces:**
- Consumes: Task 3 `BatchQueue`、Task 4 `ModelManager`/manifest、Task 6 `CoreMLEngine`、Task 7 设置、Task 8 批准的交互稿。
- Produces: 可用模块行 → 独立放大窗口（完整端到端）；`.app` 内捆绑模型可被 `Bundle.main.url(forResource:withExtension:"mlmodelc")` 定位。

- [x] **Step 1: 捆绑与清单接线**——`ModelManifest.json`（Task 5 产物）解码注入 `ModelManager`（`bundledLocator` = `Bundle.main.url(forResource:withExtension:)`）；`cacheDirectory` = Application Support；engineFactory = `(modelID) => CoreMLEngine(modelURL: modelManager.modelURL(for:), compute: .cpuAndNeuralEngine)`（按 modelID 缓存实例）；验证：fetch 后 build，.app `Contents/Resources/` 有 `.mlmodelc`，`UpscaleError.modelNotFound` 路径在缺模型时可触发且 UI 有错误提示。
- [x] **Step 2: UpscalerController**（@MainActor ObservableObject，薄）——持有 queue/modelManager/settings 引用；`addFiles(_ urls: [URL])`（过滤非图片扩展名 → 逐条 enqueue，engineFactory 抛错转条目失败信息）；`start()`；暴露 softWarning/interrupted 状态给 UI；窗口打开时 `NSApp.activate(ignoringOtherApps: true)`（LSUIElement 前置怪癖，owner 已知风险点）。
- [x] **Step 3: UpscalerWindow 视图**——按 Task 8 批准的稿实现：`.onDrop(of: [.fileURL])` 拖入、文件列表（状态/进度/取消/重试/interrupted 徽标）、模型 Picker、倍率 Picker（默认读 settings）、开始按钮、输出目录行；全部文案走 String Catalog 新 key（en + zh-Hans）。
- [x] **Step 4: HandyBarApp 接线**——`Window(LocalizedStringKey("window.upscaler.title"), id: "upscaler")` scene；面板 `HandyBarPanelView`：`ModuleRowView` 加 `var onTap: (() -> Void)? = nil`（`.contentShape(Rectangle()).onTapGesture`，仅 `.available` 行生效）；`@Environment(\.openWindow)`；`module.id == "image-upscaler"` 的行 onTap = 开窗口 + 激活。**启动钩子**：环境变量 `HANDBAR_OPEN_UPSCALER=1` 时启动即打开放大窗口并激活（供 UI 测试与开发直开，绕过 XCUITest 无法点菜单栏图标的限制）。
- [x] **Step 5: UI 测试扩展**——`UITests/HandyBarUITests/SmokeUITests.swift` 增用例：以 `HANDBAR_OPEN_UPSCALER=1` 启动 → 断言放大窗口存在（存在性/可达性即可，主规格 §6.1；agent shell TCC 受限，此用例由 owner GUI 会话跑）。
- [x] **Step 6: 验证**——build 绿；`check_localization.py` 绿；既有 KitTests/脚本单测全绿；launch smoke（app 起、无崩溃日志）；**owner 人工验收**（agent 无法点击）：拖图 → 放大 → 输出文件正确命名/位置 → 取消/中断路径肉眼过一遍。

---

### Task 10: CI 扩展 + 性能基线 + 阶段收口

**Files:**
- Modify: `.github/workflows/ci.yml`
- Create: `Fixtures/perf-baseline.json`、`Tests/HandyBarKitTests/CoreMLPerfTests.swift`
- Modify: `Tests/HandyBarKitTests/GoldenE2ETests.swift`（如需 CI 路径常量）

**Interfaces:**
- Consumes: Task 5 的 Release `models-v1`（owner 已发布）、Task 6 的 parity/E2E 测试、全部前置任务。
- Produces: CI 全绿（含 parity/E2E/perf）；性能基线入库；阶段 1 收口。

- [x] **Step 1: build-test job 加 fetch 步骤**——`xcodegen generate` 之前：`python3 Scripts/fetch_models.py --manifest Sources/HandyBar/Resources/ModelManifest.json --dest Sources/HandyBar/Resources/Models --tag models-v1`（模型目录 gitignored，每次 CI 拉取；可加 `actions/cache` 按 manifest 哈希缓存，builder 定）。**〔实现：小写 `scripts/`（repo 惯例）；cache 只存 `.model-state/` verified-zip，key=manifest+脚本哈希；fetch 后 `test -d` 断言两捆绑模型在场；build-test 测试命令加 `-skip-testing:HandyBarKitTests/CoreMLPerfTests`〕**
- [x] **Step 2: 新增 `parity-e2e` job**——fetch + `xcodebuild test -only-testing:HandyBarKitTests/CoreMLEngineParityTests` + `-only-testing:HandyBarKitTests/GoldenE2ETests`（模型已 fetch → 不 skip 真跑；CPU 对照判定数值）。**〔实现：独立 macos-15 job，cache+fetch+在场断言+xcodegen 后跑两 `-only-testing`；`if: github.event_name != 'schedule'`〕**
- [x] **Step 3: 性能基线**——owner 机跑 `CoreMLPerfTests`（XCTest `measure`，≤512×512 fixture，记录每 tile/整图 ms）→ 把数值写 `Fixtures/perf-baseline.json` 提交；`CoreMLPerfTests` 断言 < 基线 ×1.25（X 裁决值）；nightly job（`schedule` cron + `workflow_dispatch`）除 512 fixture 断言外，**另生成 ≥2048×2048 合成图跑完整尺寸整图计时**（主规格 §6.2「完整尺寸图放 nightly benchmark」；合成图代码内生成，许可干净，只报趋势数据不设阈值）；perf 步骤 `continue-on-error: true` + `::warning::` 注解（**仅警告不阻塞**）。**〔实现：owner 机（M2 Max/macOS 15.8.3）记录 per-tile 20009ms / whole-512 34376ms → perf-baseline.json；运行模式用文件 flag（`xcodebuild test` scrub 环境变量，env 门禁无效）：`Fixtures/perf-record.flag` 记录、`Fixtures/perf-large.flag` 跑 2048 趋势〔nightly `touch` 开启，无断言〕；详见 task-10-report.md Step 3〕** **〔后记 2026-12-14：上述数值为 GPU 修复前基线；owner 实测「放大慢」→ 根因 fp32 走 `.cpuAndNeuralEngine` 退化为纯 CPU，修复改 `.cpuAndGPU`（`ae9c8be`）后重录：per-tile 1072ms / whole-512 8199ms，`Fixtures/perf-baseline.json` 为权威，详见 task-10-report.md 后记〕**
- [x] **Step 4: 全量验证**——owner 机：KitTests 全量（含新测试）+ 脚本单测 + 本地化 parity + CI 推送后全绿。**〔本地全绿：KitTests 61/61（`-skip-testing` 语法实证）+ CoreMLPerfTests gated 2/2（per-tile 17912ms / whole-512 33628ms，均 < ×1.25 上限）+ 2048 趋势测 PASS（tiles=25、单次 ~15min）+ scripts 31/31 + 68 keys + build OK。CI 首跑（run 49180956331）fetch/build/parity 全绿但 GoldenE2E 4 测试死于 120s `pollUntil` 超时（runner fp32 ≈ owner 机 4.9× 慢，同测试 34.5s→168s）→ fix `0a01857`（超时 120→600s hang-detector）→ CI 第二跑 run 49184905132 **全绿**（build-test ✓ 32m11s、parity-e2e ✓ 30m26s、nightly-perf push 事件正确 skipped）——**本仓库 CI 首次真绿**。详见 task-10-report.md Step 4〕**
- [x] **Step 5: owner 人工验收**（主规格 §6.3 边界）——真实照片/动漫图放大效果审美抽查 + 窗口交互全路径。**〔agent shell 无法点 GUI（TCC）；验收清单已写入 task-10-report.md §Step 5（A 窗口交互 9 项 / B 实时更新走查 / C 审美抽查 / D 菜单栏 sanity / E UI 测试套件），留 owner GUI 会话执行〕** **〔2026-12-14 owner GUI 验收「通过」——期间两轮修复：① GPU 性能（`.cpuAndGPU`，`ae9c8be`）；② 队列只留 active work（cancelled/interrupted 也移除，`6ddbf82`）；app 退出 bug 修复 `13b7a09` 亦在验收内〕**
- [x] **Step 6: 收口提交与推送**——更新 progress/findings/task_plan（Phase 1 状态）、`git push`。**〔收口 commit = 本次 docs commit（计划勾选 + ledger/report 定稿）；push 后 CI 会再跑一轮确认（public repo、免费，docs-only 变更预期全绿）。Phase 1 剩余 = Step 5 owner GUI 验收〕**

---

## 任务依赖图

```
1 ──→ 3 ──→ 6 ──→ 9 ──→ 10
2 ────────↗      ↗↗
4 ──→ 5 ──↗     (8 ─↗
7 ──────────────↗
```

可并行起点：Task 1、2、4、7 相互独立。Task 5 的 owner Release 交接只阻塞 Task 10 的 CI 步骤，不阻塞本地开发。