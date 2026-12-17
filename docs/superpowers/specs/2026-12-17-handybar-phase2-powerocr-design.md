# HandyBar Phase 2 · 地基⑥ 设计：PowerOCR 屏幕文字识别（A 级模块第三个）

> 2026-12-17 · 状态：**owner 批准（2026-12-17）**（builder check 2026-12-17 已完成：Q1 识别中反馈 = owner 拍板 B；Q2 覆盖窗自捕获排除 / Q3 面板无图标 = 主代理裁决回填） · 分支：`phase2-powerocr`（自 main `078a7a6`）
> 上游决策：roadmap「⑥ A 级模块逐个上线」（主设计文档 §5.2 Phase 2 表：awake → ColorPicker → **PowerOCR（Vision）** → …）；
> owner 拍板（2026-12-17）：**反馈形态 (b) 复制 + 文本历史窗口**（镜像 ColorPicker 调色板模式）· **approach A 独立框选覆盖窗 + 模式复用**（ColorPicker 现有代码不重构）。

## 1. 背景与定位

PowerOCR 是路线图指定的第三个 A 级模块。macOS 等价物是 PowerToys PowerOCR——
差异化定位（沿可行性评估 §3.3）：**热键随叫随到 + 框选即识别即复制**，文本历史窗口只承担
回看/重复制，不与任何 OCR 全家桶拼编辑功能。

关键技术选型（主设计文档已点名 **Vision**）：`VNRecognizeTextRequest` 端上识别——
**零模型下载、零模型管线**（不像放大器要走 fetch/convert/parity 那套），zh-Hans + en 中英混排
原生支持，贴合项目双语定位。Vision 本身**无权限需求**；图像来源复用 ColorPicker 已验证的
SCScreenCaptureEngine（屏幕录制 TCC 权限 ColorPicker 已引入系统登记，本模块**零新增权限摩擦**）。

## 2. 目标 / 非目标

**目标**：
- G1 全局热键（`⌥⇧O`，固定不可自定义——沿 B 档不背设置债哲学）唤出框选模式：
  全屏覆盖 + 十字光标，**拖拽框选区域** → 松开 → **识别中态**（覆盖窗驻留 + 轻提示）→
  Vision 识别 → 合并文本入剪贴板 + 记入历史 → 关窗退出取词模式（识别完即走，PowerToys 语义）。
  ESC / 右键取消。
- G2 文本历史：独立小窗（镜像调色板模式），最近 32 条，点击重复制、可清空；重启保留。
- G3 权限 preflight：无录屏权限时热键即拦截 + NSAlert 诚实引导（沿 ColorPicker D1 裁决，
  文案可复用/微调）；绝不伪造识别结果（A1）。
- G4 模块行 `power-ocr` planned → available，菜单面板 + 冒烟钩子走既有上线流水线。

**非目标**：
- 自定义热键、OCR 语言设置项、识别结果编辑/翻译、表格/公式结构化识别、批量 OCR——留给用户开口后。
- 不做菜单栏图标状态，**模块行也不加图标**——面板行是纯标题（与 upscaler/awake/color-picker 一致，
  `ModuleRowView` 无图标槽）；`text.viewfinder` 仅作模块身份元数据，不进 UI 渲染。
- 不动 ColorPicker/Awake/Upscaler 任何现有行为（唯一例外见 §3 D6 热键泛化）。
- 不动 Upscale/perf/设置窗口（历史存储不进 SettingsStore——沿 ColorPicker D3 裁决）。

## 3. 决策

### D1 交互链路（形态沿 PowerToys：热键 + 框选）

1. app 启动时 Carbon 热键注册 `⌥⇧O`（`kVK_ANSI_O = 0x1F` + optionKey|shiftKey；计划阶段核对无冲突）。
   热键触发 → **先跑录屏权限 preflight**（沿 ColorPicker D1：无权限时热键即拦截，不进覆盖层，
   NSAlert 错误文案 + 「去系统设置」+ 「取消」）→ 有权限才进入框选模式。
2. 框选模式 = 全屏半透明覆盖窗（每屏一个，覆盖所有显示器）+ 系统十字光标。
3. **拖拽**画出选区矩形 → 松开 → 进入**识别中态**（3a）→ 捕获该矩形 → Vision 识别 →
   文本入剪贴板 + 历史 → 关窗退出框选模式。
