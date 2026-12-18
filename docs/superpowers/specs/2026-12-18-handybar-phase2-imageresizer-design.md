# HandyBar Phase 2 · 地基⑧ 设计：ImageResizer 图片批量缩放（A 级模块第五个）

> 2026-12-18 · 状态：**owner 批准（2026-12-18）**（brainstorming 会话：v1 = 仅独立窗口 + 后缀新文件 owner 拍板；6 项主代理裁决 + 9 条已知限制随文档一并通过） · 分支：`phase2-imageresizer`（自 main `f91537d`）
> 上游决策：roadmap「A 级模块逐个上线」（主设计文档 §5.2 Phase 2 表：awake → ColorPicker → PowerOCR → PowerRename → **ImageResizer** → LightSwitch → Hosts；④⑤⑥⑦ 已按此表落地）。
> owner 拍板（2026-12-18，brainstorming 会话）：**v1 范围 = 仅独立窗口**（Finder Quick Action / FinderSync 留后续迭代）；**输出语义 = 后缀新文件**（非破坏性，撤销 = 删除已生成文件）。

## 1. 背景与定位

ImageResizer 是路线图指定的第五个 A 级模块。macOS 等价物是 PowerToys Image Resizer——
差异化定位（沿可行性评估 §3.3）：**把批量图片缩放收进统一菜单栏工具箱**，不与任何
Finder 增强套件拼右键菜单生态。

可行性评估分级（§3.2）：**A 级，1–2 周，CoreImage/ImageIO，纯用户态公开 API**。
零新增权限：ImageIO 编解码不需要 TCC；NSOpenPanel 用户选定的路径由系统授予访问
（受保护目录首次访问弹系统提示属正常 TCC 行为，沿既有模块先例）。

**与 Upscaler 的边界（设计一致性）**：ImageResizer = 传统像素缩放（ImageIO，快、
批量、分享/省空间场景），**只缩小不放大**；AI 放大归 Upscaler（Core ML）。两者
交互惯例同构（拖拽入口/输出目录/预览/汇总）但模块间零依赖（主设计文档 §5.2 纪律）。

**形态约束**：沿 PowerRename D1 先例——无签名起步禁一切扩展形态，Quick Action /
FinderSync 事实排除出 v1（owner 拍板）。形态 = **独立模块窗口**：菜单栏面板模块行
打开窗口，拖入文件/文件夹 + NSOpenPanel 添加。无热键（v1 无常驻表面需求）。

## 2. 目标 / 非目标

**目标**：
- G1 批量缩放窗口：添加图片（拖拽 + NSOpenPanel 选文件/选文件夹）→ 配置目标
  （预设 Small/Medium/Large 或自定义宽×高 + 输出格式 + JPEG 质量）→ **实时预览表**
  （原尺寸 → 目标尺寸 + 状态行）→ 应用前确认（将缩放 N / 跳过 M）→ ImageIO 执行 →
  结果汇总（成功/跳过/失败 + 原因）。
- G2 目标语义（A1 诚实）：**fit-inside 保比例、绝不放大**（已符合目标的图 →
  noChange）；动图（多帧）→ 跳过 + 如实报告；解码失败/损坏 → invalid 行；
  输出名磁盘已存在 → conflict 跳过不覆盖；应用失败逐文件 Logger 记录，绝不伪造成功。
- G3 撤销：最近一批**会话内**可撤销（删除本批生成的文件），应用重启即失效
  （如实记录，沿 PowerRename D5 先例）。
- G4 模块行 `image-resizer` planned → available，菜单面板路由 + 冒烟钩子 + 本地化键
  走既有上线流水线（沿 PowerRename T5 全套先例）。

**非目标**：
- Finder 右键集成 / Quick Action / FinderSync 扩展（owner 范围裁决，留后续迭代）。
- 百分比缩放模式（fit-inside 自定义已覆盖其语义；未来候选）。
- 替换原图模式（owner 裁决后缀新文件；未来候选若做必须带备份）。
- 动图逐帧缩放（v1 跳过 + 报告；未来候选）。
- 元数据保留（EXIF 等；v1 不保留，见 D5；未来候选）。
- 子文件夹递归处理（选文件夹 = 仅顶层常规文件，沿 PowerRename 先例）。
- 跨重启撤销持久化。
- 热键（v1 无常驻表面）。
- 可配置后缀（v1 固定 `-resized`；未来候选）。
- 「仅缩放较大图片」开关（v1 由 noChange 语义天然覆盖：小图自动跳过）。

