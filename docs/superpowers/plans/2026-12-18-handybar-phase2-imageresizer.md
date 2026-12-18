# HandyBar Phase 2 · 地基⑧ ImageResizer 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 独立窗口批量图片缩放模块：拖入图片/文件夹 → 预设/自定义 fit-inside 缩放（绝不放大）→ 实时预览 → 应用生成后缀新文件 → 会话内撤销（删除已生成文件）。

**Architecture:** Kit 三层纯逻辑（ResizeSpec 值模型 → ResizePlanner plan/apply/undo，ImageIO + FileManager，零 AppKit → ImageResizerController @MainActor 状态机）+ App 层 SwiftUI 窗口（沿 PowerRenameWindow 同构）。模块 flip 走既有上线流水线（TDD flip + 路由 + scene + 钩子 + xcstrings + 冒烟）。

**Tech Stack:** Swift 5 / SwiftUI / ImageIO（CGImageSource/CGImageDestination）/ CoreGraphics（CGBitmapContext 精确输出）/ XCTest / xcodegen。

**Spec:** `docs/superpowers/specs/2026-12-18-handybar-phase2-imageresizer-design.md`（owner 批准 2026-12-18）

**分支**：`phase2-imageresizer`（自 main `f91537d`，普通仓库直接建分支——沿 PowerRename/PowerOCR 先例，非 worktree）。

## Global Constraints

- 部署目标 macOS 15.0；SwiftUI 窗口 + Kit 纯函数分层（沿先例）。
- **零新增权限**；无签名起步 → 禁一切扩展形态（Quick Action/FinderSync 排除，owner 裁决）。
- 零 Upscayl AGPL 污染（ImageIO/CoreGraphics 为 Apple 系统框架）。
- 中英双语逐键过 `python3 scripts/check_localization.py`；xcstrings 新键 `extractionState: "manual"` 干净基线纪律。
- **A1 诚实**：失败/冲突/动图/不可读全如实呈报，绝不伪造成功或静默吞错；元数据剥离必须 UI 披露（D5）。
- Kit 零 AppKit（ImageIO/CoreFoundation/CoreGraphics/os Logger 允许——CoreMLEngine.swift/OCREngine.swift 先例）。
- 每新增 Swift 文件后必须 `xcodegen generate`（xcodeproj 不在 repo）。
- commit 约定：`feat(imageresizer): 中文描述`（heredoc `git commit -F -`）。

## Review Focus（spec 隐含、最可能咬人的五类输入 → 钉到所属任务的测试）

1. **iPhone 照片 EXIF 方向（orientation ≥5）**：输出不得侧倒、预览尺寸须为有效（旋转后）尺寸——T1 测试 6 + T2 测试 17 钉死。
2. **混合批次**（静图/动图/损坏文件/非图片/已符合图混拖）：逐行诚实状态、零伪造成功——T1 测试 7/8/12/13 + T3 测试 5 钉死。
3. **二次缩放同批文件/输出已存在**：全 conflict 跳过、绝不覆盖磁盘——T1 测试 10 + T3 测试 4 钉死。
4. **超大图（≥12MP）**：thumbnail 子采样解码、内存有界不 OOM——T2 测试 15（12MP fixture）+ 实现契约（apply 必走 `CGImageSourceCreateThumbnailAtIndex`，禁全图解码）。
5. **无损输出完整性（PNG）**：不得携带质量参数、像素可读且尺寸正确——T2 测试 16 钉死。

---

## 0. 全局钉值（所有任务共享）

### 0.1 已核实的先例事实（2026-12-18 主代理核实，builder 不必重查）

- **控制器先例在 Kit**：`PowerRenameController` / `OCRPickerController` / `ColorPickerController` / `AwakeController` 全部位于 `Sources/HandyBarKit/`，形态 `@MainActor public final class …: ObservableObject`，imports 仅 Combine/Foundation/os（零 SwiftUI、零 AppKit）。仓库无 app 层单测 target——控制器必须放 Kit，测试进 `Tests/HandyBarKitTests/`。
- **App 层接线先例**（`Sources/HandyBar/App/HandyBarApp.swift`，行号为 main `f91537d` 现状）：
  - app 级控制器 `@StateObject` 列表 12–22 行（`powerRename` 在 22 行——新控制器紧随其后）；
  - 窗口 scene：upscaler 96 / awake 105 / color-picker 116 / power-ocr 127 / **power-rename 137–141**（`Window(LocalizedStringKey(...), id: ...) { View().environmentObject(ctrl) }.defaultSize(width: 720, height: 540)`——新 scene 紧随 power-rename）；
  - 启动钩子：`MenuBarLabelView.onAppear` 196–225 行（power-rename 块 220–224：logger.info + openWindow(id:) + NSApp.activate）；头部注释 171–180 行需同步。