4. ESC / 右键点击 → 取消退出，不识别、不记历史。
5. **最小拖拽阈值**（builder 定值，量级 ~8pt）：低于阈值视为误触/取消，不识别。
6. **识别中态**（owner 拍板 2026-12-17，builder check Q1）：松手到识别完成之间覆盖窗**不关**——
   选区旁显示轻量「识别中…」提示（延迟 ~300ms 才显示，避免快识别时一闪——延迟值 builder 定）；
   热键重入在此态全程拦截；识别结束（含无文本路径）→ 关窗。识别中 ESC → 取消（不复制不入册，
   立即关窗；识别结果迟到丢弃）。
7. 多显示器：覆盖窗覆盖全部屏幕；选区坐标经 CG 全局坐标系换算（沿 ColorPicker
   `OverlayCoordinates` 三坐标系模式：视图 → AppKit 全局 → CG 全局，翻转锚定主显示器）。
   选区跨屏时以**选区起点所在屏幕**为捕获屏（单屏一次捕获，避免跨屏拼图——如实记录限制 §7.1）。
8. 框选模式期间热键挂起（防重入，沿 ColorPicker 语义）。

### D2 捕获与识别：复用捕获引擎 + Vision 协议缝（Kit 可测）

- **捕获零新代码**：复用 Kit `ColorCaptureEngine` 协议（`captureRect(x:y:width:height:screen:)`
  → `CapturedRegion` RGBA 缓冲）与 app 侧 `SCScreenCaptureEngine` 实现。协议名带 "Color" 系
  ColorPicker 时代历史命名，语义本就通用（矩形捕获 → 像素缓冲）；**改名会触碰 ColorPicker
  代码，违反 approach A，递延**（记入已知债务 §7.6）。
- **测试缝**（沿 ColorCaptureEngine 先例）：Kit 定义 `OCREngine` 协议 + `MockOCREngine`；
  控制器只依赖协议。形态：`func recognize(_ image: CGImage) throws -> String`（或等价签名，
  计划阶段按 SDK 核实定稿）+ 错误枚举（识别失败/无文本，A1 诚实错误）。
- **像素 → CGImage**：`CapturedRegion`（行主序 RGBA）→ CGImage 的纯函数进 Kit，可单测
  （位图上下文构造；字节序/预乘语义以 Vision 实际接受为准，计划阶段 SDK 核实）。
- **Vision 实现**（app target）：`VNRecognizeTextRequest`，`recognitionLanguages = ["zh-Hans", "en"]`、
  `recognitionLevel = .accurate`、`usesLanguageCorrection = true`（细节计划阶段 SDK 核实——
  沿 SCScreenshot 15.2+ 教训：**头文件为准，不凭记忆**）。
- **文本合并**：识别结果逐行合并（行序 = Vision 返回顺序），行间 `\n`；合并后仅空白 →
  视为「无文本」：不复制、不记历史、日志后关窗（A1：绝不写空串进剪贴板）。
- **失败语义**：捕获失败/识别抛错/无文本 → Logger 如实记录 + 关窗，界面无任何反馈
  （沿取色诚实失败先例）。
- **覆盖窗任务强制第一步（SDK 核实，builder check 提出）**：覆盖窗自身的压暗/选区矩形渲染
  **绝不能进入它触发的捕获**——naive「所见即所捕」会把压暗像素喂给 Vision，OCR 输入被静默降级
  （识别出暗字/漏字）。ColorPicker 无此问题（覆盖窗全透明 + loupe 画在捕获区外），PowerOCR 的
  反馈绘制必然压在捕获矩形上。候选路径（头文件核实后择一，记录进实施记录）：
  ① `NSWindow.sharingType = .none`（需核实 `SCScreenshotManager.captureImage(in:)` 是否尊重）；
  ② `SCContentFilter.excludingWindows`（若便捷 API 不暴露 filter 选项则需换路径）；
  ③ 捕获前隐藏/去压暗覆盖窗、捕获后恢复（需评估可见闪烁）。**此项是正确性问题，不是视觉调优**。

### D3 历史：TextHistoryStore（Kit，UserDefaults 注入，镜像 ColorHistoryStore）

- 沿 ColorHistoryStore 全套语义：@MainActor ObservableObject、`UserDefaults` 构造注入（测试 suite）、
  上限 32、最新在前、**同文本去重置顶**（精确字符串相等）、清空幂等、任何变更立即持久化。