## 3. 决策

### D1 形态：独立模块窗口（owner 拍板）

`Window(id: "image-resizer")` scene + 面板模块行路由（沿 `power-rename` 路由先例）+
`HANDBAR_OPEN_IMAGERESIZER` 冒烟钩子。默认尺寸提议 **720×540**（沿先例，计划阶段可微调）。
文件入口双通道：
- **拖拽**：文件/文件夹拖入窗口（沿 Upscaler/PowerRename 拖入区先例）；仅 POSIX 常规
  文件参与（目录含 `.app`/`.bundle` 忽略并 Logger 记录）；同 URL 去重。
- **NSOpenPanel**：「添加文件」（canChooseFiles，多选，图片 UTType 过滤提议见 §9）+
  「选择文件夹」（canChooseDirectories，枚举顶层常规文件，不递归）。

### D2 规格模型（Kit 纯值，可单测）

```swift
enum ResizeTarget { case preset(Preset); case custom(width: Int, height: Int) }
enum Preset { case small; case medium; case large }   // 854×480 / 1280×720 / 1920×1080
enum OutputFormat { case keepOriginal; case jpeg; case png }

struct ResizeSpec {
    var target: ResizeTarget
    var format: OutputFormat        // 默认 keepOriginal
    var jpegQuality: Double         // 0–1，默认 0.9，仅损出格式生效
    var suffix: String = "-resized" // v1 固定
}
```

- 预设值 = PowerToys 惯例（Small 854×480 / Medium 1280×720 / Large 1920×1080），
  行业约定 predictable，PowerToys 迁移用户零学习成本。
- 自定义 = 宽×高边界框，fit-inside 语义（同预设）。非法输入（≤0 / 超上限）→ 行内
  校验提示，应用禁用（沿 PowerRename 规则错误先例）。

### D3 计划与应用（Kit，ImageIO + FileManager，零 AppKit）

- `ResizePlanner.plan(files: [URL], spec: ResizeSpec) -> [ResizeItem]`——**读头不读全图**：
  `CGImageSourceCreateWithURL` + `CGImageSourceCopyPropertiesAtIndex` 取像素尺寸
  （大图解码零开销）；逐项产出 `(sourceURL, outputURL, sourceSize, targetSize, status)`。
  status ∈ `ready / noChange / unsupported / conflict / invalid`：
  - **fit-inside 计算**：`scale = min(boxW/w, boxH/h)`，**上限 1.0（绝不放大**——
    主代理裁决：A1 一致性 + AI 放大归 Upscaler；PowerToys 默认会放大到边界框，
    本模块有意不同，记 §7）。已符合或小于边界框 → `noChange`。
  - **源帧数 > 1（动图 GIF/APNG 等）→ `unsupported`** + 如实报告（不静默取首帧，
    避免无感知数据丢失）。
  - 解码属性缺失/为零/文件损坏读头失败 → `invalid`。
  - 输出路径 = 源目录 `<stem>-resized.<ext>`（扩展名随 D5 格式决策）；**磁盘已存在 →
    `conflict` 跳过不覆盖**（沿 PowerRename 冲突语义：大小写敏感感知卷判定）。
- `apply`：逐文件执行（`CGImageSourceCreateThumbnailAtIndex` 子采样解码路径——
  内存有界，100MP 大图不炸 RAM，主代理裁决）+ `CGImageDestinationCreateWithURL` 编码；
  部分失败不阻塞整批（逐项结果 + Logger 诚实记录）；成功项产出撤销记录 `[URL]`
  （生成的文件路径列表）。
- `undo(batch:)`：**删除本批生成的文件**；逐项存在性重检（不存在 → 跳过 + 报告，
  不伪造）；返回逐项结果。撤销槽仅最近一批（沿 PowerRename D5）。

### D4 预览与应用 UX