- **面板路由**（`HandyBarPanelView.swift` 94–100 行）：`moduleWindowRouting` 字典，+1 行 `"image-resizer": "image-resizer"`（99 行 power-rename 之后）。
- **模块 flip**：`BuiltInModules.swift` `ImageResizerModule` 51–57 行（`.planned` → `.available`；category `.productivity` **保持不动**，见 §0.2 P22）；`ModuleRegistryTests.swift` `test_planned_modules_marked` 27 行枚举 `["image-resizer", "light-switch"]` → 移除 `"image-resizer"`；新测试沿 powerrename flip 先例 21–24 行。
- **拖拽先例**：`PowerRenameWindow.swift:259` `.onDrop(of: [.fileURL])` + `provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier)`。
- **格式化文案消费先例**：`PowerRenameWindow.swift:206` `Text(verbatim: String(format: ...))`（xcstrings 占位符键的标准消费方式）。
- **Kit 像素操作先例**：`CoreMLEngine.swift` / `OCREngine.swift` 已有 CGContext/CGBitmapContext 用法——T2 精确输出绘制沿此。
- **冒烟钩子先例**：`SmokeUITests.swift` 193–200+ 行（powerrename 用例：launchEnvironment + AppleLanguages=(en) + 空态文本双查 + 窗口标题 NSPredicate）。
- **xcstrings 现状**：116 键（check_localization.py 实测）。`module.image-resizer.title` 已存在 = "Image Resizer"/"图片缩放"（Phase 0 占位，不动）。新键 `extractionState: "manual"`。构建会引发提取器噪音三形态（键序/stale 误标/comment 回写）→ commit 前语义 diff 确认非实质后 `git checkout --` 还原（2026-12-18 留档纪律）。
- **SDK 核实（2026-12-18，主代理，本地 SDK 头文件实证）**：7 个 ImageIO 常量全部存在——`CGImageSource.h`：`kCGImageSourceCreateThumbnailFromImageAlways` / `kCGImageSourceThumbnailMaxPixelSize` / `kCGImageSourceCreateThumbnailWithTransform`；`CGImageDestination.h`：`kCGImageDestinationLossyCompressionQuality`；`CGImageProperties.h`：`kCGImagePropertyPixelWidth` / `kCGImagePropertyPixelHeight` / `kCGImagePropertyOrientation`。动图判定用 `CGImageSourceGetCount`（无 HasAnimation 公开键）。
- 构建：`xcodebuild -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug build`；appintentsmetadataprocessor warning = 既有噪音，忽略。
- 定向测试：`xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -destination 'platform=macOS' -only-testing:HandyBarKitTests/<类名>`。全量 KitTests ~20 min（后台跑，**不要设显式 timeout**）。**当前基线：185 executed / 1 skipped / 0 failures**（2026-12-18 安静协议实测）。
- 本地化门：`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings`（116 → 145）；脚本单测门：`python3 -m unittest discover -s Tests/Scripts`（当前 103 OK）。
- **perf 门安静窗口协议（2026-12-18 留档）**：任务级定向测试不跑 CoreMLPerfTests、不受影响；**T5 收口全量跑**须安静窗口（settle ≥240s + 前台/低产出启动，测量窗口内主代理不可生成消息——本地推理即负载源）。

### 0.2 本计划钉死的值（设计文档 §9 留给 builder 的决策，在此定稿）

| # | 项 | 钉值 |
|---|---|---|
| P1 | 预设边界框 | small 854×480 / medium 1280×720 / large 1920×1080（PowerToys 惯例，设计 D2） |
| P2 | 退化目标 | `floor` 后任一边 < 1 → `.invalid`（如 1×5000 → medium → 宽 floor(0.144)=0） |
| P3 | 绝不放大 | `scale = min(boxW/effW, boxH/effH) ≥ 1.0`（图已 fit 边界框）→ `.noChange`（设计 D3 裁决） |
| P4 | 动图判定 | `CGImageSourceGetCount(source) > 1` → `.unsupported`（**不论尺寸**，P7） |
| P5 | 输出命名 | `<stem>-resized.<ext>`；keepOriginal：ext = 源 `pathExtension` 原样（含大小写）、编码格式 = `CGImageSourceGetType(source)`；jpeg → `jpg`；png → `png`；目录 = 源目录 |
| P6 | 方向有效尺寸 | `kCGImagePropertyOrientation ≥ 5`（EXIF 5–8 转置族）→ 有效 (w,h) 互换；`sourceSize` 呈现有效尺寸（A1：所见即所得） |
| P7 | 状态优先级 | invalid（源不可读/属性缺失/退化）> unsupported > noChange > conflict > ready |
| P8 | 质量应用 | jpeg 输出必设 `kCGImageDestinationLossyCompressionQuality`（clamp 0...1）；keepOriginal 且源类型 ∈ {jpeg, heic} 亦设；png 输出**绝不设** |
| P9 | apply 输入 | 只处理 `.ready` 项（内部过滤，沿 PowerRename P8 先例） |
| P10 | undo 顺序 | 逆序（LIFO）；批次槽仅最近一批，undo 后作废（`canUndo == false` 直至下次 apply） |
| P11 | 列表跟随磁盘现实 | **apply 后 files 不变**（源文件完好无损——与 PowerRename 不同！）→ items 自动重算 → 同批二次缩放全 conflict（诚实行为，设计 D4/§7） |
| P12 | items 形态 | 控制器**计算属性**（`planner.plan(files:spec:)` 每次求值），非 @Published——沿 PowerRename P11 先例；质量滑杆变化触发重算但结果不变（无害）；若实测大列表卡顿 builder 可加 (files, target, format) 键缓存并在报告注明 |
| P13 | 确认对话框 | SwiftUI `.confirmationDialog` + `confirm.message` 两占位符（N 缩放 / M 跳过）——沿 PowerRename P12；明细不加（汇总 banner 承担） |
| P14 | 结果汇总 | 窗口内 inline banner（`summary.message` 格式化）+ 撤销按钮；非模态——沿 PowerRename P13 |
| P15 | 行剔除 | 每行删除按钮（trash icon）；无 clear-all（YAGNI） |
| P16 | 状态着色 | ready = 默认色；noChange = `.secondary`；unsupported = `.orange`；conflict = `.orange`；invalid = `.red` |
| P17 | 窗口尺寸 | 720×540（设计 D1 提议定稿） |
| P18 | NSOpenPanel | 「添加文件」：canChooseFiles + allowsMultipleSelection + `allowedContentTypes = [UTType.image]`；「选择文件夹」：canChooseDirectories + canChooseFiles=false，枚举走 addFiles 统一路径 |
| P19 | 预览列 | basename +（ready 行：`原W×H → 目标W×H`）+ 行尾状态词；表头 `imageresizer.preview.header` |
| P20 | 取整口径 | `floor`（保不超框；T1 测试 14 以 2001×1000 → medium → 1280×639 钉死——round 会得 640） |
| P21 | 自定义尺寸校验 | **UI 层**：TextField 解析 Int，`1...10000` 有效 → 写 `spec.target = .custom(w,h)`；无效 → 不写 spec + inline 红提示（`imageresizer.custom.invalid`）+ Apply 禁用。Kit 不校验范围（box < 1 时 P2 自然回落 invalid，防御性成立） |
| P22 | 模块 category | **保持 `.productivity` 占位原值**（最小改动；分组语义属 Phase 0 面板设计，不顺手改） |
| P23 | Logger | `os.Logger(subsystem: "com.exitcode139.handybar", category: "ImageResizer")`；plan 本身零日志（纯产出），日志留给 apply/undo/addFiles |
| P24 | 默认 spec | target = `.preset(.medium)`、format = `.keepOriginal`、jpegQuality = 0.9（设计 D2 格式默认；target 默认钉 medium——最常见分享尺寸） |