- 持久化编码：JSON 字符串数组，UserDefaults key `powerocr.history`；防御解码沿先例
  （缺失/非 JSON → 空，绝不 crash；解码时同步去重 + 截断）。
- **不进 SettingsStore**（模块数据而非用户偏好——沿 D3 先例裁决）。
- 历史窗口 `Window(id: "power-ocr")`：文本条目列表（截断预览显示，**重复制完整原文**）、
  点击 = 重复制 + 视觉确认（沿调色板高亮语义，不弹 toast）、清空按钮仅有条目时出现、空态文案。
  窗口形态/尺寸 builder 定（调色板先例 360×420 网格；文本列表建议更窄高或同宽，计划阶段定）。

### D4 上线流水线（沿 awake/ColorPicker 全套先例）

- `PowerOCRModule`（已在 `BuiltInModules`，id `power-ocr`，planned）→ available；
  面板行打开文本历史窗口；`HANDBAR_OPEN_POWEROCR=1` 冒烟钩子（沿 `HANDBAR_OPEN_COLORPICKER` 模式）；
  UI 冒烟用例只写不跑（owner GUI 会话人工验收，既知模式）。
- app 接线：`PowerOCRSession`（镜像 `ColorPickerSession`：热键 → preflight → 覆盖窗 → 复制闭包
  单一写入路径）+ 路由 + 钩子。
- 无菜单图标状态 → 不加图标切换。

### D5 本地化（估 ~8 键，计划阶段钉死清单）

历史窗口标题、清空按钮、空态、**识别中提示**、（如需）权限引导文案复用/微调、模式提示（可选）、
模块标题键已存在（planned 期已入库，核对即可）。沿双语硬门 + `extractionState: "manual"`
手工键惯例；键数 91 → ~99。

### D6 热键注册器泛化（approach A 的唯一共享文件改动）

`HotKeyRegistrar` 现硬编码 ⌥⇧C（`kVK_ANSI_C` + signature "HBPK" + id 1）。泛化为实例配置
（keyCode/modifiers/signature/id 参数化），ColorPicker 会话行为保持字节级不变
（同一组合、同一 handler 语义）；PowerOCR 挂第二实例（⌥⇧O，新 signature/id）。
Carbon 头文件约束照旧：同 app 内同组合唯一、主线程安装/卸载、幂等 uninstall。
**这是「ColorPicker 代码一行不动」裁决的唯一例外**——参数化改动小、可 review、
ColorPicker 侧调用点仅构造参数变化；owner 已在 approach A 知情。

## 4. 架构落点

| 文件 | 角色 | 先例 |
|---|---|---|
| `HandyBarKit/PowerOCR/OCREngine.swift` | 协议 + 错误枚举 + CapturedRegion→CGImage 纯函数 | `ColorCaptureEngine.swift` |
| `HandyBarKit/PowerOCR/MockOCREngine.swift` | 测试实现 | `MockColorCaptureEngine.swift` |
| `HandyBarKit/PowerOCR/TextHistoryStore.swift` | 32 上限/去重置顶/清空/持久化 | `ColorHistoryStore.swift` |
| `HandyBarKit/PowerOCR/OCRPickerController.swift` | @MainActor 状态机：框选生命周期、提交/取消、preflight、重入防护 | `ColorPickerController.swift` |
| `Sources/HandyBar/PowerOCR/VisionOCREngine.swift` | Vision 真识别（app target） | `SCScreenCaptureEngine.swift` |
| `Sources/HandyBar/PowerOCR/RegionSelectOverlayWindow.swift` | 框选覆盖窗（拖拽选区，无 loupe） | `PickerOverlayWindow.swift`（模式复用） |
| `Sources/HandyBar/PowerOCR/TextHistoryWindow.swift` | 文本历史窗口 | `ColorPaletteWindow.swift` |
| `Sources/HandyBar/ColorPicker/HotKeyRegistrar.swift` | **泛化**（D6，唯一共享改动） | — |
| app 接线（App/PanelView/BuiltInModules） | 路由/热键注册/模块 available/钩子 | ColorPicker 同款 |

捕获引擎（`ColorCaptureEngine` 协议 + `SCScreenCaptureEngine`）**零改动复用**。

## 5. 测试策略