- 预览表实时重算（读头开销小，千文件内可忽略，无需 debounce——builder 定实现）。
  行状态着色/图标：ready / noChange（弱化）/ unsupported / conflict / invalid。
  ready 行显示「原 W×H → 目标 W×H」。
- **应用前确认**（沿先例）：确认对话框呈「将缩放 N 项，跳过 M 项
  （无变化 u / 动图 a / 冲突 c / 非法 i）」→ 确认才执行。
- 执行后**结果汇总**：成功/跳过/失败计数 + 失败原因摘要 + 「撤销上一批」按钮。
- **应用后状态（列表跟随磁盘现实，沿 PowerRename D4 裁决）**：apply 成功后行状态
  重置为可重新规划（源文件仍在磁盘，可再缩放——注意二次应用会因输出已存在而
  conflict，属诚实行为）；失败项如实留列。

### D5 格式、质量与方向（主代理裁决，owner 文档评审可否决）

- **格式**：keepOriginal（默认）/ JPEG / PNG 三选。keepOriginal 按源 UTType 重编码
  （ImageIO 支持的格式原样透传：JPEG/PNG/HEIC/TIFF/BMP/GIF 静图）。
- **质量**：JPEG 质量滑杆默认 90%，**仅对损出格式生效**（JPEG 输出、HEIC 源
  keepOriginal 重编码）；PNG 无损无质量项。
- **EXIF 方向烘入**：走 `kCGImageSourceCreateThumbnailWithTransform`（手机照片
  旋转语义正确——builder 对 SDK 头文件实证，沿 PowerRename T1 纪律）。
- **元数据不保留**（EXIF 拍摄参数/GPS 等剥离）：分享场景默认 + 实现最简 + UI 一行
  提示文案披露（A1 透明）；记 §7，未来候选「保留元数据」开关。

### D6 上线流水线（沿 PowerRename T5 全套先例）

模块 flip（TDD：ModuleRegistryTests planned 列表移除 + available 测试）→
`moduleWindowRouting["image-resizer"]` → `HANDBAR_OPEN_IMAGERESIZER` 钩子 →
冒烟用例（只写不跑，owner GUI 人工验收）→ xcstrings 新键
（`extractionState: "manual"`，干净基线纪律）→ 本地化门（116 → 估 ~146 键，
清单计划阶段钉死）+ 脚本单测门。

### D7 本地化（估 ~30 键，计划阶段钉死清单）

窗口标题、拖入提示、添加文件/选择文件夹、预设标签（小/中/大/自定义）、
宽高标签、格式选择（保持原格式/JPEG/PNG）、质量标签、后缀说明、
预览表头、行状态词（无变化/动图不支持/冲突/非法）、应用、确认文案、
结果汇总、撤销、空态、元数据剥离提示等。中英双语逐键过 `check_localization.py`。

## 4. 架构落点

```
Sources/HandyBarKit/ImageResizer/
  ResizeSpec.swift               —— 规格模型 + 校验（纯）
  ResizePlanner.swift            —— plan/apply/undo + ResizeItem/结果模型（ImageIO + FileManager，零 AppKit）
  ImageResizerController.swift   —— 状态机（文件列表/规格/计划/撤销槽，沿 PowerRenameController 同构）
Sources/HandyBar/ImageResizer/
  ImageResizerWindow.swift       —— SwiftUI 窗口内容（文件列表/规格输入/预览表/确认/汇总/撤销）
Sources/HandyBar/App/HandyBarApp.swift        —— Window scene + 接线（仅增）
Sources/HandyBar/App/HandyBarPanelView.swift  —— 路由 +1 行
Sources/HandyBarKit/Modules/BuiltInModules.swift —— image-resizer flip
Tests/HandyBarKitTests/ResizePlannerTests.swift   —— 临时目录 fixture 单测（程序化生成测试图片）
Tests/HandyBarKitTests/ModuleRegistryTests.swift  —— flip（TDD）
Sources/HandyBar/Resources/Localizable.xcstrings  —— +~30 键
UITests/HandyBarUITests/SmokeUITests.swift        —— IMAGERESIZER 用例（只写不跑）
```