### 0.3 本地化键清单（29 键定稿，116 → 145；en / zh-Hans）

| key | en | zh-Hans |
|---|---|---|
| `window.image-resizer.title` | Image Resizer | 图片缩放 |
| `imageresizer.empty` | No files yet. | 暂无文件 |
| `imageresizer.drop.hint` | Drop images or folders here | 把图片或文件夹拖到这里 |
| `imageresizer.add.files` | Add Files… | 添加文件… |
| `imageresizer.add.folder` | Add Folder… | 选择文件夹… |
| `imageresizer.target.label` | Resize to | 缩放目标 |
| `imageresizer.preset.small` | Small (854×480) | 小 (854×480) |
| `imageresizer.preset.medium` | Medium (1280×720) | 中 (1280×720) |
| `imageresizer.preset.large` | Large (1920×1080) | 大 (1920×1080) |
| `imageresizer.preset.custom` | Custom | 自定义 |
| `imageresizer.custom.width` | Width | 宽 |
| `imageresizer.custom.height` | Height | 高 |
| `imageresizer.custom.invalid` | Enter a size between 1 and 10000. | 请输入 1–10000 之间的尺寸。 |
| `imageresizer.format.label` | Format | 格式 |
| `imageresizer.format.keep` | Keep original | 保持原格式 |
| `imageresizer.format.jpeg` | JPEG | JPEG |
| `imageresizer.format.png` | PNG | PNG |
| `imageresizer.quality.label` | JPEG quality | JPEG 质量 |
| `imageresizer.meta.hint` | Metadata (EXIF) is not kept; photo orientation is baked in. | 不保留元数据（EXIF）；照片方向已烘入。 |
| `imageresizer.preview.header` | Preview | 预览 |
| `imageresizer.status.nochange` | Already fits | 已符合 |
| `imageresizer.status.unsupported` | Animated — skipped | 动图，已跳过 |
| `imageresizer.status.conflict` | Output exists | 输出已存在 |
| `imageresizer.status.invalid` | Unreadable | 无法读取 |
| `imageresizer.apply` | Resize Images | 缩放图片 |
| `imageresizer.confirm.title` | Resize images? | 缩放图片？ |
| `imageresizer.confirm.message` | %lld item(s) will be resized, %lld will be skipped. | 将缩放 %lld 项，跳过 %lld 项。 |
| `imageresizer.summary.message` | %lld resized, %lld skipped, %lld failed. | 成功 %lld 项，跳过 %lld 项，失败 %lld 项。 |
| `imageresizer.undo` | Undo Last Batch | 撤销上一批 |

（占位符键消费沿 `Text(verbatim: String(format:))` 先例，P13/P14；comment 字段照先例写明占位符含义。）

---

## Task 1 · Kit：规格模型 + 纯计划层（plan）

**文件**：
- 新建 `Sources/HandyBarKit/ImageResizer/ResizeSpec.swift`
- 新建 `Sources/HandyBarKit/ImageResizer/ResizePlanner.swift`（本任务只实现 plan；apply/undo 在 Task 2 追加）
- 新建 `Tests/HandyBarKitTests/ResizePlannerTests.swift`（本任务只写 plan 部分 + 测试图片生成 harness）
- `xcodegen generate`（新增文件后）

**接口（逐字钉死）**：