| 层 | 内容 |
|---|---|
| `OCRPickerControllerTests`（Mock 引擎） | 热键进入/退出框选模式；**preflight 被拒 → 不进覆盖层 + 报错不伪造**；拖拽提交 → 复制调用 + 历史入册 + 自动退出；**识别中态：重入拦截、ESC 取消不提交、识别结束关窗（含有文本/无文本两路径）**；ESC/右键取消不入册；**无文本（空白结果）不入册不复制**；重入防护；最小阈值以下视为取消 |
| `TextHistoryStoreTests`（注入 suite UserDefaults） | 上限 32 截断；最新在前；同文本去重置顶；清空幂等；重启（新实例）保留；防御解码 |
| `CapturedRegionToCGImageTests` | 像素缓冲 → CGImage 纯函数：尺寸/字节序/空区域边界 |
| `ModuleRegistryTests` | power-ocr planned → available 钉 |
| 本地化 | 新增键双语全绿（`check_localization.py`） |
| UI | `HANDBAR_OPEN_POWEROCR` 冒烟用例（只写不跑）；**热键/框选/Vision 实感 = owner GUI 会话验收** |

Vision 识别质量无 headless 自动门（合成文字图渲染在 CI 不可靠）——识别正确性由 owner
GUI 验收覆盖（中英各取一段），如实记录。

## 6. 约束

- macOS 15.x / M2 Max 目标机；部署目标已随 ColorPicker 提到 15.0，本模块不再动。
- 屏幕录制 TCC：权限已随 ColorPicker 引入；preflight 拦截 + 诚实引导沿既有文案。
- 本地化双语硬门；零 AGPL 污染（Carbon/SCK/Vision 皆系统框架，全自写）。
- owner 停止点照旧：设计批准 → 计划批准 → 合并/push 批准。

## 7. 已知限制（如实记录进文档与 UI 文案，不假装）

1. **跨屏选区只取起点屏**：选区横跨多显示器时仅捕获起点所在屏幕的部分——系统单次捕获语义，
   如实记录（PowerToys 同款限制的等价物）。
2. **DRM/安全内容识别不到**：受保护视频窗口等区域截出来是黑的/无文字——系统行为。
3. **识别质量非 100%**：手写体/低对比度/艺术字可能漏识别——Vision 能力边界，不假装。
4. **热键固定**：`⌥⇧O` 不可自定义；与其他 app 冲突时无法让位——如遇冲突计划阶段换键。
5. **历史仅本机**：UserDefaults，无跨设备同步、无导出；文本**完整原文**入历史（显示截断仅 UI 层）。
6. **命名债务**：`ColorCaptureEngine` 协议名带 Color 但语义通用（D2）——改名递延，不触碰 ColorPicker。

## 8. Approaches（讨论记录）

- **反馈形态**：(a) 静默复制 + 系统通知 vs **(b) 复制 + 文本历史窗口（owner 选定）** vs (c) 就地预览小窗。
  (a) 需首次引入通知权限基建（项目零先例）+ LSUIElement 通知授权摩擦；(c) 建窗最重且与剪贴板重复；
  (b) 模式已验证、零新增权限、历史文本对 OCR 比重复制颜色更实用。
- **实现路线**：**A 独立框选覆盖窗 + 模式复用（owner 选定）** vs B 抽共享区域选择组件 vs C 无覆盖窗（文件/整屏 OCR）。
  B：点取 vs 框选交互差异大，可共享的只剩面板脚手架，却要拿刚过七轮验收的 ColorPicker 冒回归险；
  C 不是 roadmap 点名的 PowerToys 行为。A 的唯一共享改动 = 热键注册器泛化（D6）。
- **交互 = 拖框选**（vs ColorPicker 点取）：PowerToys PowerOCR 行为；捕获引擎 `captureRect`
  本就收任意矩形，拖框只是传更大的盒子。覆盖窗新写（无 loupe/hex，比取色覆盖窗简）。

## 9. 留给 builder 的决策

- 覆盖窗视觉（压暗程度、选区矩形样式、光标形态）、最小拖拽阈值定值、**「识别中」提示延迟值
  （~300ms 量级）**、历史窗口尺寸/列表行样式/截断策略、Vision 参数细节（SDK 核实后）、
  CGImage 字节序/预乘语义（SDK 核实后）、覆盖窗自捕获排除路径择一（D2 强制第一步）、
  `⌥⇧O` 冲突核对结果、权限引导文案是否复用 ColorPicker 键还是新增（以键数最省为准）。