零外涉：ColorPicker / Awake / PowerOCR / PowerRename / Upscaler / Settings / Sparkle
行为一行不动（上线流水线文件除外——沿用先例的仅增改动）。

## 5. 测试策略

**Kit 单测（核心，临时目录 fixture，程序化生成测试图片，无 TCC/AppKit 依赖）**：
- 尺寸数学：fit-inside 保比例（横图/竖图/方图）、预设边界框、自定义边界框、
  **已符合/小于边界框 → noChange（绝不放大）**、取整口径断言。
- 格式转换：keepOriginal（JPEG→JPEG/PNG→PNG/HEIC 源透传）、→JPEG、→PNG；
  输出 UTType 与像素尺寸断言；质量参数生效（损出格式）。
- **EXIF 方向烘入**：带 orientation=6 的 JPEG fixture → 输出宽高互换 + 无方向残留。
- **动图跳过**：多帧 GIF fixture → unsupported 状态 + 不产文件。
- conflict（磁盘已存在/大小写变体卷语义沿 PowerRename 先例）；invalid（损坏文件/
  零尺寸）；非图片文件（选文件夹混入 .txt）→ invalid。
- apply：全成功/部分失败（逐项结果 + 不阻塞）；undo：删除已生成文件/不存在跳过/
  批次不存在幂等。
- 模块 flip：`test_imageresizer_is_available_phase2`（沿 PowerRename flip 先例）。

**App 层**：build + build-for-testing 绿；冒烟用例只写不跑；
owner GUI 人工验收（拖拽/选夹/预览/确认/应用/撤销/冲突报告/动图报告/双语）。

## 6. 约束

- 部署目标 macOS 15.0（沿既有）；SwiftUI 窗口 + Kit 纯函数分层（沿先例）。
- **零新增权限**；无签名起步约束 → 禁一切扩展形态（D1 裁决的根据）。
- 零 Upscayl AGPL 污染（ImageIO 为 Apple 系统框架）；中英双语过本地化门；
  A1 诚实（失败/冲突/动图/非法全如实呈报，绝不伪造成功或静默吞错；元数据剥离
  必须 UI 披露）。
- Kit 零 AppKit（ImageIO/CoreFoundation + os Logger，沿先例）；xcstrings 干净基线纪律。

## 7. 已知限制（如实记录进文档与 UI 文案，不假装）

- **无 Finder 右键集成**：必须打开窗口手动添加文件（owner 范围裁决；Quick Action /
  FinderSync 为未来候选）。
- **绝不放大**：已符合或小于边界框的图 → noChange（与 PowerToys「放大到边界框」
  默认行为有意不同；AI 放大场景归 Upscaler）。
- **动图不支持**：多帧 GIF/APNG 跳过 + 报告（不静默取首帧）。
- **元数据不保留**：EXIF 拍摄参数/GPS 等剥离（方向烘入像素）；UI 提示披露。
- 百分比模式、替换原图、可配置后缀、「保留元数据」开关均为未来候选。
- 选文件夹不递归子目录（顶层常规文件）。
- 撤销仅会话内最近一批，重启失效；撤销删除不检测生成文件是否被手工修改过
  （存在即删——沿 PowerRename 撤销槽哲学的诚实边界，记档）。
- 二次应用同批文件会因输出已存在而全 conflict（诚实行为，非缺陷；改后缀/清旧输出
  后可再缩放）。
- 受保护目录（Desktop/Documents/Downloads）首次访问可能弹系统 TCC 提示——
  正常 macOS 行为，非本模块缺陷。
- **plan→apply 窄竞态（TOCTOU）**：计划之后、应用落盘前，输出路径若被外部创建，
  Finalize 覆盖而非重探测冲突——设计接受的不重探测语义（plan 期 conflict 检查为
  磁盘快照，见 ResizePlanner 注释留档）；落盘失败如实暴露。终审收口记录（裁决⑧）。
- **ready 行无显式状态词**：本地化键表无 ready 键；ready 行以「原W×H → 目标W×H」
  尺寸字符串 + 默认行色承载可应用语义（PowerToys 同类 UI 亦无，低敏）。
  终审收口记录（裁决⑪）。