```swift
// ResizeSpec.swift
import Foundation

/// 预设边界框（P1：PowerToys 惯例）。
public enum Preset: Equatable, Sendable {
    case small, medium, large
    public var box: (width: Int, height: Int)   // small (854,480) / medium (1280,720) / large (1920,1080)
}

public enum ResizeTarget: Equatable, Sendable {
    case preset(Preset)
    case custom(width: Int, height: Int)
    public var box: (width: Int, height: Int)   // preset → preset.box；custom → (width, height)
}

public enum OutputFormat: Equatable, Sendable {
    case keepOriginal, jpeg, png
}

/// 缩放规格（设计 D2）。默认值 = P24。
public struct ResizeSpec: Equatable, Sendable {
    public var target: ResizeTarget
    public var format: OutputFormat
    public var jpegQuality: Double               // 0...1，默认 0.9，仅损出生效（P8）
    public init(target: ResizeTarget = .preset(.medium),
                format: OutputFormat = .keepOriginal,
                jpegQuality: Double = 0.9)
}

public enum ResizeStatus: Equatable, Sendable {
    case ready, noChange, unsupported, conflict, invalid   // 优先级见 P7
}

public struct ResizeItem: Identifiable, Equatable, Sendable {
    public let sourceURL: URL
    public let outputURL: URL                   // 统一计算（P5），无论状态
    public let sourceSize: CGSize?              // 有效尺寸（P6）；invalid/unsupported 为 nil
    public let targetSize: CGSize?              // 仅 .ready 有值
    public let status: ResizeStatus
    public var id: URL { sourceURL }            // files 已去重 → sourceURL 唯一
    public init(sourceURL: URL, outputURL: URL, sourceSize: CGSize?,
                targetSize: CGSize?, status: ResizeStatus)   // public——T2 测试 19 手工构造 .ready 项需要
}
```

```swift
// ResizePlanner.swift —— 本任务只实现 plan
import Foundation

public struct ResizePlanner: Sendable {
    private let fileManager: FileManager
    public init(fileManager: FileManager = .default)

    /// 逐项计划（设计 D3 + 钉值 P2–P7/P20）。读头不读全图。
    public func plan(files: [URL], spec: ResizeSpec) -> [ResizeItem]
}
```

**plan 语义（照设计 + 钉值实现，按 files 顺序逐项）**：
1. `CGImageSourceCreateWithURL(url as CFURL, nil)` → nil → `.invalid`（sourceSize/targetSize nil，outputURL 仍按 P5 统一计算）。
2. outputURL = 源目录 `/(stem + "-resized" + "." + ext)`（P5：keepOriginal → 源 pathExtension 原样；jpeg → jpg；png → png）。
3. `CGImageSourceGetCount(source) > 1` → `.unsupported`（P4，先于尺寸判定——P7）。
4. `CGImageSourceCopyPropertiesAtIndex(source, 0, nil)`：`kCGImagePropertyPixelWidth/PixelHeight` 缺失或 0 → `.invalid`；`kCGImagePropertyOrientation`（缺省 1）**≥ 5 → 有效 (w,h) 互换**（P6）。
5. box = `spec.target.box`；`scale = min(Double(box.width)/Double(effW), Double(box.height)/Double(effH))`；**scale ≥ 1.0 → `.noChange`**（P3，targetSize nil）。
6. `tw = Int((Double(effW) * scale).floor())`、`th` 同理（P20）；**tw < 1 || th < 1 → `.invalid`**（P2）。
7. `fileManager.fileExists(atPath: outputURL.path)` → `.conflict`（P6 冲突：后缀保证源 ≠ 目标，**无需同文件排除**——与 PowerRename P1 不同，天然更简）。
8. 否则 → `.ready`，`sourceSize = CGSize(effW, effH)`（有效尺寸）、`targetSize = CGSize(tw, th)`。

**测试 harness（本任务新建，Task 2 复用）**：`ResizePlannerTests` 内私有 helper——
`makeImage(width:height:format:orientation:frames:contentsOf:)`：用 CGImageDestination 程序化生成合成渐变图（PNG/JPEG/HEIC/多帧 GIF；orientation 写入方式 = builder check，见 §9；frames > 1 → 多帧 GIF fixture）。临时目录 setUp 建 / tearDown 删。

**测试（`ResizePlannerTests`，具体断言值钉死）**：
1. `test_preset_fit_landscape`：4000×3000 JPEG → medium → ready，targetSize 960×720
2. `test_preset_fit_portrait`：3000×4000 → medium → ready，targetSize 540×720
3. `test_custom_box_fit`：2000×1000 → custom 500×500 → ready，targetSize 500×250
4. `test_already_fits_is_nochange`：800×400 → small → noChange（两边均 ≤ 框）
5. `test_exact_box_size_is_nochange`：854×480 → small → noChange（scale == 1.0 边界，P3）
6. `test_orientation_swap_effective_dimensions`：raw 4000×3000 + orientation 6 → medium → sourceSize **3000×4000（有效）**、targetSize 540×720（P6）
7. `test_animated_is_unsupported`：2 帧 GIF → unsupported（不产 targetSize）
8. `test_corrupt_file_is_invalid`：垃圾字节文件（.jpg 扩展名）→ invalid
9. `test_degenerate_target_is_invalid`：1×5000 → medium → invalid（P2：floor(0.144)=0）
10. `test_conflict_output_exists_on_disk`：预建 `<stem>-resized.jpg` → conflict
11. `test_output_naming_per_format`：`photo.HEIC` keepOriginal → `photo-resized.HEIC`（大小写原样）；jpeg → `.jpg`；png → `.png`；目录断言 = 源目录（P5）
12. `test_priority_unsupported_over_nochange`：400×300 多帧 GIF → small → **unsupported**（非 noChange，P7）
13. `test_nonimage_file_is_invalid`：.txt 文件 → invalid（源不可读）
14. `test_floor_rounding`：2001×1000 → medium → **1280×639**（floor 钉死，P20——round 会得 640）

**流程**：
- [ ] Step 1: 写全部 14 个测试 + harness（RED：`Cannot find type 'ResizeSpec'` 编译失败即 RED，沿先例）
- [ ] Step 2: 跑 `xcodebuild test … -only-testing:HandyBarKitTests/ResizePlannerTests` 验证 RED
- [ ] Step 3: 实现 ResizeSpec.swift + ResizePlanner.plan（按上述钉值语义）
- [ ] Step 4: 定向测试 GREEN（14/14）+ 全量 build SUCCEEDED
- [ ] Step 5: 全量 KitTests 抽查基线（可选；任务级已定向）——**预期 199 executed / 1 skipped / 0 failures**（185 + 14）
- [ ] Step 6: commit `feat(imageresizer): Kit 规格模型 + 计划层（fit-inside/noChange/动图跳过/冲突语义）`

---

## Task 2 · Kit：apply / undo（ImageIO 磁盘层）

**文件**：追加 `ResizePlanner.swift`（apply/undo + 结果模型）；追加 `Tests/HandyBarKitTests/ResizePlannerTests.swift`（apply/undo 部分）。无新文件，无需 xcodegen。

**接口（逐字钉死）**：

```swift
// ResizePlanner.swift 追加
/// 单项执行结果（沿 RenameApplyOutcome 同构）。
public struct ResizeApplyOutcome: Equatable, Sendable {
    public let sourceURL: URL
    public let outputURL: URL
    public let succeeded: Bool
    public let failureReason: String?   // 错误描述；Logger 用，UI 只呈现计数
}

/// 一次成功批次的生成文件记录（撤销依据）。
public struct ResizeBatch: Equatable, Sendable {
    public let outputs: [URL]           // apply 成功项输出 URL，按 items 顺序
    public var isEmpty: Bool { outputs.isEmpty }
}

extension ResizePlanner {
    /// 执行 .ready 项（P9 内部过滤）。部分失败不阻塞整批（逐项结果 + Logger 诚实记录，A1）。
    /// spec 由调用方传入（T3 控制器 @Published spec）——必选参数不设默认值：
    /// 静默默认会在调用方遗漏时以错误格式/质量落盘，违反 A1 诚实（2026-12-18 裁决⑥）。
    @discardableResult
    public func apply(_ items: [ResizeItem], spec: ResizeSpec) -> (results: [ResizeApplyOutcome], batch: ResizeBatch)

    /// 逆序撤销（P10）：删除生成的文件；不存在 → failed 结果如实（不伪造）。空批次 → [] 幂等。
    @discardableResult
    public func undo(_ batch: ResizeBatch) -> [RenameApplyOutcome 同构的 [ResizeApplyOutcome]]
}
```

**apply 算法（钉死）**：
1. 过滤 `.ready` 项（P9）；逐项（按 items 顺序）：
2. 解码：`CGImageSourceCreateWithURL` + thumbnail 选项字典
   `[kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: max(tw, th)]`（tw/th = item.targetSize）→ CGImage（nil → failed outcome + Logger）。**WithTransform = 方向烘入（设计 D5）；thumbnail 路径 = 内存有界（Review Focus 4）——禁全图解码。**
3. 精确尺寸：若 thumbnail 尺寸 ≠ (tw, th) → CGBitmapContext 重绘到精确 (tw, th)（CoreMLEngine.swift 先例）；相等 → 直用（优化，builder 裁量）。
4. 编码：`CGImageDestinationCreateWithURL(outputURL as CFURL, type, 1, nil)`——
   type：keepOriginal → `CGImageSourceGetType(source)`；jpeg → `public.jpeg`；png → `public.png`。
   损出（P8）：jpeg 输出必设 / keepOriginal 且源类型 ∈ {jpeg, heic} 设 `kCGImageDestinationLossyCompressionQuality`（clamp 0...1）；**png 绝不设**。
   `CGImageDestinationAddImage` + `Finalize`（false → failed outcome + Logger）。
5. 成功 → outcome + `batch.outputs.append(outputURL)`。

**undo 算法（钉死）**：逆序遍历 `batch.outputs`（P10）：`fileExists` → `removeItem`（失败 → failed outcome + failureReason）；不存在 → `succeeded = false` + failureReason（"not found" 类，如实）。返回逐项结果。

**测试（追加，同 fixture 模式）**：
15. `test_apply_large_image_success`：**4000×3000** JPEG → medium → apply → 输出存在、像素尺寸 960×720（读回断言）、batch.outputs == [outputURL]（Review Focus 4：12MP fixture 走子采样路径）
16. `test_apply_converts_format_and_png_is_lossless`：JPEG 源 → jpeg spec → 输出 `CGImageSourceGetType` == jpeg；JPEG 源 → png spec → 输出 png 且无质量键路径（像素可读 + 尺寸正确）（Review Focus 5）
17. `test_apply_bakes_orientation`：orientation 6 fixture（raw 4000×3000）→ medium → apply → 输出尺寸 == 540×720（有效尺寸目标，证明烘入 + 精确绘制）、输出 orientation 属性缺失或 == 1（Review Focus 1）
18. `test_apply_quality_directional`：同一合成渐变源 → jpegQuality 0.2 vs 0.95 → size(0.2) < size(0.95)（方向性断言；**若实测不稳定 → 降级为可读性断言并在报告注明**，§9）
19. `test_apply_partial_failure_does_not_block`：手工构造 2 个 `.ready` 项（public init），其一 outputURL 预建成**目录** → destination 创建失败 → 该项 succeeded=false + failureReason 非 nil，其余成功（沿 PowerRename T2 #16 模式）
20. `test_apply_ignores_non_ready_items`：混入 noChange/unsupported/conflict/invalid → 只动 ready
21. `test_undo_deletes_outputs`：apply → undo → 输出全消失、**源文件完好**（fileExists 断言——与 rename undo 的本质区别）
22. `test_undo_missing_output_skipped`：apply 2 项 → 磁盘删 1 个输出 → undo → 该项 failed（如实）、另一项删除成功
23. `test_undo_empty_batch_is_noop`