- **跨模块复用键无编译期保护**：确认对话框 Cancel 与行尾删除 a11y label 复用
  `upscaler.action.cancel` / `upscaler.action.remove`；键若改名，UI 静默回落裸键串
  （不崩溃）。沿 PowerRename §7 同条，两模块共享。终审收口记录（裁决②⑩）。
- **批内输出名碰撞边缘**：同目录同词干不同扩展名的两个源（如 photo.jpg + photo.png）
  在显式选择输出格式（jpeg/png 归一）时映射同一 outputURL；plan 期 conflict 检查
  看不到批内兄弟项 → 双 ready → 应用顺序覆盖，汇总计 2 成功而磁盘 1 文件；撤销
  第二次如实报 not found。**无数据丢失（源完好）、输入面窄（需显式格式覆盖）**；
  批内 outputURL 去重（第二项 → conflict）为未来候选。终审新发现，收口记录（裁决⑫）。

## 8. Approaches（讨论记录）

**形态三选（owner 拍板 2026-12-18）**：
- **A 仅独立窗口（选定）**：沿 Upscaler/PowerRename 窗口先例，零新集成面，
  1–2 周估算成立，无签名约束下唯一可行路线。
- B 独立窗口 + NSServices Quick Action：声明式无需 extension target，但服务调用入参/
  跨进程通信新增安全面，+3–5 天——留后续迭代。
- C FinderSync 扩展：最重（独立 target + 沙盒 + 签名约束冲突），排除。

**输出语义三选（owner 拍板 2026-12-18）**：
- **A 后缀新文件（选定）**：非破坏性，撤销 = 删除已生成文件，零数据丢失风险，
  与 PowerRename 撤销槽先例同构。
- B 后缀 + 可选替换（带备份）：功能更全但危险代码路径 + 备份管理测试面翻倍——
  未来候选。
- C 仅覆盖原图：不可撤销有数据丢失风险，排除。

**缩放语义（主代理裁决，文档评审可否决）**：
- **A fit-inside + 绝不放大（选定）**：A1 一致性（假放大 = 无意义插值）+ 模块边界
  清晰（放大归 Upscaler）+ noChange 天然覆盖「仅缩放较大图片」需求。
- B fit-to-box 会放大（PowerToys 默认）：与 Upscaler 职责重叠，插值放大质量差，排除。

**解码路径（主代理裁决）**：
- **A thumbnail/子采样路径（选定）**：`CGImageSourceCreateThumbnailAtIndex` 内存有界，
  100MP 大图安全；方向烘入经 `WithTransform` 一键正确。
- B 全图解码 + CGBitmapContext 缩放：RAM 风险 + 方向手工处理，排除。

**动图处理（主代理裁决，最小集哲学）**：
- **A 跳过 + 如实报告（选定）**：零隐藏数据丢失；逐帧缩放为未来候选。
- B 静默取首帧：无感知数据丢失，违反 A1，排除。
- C 逐帧缩放：编码复杂度/测试面显著增加，1–2 周估算作废，排除出 v1。

## 9. 留给 builder 的决策

- SwiftUI 具体布局（规格区/预览表分区、状态行视觉编码）、拖拽区视觉、
  确认对话框形态、结果汇总呈现（沿 PowerRename 窗口已验证模式任选直接方案）。
- NSOpenPanel 是否按图片 UTType 过滤（提议：是——`public.image` 家族；非图片文件
  混入选文件夹时按 invalid 行处理）。
- 尺寸取整口径（floor 保不超框 vs round——提议 floor，钉死进测试）。
- 质量滑杆范围/步进 UI、预设标签精确文案。
- EXIF orientation 烘入的测试断言方式（SDK 头文件实证后定）。
- 动图 fixture 生成方式（ImageIO 多帧编码 or 最小二进制 fixture）。
- 测试图片生成 harness（setUp 程序化编码小尺寸 PNG/JPEG/HEIC/多帧 GIF）。
- 模块 category 是否从占位 `.productivity` 调整为 `.utilities`（与 Upscaler 图片
  工具同类对齐；cosmetic，随 flip 一并定）。
- 窗口默认尺寸微调（提议 720×540 沿先例）。