**流程**：
- [ ] Step 1: 写 9 个测试（RED）
- [ ] Step 2: 跑定向验证 RED
- [ ] Step 3: 实现 apply/undo（按钉死算法）
- [ ] Step 4: 定向 GREEN（23/23 累计）+ build SUCCEEDED
- [ ] Step 5: **预期 208 executed / 1 skipped / 0 failures**（199 + 9）
- [ ] Step 6: commit `feat(imageresizer): Kit apply/undo（ImageIO 子采样解码 + 精确输出 + 删生成文件撤销）`

---

## Task 3 · Kit：ImageResizerController（状态机）

**文件**：
- 新建 `Sources/HandyBarKit/ImageResizer/ImageResizerController.swift`
- 新建 `Tests/HandyBarKitTests/ImageResizerControllerTests.swift`
- `xcodegen generate`

**接口（逐字钉死，沿 PowerRenameController 同构）**：

```swift
import Combine
import Foundation
import os

/// 一次 apply/undo 的计数汇总（UI banner 用，P14）。
public struct ResizeSummary: Equatable, Sendable {
    public let resized: Int
    public let skipped: Int
    public let failed: Int
}

/// ImageResizer 控制器（设计 D1/D4 + P11 列表跟随磁盘现实）。
@MainActor
public final class ImageResizerController: ObservableObject {
    @Published public private(set) var files: [URL] = []
    @Published public var spec = ResizeSpec()                    // P24 默认
    @Published public private(set) var summary: ResizeSummary?

    /// 计算属性（P12）：files/spec 变化即重算。
    public var items: [ResizeItem] { planner.plan(files: files, spec: spec) }

    /// 撤销槽（P10）：沿 PowerRenameController 钉死实现——lastBatch 与 lastBatchUndone
    /// 均 @Published private(set)，canUndo 为计算属性。
    @Published private(set) var lastBatch: ResizeBatch?
    @Published private(set) var lastBatchUndone: Bool = true     // 初始 true（无批次）
    public var canUndo: Bool { /* lastBatch 非 nil && !lastBatchUndone && !lastBatch.isEmpty */ }

    public init(planner: ResizePlanner = ResizePlanner())

    /// 添加文件（统一入口，沿 PowerRenameController.addFiles 语义）：常规文件（含隐藏，P3 先例）
    /// 直接入列（standardizedFileURL.path 去重）；目录 → 枚举顶层常规文件（不递归）；
    /// 其他（.app/.bundle 等）忽略 + Logger（P23）。
    public func addFiles(_ urls: [URL])

    /// 剔除行（P15）：按 files 索引移除；items 自动重算；summary 置 nil（陈旧）。
    public func removeFiles(at offsets: IndexSet)

    /// 应用（P9/P11）：UI 确认后调用（P13）。内部调 `planner.apply(items, spec: spec)`
    /// （T2 签名修订⑥：spec 必选参数）。apply → **files 不变**（源完好）→
    /// summary 计数（resized = ready∧成功、skipped = items.count − readyCount、
    /// failed = readyCount − resized）→ lastBatch 置新批 + lastBatchUndone = false。
    /// 无 ready 项 → 立即 return（不动 summary/lastBatch；UI 已禁用，防御性）。
    public func applyReady()

    /// 撤销（P10）：guard canUndo；undo → summary（resized = 删除成功数、skipped = 0、
    /// failed = 失败数——沿 PowerRename undo 复用 summary 先例）→ lastBatchUndone = true。
    public func undoLastBatch()
}
```

**测试（`ImageResizerControllerTests`，临时目录 fixture，复用 T1 harness）**：
1. `test_addfiles_filters_directories_to_toplevel_regular_files`（目录含 2 图片 + 1 子目录 + 模拟 `.app` 目录 → 只有 2 文件入列）
2. `test_addfiles_dedupes`（同文件两次 → 单条；不同目录同 basename → 两条）
3. `test_items_derive_from_spec`（加 4000×3000 图 + 默认 spec → items[0] ready、targetSize 960×720）
4. `test_applyready_keeps_files_and_marks_conflict_on_replan`（apply 后：磁盘输出存在；**files 不变**（P11）；items 重算 → 全 conflict；summary 1/0/0；canUndo true——Review Focus 3）
5. `test_applyready_counts_skipped`（混入 noChange + unsupported + conflict + 1 ready → apply → summary resized=1 skipped=3 failed=0——Review Focus 2）
6. `test_undo_deletes_and_consumes_slot`（undo 后输出消失；canUndo false；再调 undoLastBatch no-op）
7. `test_second_apply_replaces_undo_slot`（apply 文件 A → removeFiles → addFiles 文件 B → apply → 只能撤销 B，A 不可撤销——P10；注：同文件二次 apply 会 conflict，故用不同文件构造第二批）
8. `test_removefiles_drops_row_and_clears_summary`
9. `test_applyready_without_ready_is_noop`（全 noChange → applyReady → summary nil、磁盘零变化）
10. `test_spec_change_recomputes_items`（medium → large → targetSize 变化断言）

**流程**：
- [ ] Step 1: 写 10 个测试（RED）
- [ ] Step 2: 跑定向验证 RED
- [ ] Step 3: 实现 ImageResizerController（按钉死接口）
- [ ] Step 4: 定向 GREEN（10/10）+ build SUCCEEDED
- [ ] Step 5: **预期 218 executed / 1 skipped / 0 failures**（208 + 10）
- [ ] Step 6: commit `feat(imageresizer): Kit 控制器（文件列表/规格/计划/应用/撤销状态机）`

---

## Task 4 · App：image-resizer 窗口 UI

**文件**：
- 新建 `Sources/HandyBar/ImageResizer/ImageResizerWindow.swift`
- `xcodegen generate`
- **本任务不改 HandyBarApp.swift**（scene 接线在 Task 5；视图文件参与编译即 build 绿）

**视图结构（钉值 P13–P21 落地，沿 PowerRenameWindow 已验证模式）**：

```
ImageResizerWindow: View
  @EnvironmentObject var controller: ImageResizerController
  ┌ 规格区（顶部 VStack）
  │   target.label + Picker（小/中/大/自定义 4 选，P1 标签含边界框数字）
  │   选「自定义」→ 宽/高两 TextField（P21：Int 解析 + 1...10000 校验，
  │     无效 → inline 红提示 custom.invalid + 不写 spec）
  │   format.label + Picker（保持原格式/JPEG/PNG）
  │   quality.label + Slider（**format != .png 时显示**；0.1...1.0，显示为百分比；
  │     spec.jpegQuality = 值/100 步进整数百分比——范围/步进细节 builder 定，§9）
  │   meta.hint 一行披露文案（设计 D5 A1 透明——必须常驻可见）
  ├ 文件入口（按钮行）：Add Files… / Add Folder…（NSOpenPanel，P18 → controller.addFiles）
  │   + drop.hint 文案；整窗 .onDrop(of: [.fileURL])（PowerRenameWindow.swift:259 先例）
  ├ 预览表（中部，占满剩余空间）
  │   preview.header 表头；List(controller.items)：basename +（ready：原W×H → 目标W×H）
  │   + 行尾状态词（P19；状态词 = 4 个本地化键；着色 P16）；每行尾 trash → removeFiles（P15）
  │   files 为空 → empty 空态文案
  └ 底部操作栏
      Resize Images 按钮（禁用条件：无 ready 项 || 自定义尺寸无效）
      → .confirmationDialog（P13：confirm.title + confirm.message 格式化计数 + Apply/Cancel）
      → 确认后 controller.applyReady()
      summary != nil → summary.message inline banner（P14）
      canUndo → Undo Last Batch 按钮 → controller.undoLastBatch()
```

**实现要点**：
- NSOpenPanel：`NSOpenPanel()` runModal；files 面板 `allowedContentTypes = [UTType.image]`（P18）；folder 面板 `canChooseDirectories = true, canChooseFiles = false`；返回 URLs → `controller.addFiles`（目录枚举在控制器内）。
- 确认计数：ready = `controller.items.filter { $0.status == .ready }.count`；skipped = `items.count − ready`（confirm.message 两占位符）。
- 尺寸呈现：`"\(Int(size.width))×\(Int(size.height))"`（CGSize → 整数像素串）。
- 格式化文案：`Text(verbatim: String(format:))` 沿 `PowerRenameWindow.swift:206` 先例。
- 零业务逻辑：视图只读 controller 状态、调 controller 方法（A1：计数如实来自 items/summary）。
- 双语：所有用户可见文案走 §0.3 键清单；无硬编码字符串。

**流程**：
- [ ] Step 1: 实现 ImageResizerWindow.swift（按上述结构 + 钉值）
- [ ] Step 2: `xcodegen generate` + build SUCCEEDED + build-for-testing SUCCEEDED
- [ ] Step 3: commit `feat(imageresizer): 窗口 UI（规格区/拖拽/预览表/确认/汇总/撤销）`

---

## Task 5 · 接线收口（flip + scene + 路由 + 钩子 + 本地化 + 冒烟）

**文件与改动（全部仅增/flip，零外涉——ColorPicker/Awake/PowerOCR/PowerRename/Upscaler/Settings/Sparkle 行为一行不动）**：

1. **TDD flip**（先改测试再改实现）：
   - `Tests/HandyBarKitTests/ModuleRegistryTests.swift`：新增 `test_imageresizer_is_available_phase2`（沿 21–24 行 powerrename 先例：`module(id: "image-resizer")` → `.available` + phase 2）；`test_planned_modules_marked`（27 行）枚举移除 `"image-resizer"` → `["light-switch"]`。
   - RED（实现未 flip 时新测试红）→ `BuiltInModules.swift` ImageResizerModule `.planned` → `.available`（P22：category 不动）→ GREEN。
2. `Sources/HandyBar/App/HandyBarPanelView.swift`：`moduleWindowRouting`（94–100 行）+1 行 `"image-resizer": "image-resizer"`。
3. `Sources/HandyBar/App/HandyBarApp.swift`：
   - app 级 `@StateObject private var imageResizer = ImageResizerController()`（22 行 powerRename 之后）；
   - Window scene（power-rename scene 137–141 之后）：`Window(LocalizedStringKey("window.image-resizer.title"), id: "image-resizer") { ImageResizerWindow().environmentObject(imageResizer) }.defaultSize(width: 720, height: 540)`（P17）；
   - `MenuBarLabelView.onAppear`（220–224 行 power-rename 块之后）+ `HANDBAR_OPEN_IMAGERESIZER` 钩子（logger.info + openWindow(id: "image-resizer") + NSApp.activate）+ 头部注释（171–180 行）同步。
4. `Sources/HandyBar/Resources/Localizable.xcstrings`：§0.3 的 **29 键**全部加入（`extractionState: "manual"`，comment 写明占位符含义；116 → 145）。
5. `UITests/HandyBarUITests/SmokeUITests.swift`：新增 `test_launch_hook_opens_imageresizer_window`（**只写不跑**，沿 powerrename 先例 193–200+ 行）：launchEnvironment `HANDBAR_OPEN_IMAGERESIZER=1` + `AppleLanguages=(en)`；签名元素 = 空态 `"No files yet."` / `"暂无文件"`（waitAnyExistence）；窗口标题 `NSPredicate(format: "title == 'Image Resizer' OR title == '图片缩放'")`。

**收口验证（全绿才可 commit）**：
- [ ] Step 1: TDD flip（RED → flip → GREEN，定向 ModuleRegistryTests）
- [ ] Step 2: 路由 + scene + 钩子 + xcstrings 29 键 + 冒烟用例
- [ ] Step 3: build + build-for-testing SUCCEEDED
- [ ] Step 4: 本地化门 → **OK: 145 key(s)**；脚本单测门 → 103 OK
- [ ] Step 5: commit 前 xcstrings 噪音检查：`git diff` 语义比对（剥离 extractionState/comment 后等价 = 纯噪音 → `git checkout --` 还原后只 add 目标文件；沿 2026-12-18 纪律）
- [ ] Step 6: **全量 KitTests 安静窗口协议**（settle ≥240s + 前台/低产出；perf 门留档教训）→ **预期 219 executed / 1 skipped / 0 failures**（218 + 1 flip）
- [ ] Step 7: commit `feat(imageresizer): 接线——窗口 scene/路由/钩子/模块 available/本地化 29 键/UI 冒烟`

**owner GUI 验收清单**（合并前由 owner 本人执行，沿先例）：
1. 面板 image-resizer 行可点 → 窗口打开（720×540，双语标题「Image Resizer/图片缩放」）；
2. 拖入文件夹 → 只列顶层常规文件；拖入 .app → 无反应（Logger 有记录）；
3. 添加文件/选择文件夹按钮可用（files 面板图片过滤生效）；
4. 拖入手机照片（EXIF 方向）→ 预览尺寸为旋转后有效尺寸；应用后输出**方向正确**；
5. 预设/自定义切换 → 预览目标尺寸实时变化；自定义无效值 → 红提示 + Apply 禁用；
6. 动图（多帧 GIF）→ 行状态「动图，已跳过」；损坏文件 → 「无法读取」；
7. 应用前确认计数正确 → 应用 → 输出文件带 `-resized` 后缀生成、源文件完好；
8. 冲突跳过（预建同名输出文件验证「输出已存在」）；撤销 → 输出生成文件被删、源完好、槽作废；
9. 元数据披露文案常驻可见；中文界面全键覆盖（切 AppleLanguages=zh-Hans 过一遍）。

---

## 执行顺序与依赖

T1 → T2 → T3 → T4 → T5（严格串行：T2 依赖 T1 的模型与 harness；T3 依赖 planner；T4 依赖控制器；T5 依赖视图与全部键清单）。每任务独立 subagent（**strata128 优先**——owner 已关 strata256；不可达回退本地并告知），实施完派 fresh reviewer（沿 SDD 先例：spec ✅ / Critical / Important / minors parked）。

## 风险与已知坑（沿地基④⑤⑥⑦经验 + 2026-12-18 新留档）

- **perf 门安静窗口协议（新）**：T5 收口全量跑须 settle ≥240s + 前台/低产出启动；测量窗口内主代理不可生成消息（本地推理 = omlx-server 负载源，2026-12-18 两度踩坑实证）。任务级定向测试不跑 CoreMLPerfTests、不受影响。
- 全量 KitTests 后台跑**不设显式 timeout**（600s 显式 timeout 会 SIGTERM，PowerOCR 收口踩过）。
- xcstrings 提取器噪音三形态（键序/stale 误标/comment 回写）每次 build 复现：commit 前语义 diff（剥离 extractionState/comment）确认非实质 → 还原不修（惯例）。
- 每新增 Swift 文件后必须 `xcodegen generate`。
- 子代理空转（无输出退出）= 失败：git log + 报告文件核实，同 prompt 重派。
- 无签名 ad-hoc：GUI 验收轮重建后 TCC 授权可能失效——本模块**零 TCC 权限**，不受此坑影响；受保护目录首次访问弹系统提示属正常（§7 已知限制）。
- 测试 fixture 生成速度：12MP 渐变 fixture 合成很快；**勿造 100MP fixture**（测试变慢无收益——子采样路径 12MP 已覆盖）。
- orientation fixture 写入路径不确定（CGImageDestination 写 EXIF orientation 的支持度）→ builder check 项（§9），有降级方案。