# HandyBar Phase 2 · 地基⑤ 设计：ColorPicker 取色器（A 级模块第二个）

> 2026-12-16 · 状态：**已批准（owner，2026-12-16）** · 分支：`phase2-colorpicker`（自 main `a3df7ca`）
> 上游决策：roadmap「⑤ A 级模块自 awake 起逐个上线」（主设计文档 §5.2 Phase 2 表：awake → **ColorPicker** → PowerOCR → …）；
> owner 拍板（2026-12-16）：**形态 A 全局热键 + 准星取色**（PowerToys 同款）· **范围 B 标准档**（取色 + 复制 + 历史调色板）。

## 1. 背景与定位

ColorPicker 是路线图指定的第二个 A 级模块。macOS 等价物是 Digital Color Meter / PowerToys ColorPicker——
差异化定位（可行性评估 §3.3）：**热键随叫随到 + 取完即走**，窗口式调色板只承担历史回看，
不与系统 Digital Color Meter 拼全功能。

关键前置事实：**读屏幕像素必须「屏幕录制」权限（TCC）**——HandyBar 迄今零权限摩擦记录的第一个破例。
权限引导（首用检测 → 诚实报错 → 一键跳系统设置）是本模块的一等公民，且 Screen Recording 授权后
**需重启 app 生效**（系统行为，如实写进文案，见 §8）。

## 2. 目标 / 非目标

**目标**：
- G1 全局热键（默认 `⌥⇧C`，固定不可自定义——B 档排除设置债）唤出取色模式：
  鼠标变准星 + 放大镜 loupe，任意位置点击 → 色值入剪贴板（`#RRGGBB`）+ 记入历史；ESC 或右键取消。
- G2 历史调色板：独立小窗（同 awake 模式），最近 32 色块，点击重复制、可清空；重启保留。
- G3 权限引导：无权限时点击取色 → 诚实错误 + 引导去系统设置授权（重启提示如实）。
- G4 模块行 planned → available，菜单面板 + 冒烟钩子走既有上线流水线。

**非目标**：
- 自定义热键、复制格式选择（hex/rgb/hsl）、HSB/HSL 面板、色彩和谐工具、调色板导出/导入——留给用户开口后。
- 不做菜单栏图标状态（无常驻状态，无图标切换需求；模块行图标用 SF Symbol `eyedropper`）。
- 不追求像素级 loupe 调优（缩放倍率/尺寸 builder 定，不设为验收门槛）。
- 不动 Upscale/perf/设置窗口（SettingsStore 零改动——历史存储不进 SettingsStore，见 D3）。

## 3. 决策

### D1 交互链路（形态 A）

1. app 启动时 Carbon `RegisterEventHotKey` 注册 `⌥⇧C`（Carbon 热键**无需** Accessibility/输入监控权限；
   键位计划阶段核对无冲突）。热键触发 → **先跑权限 preflight**（builder check 裁决：无权限时热键即拦截，
   不进覆盖层——比「点击时才报错」少一层误导；G3 语义不变，报错面 = NSAlert：错误文案 + 「去系统设置」
   + 「取消」两按钮，覆盖层不出现）→ 有权限才进入取色模式。
2. 取色模式 = 全屏透明覆盖窗（每屏一个，覆盖所有显示器）+ 系统准星光标 + loupe（光标周围放大像素 + hex 实时文本）。
3. 左键点击 → 取该点像素 → hex 入剪贴板 + 历史 → **退出取色模式**（取完即走，PowerToys 语义）。
4. ESC / 右键点击 → 取消退出，不记历史。
5. 多显示器：覆盖窗覆盖全部屏幕；从光标所在屏幕取像素。取色模式期间热键挂起（防重入）。

### D2 像素捕获：ScreenCaptureKit + 协议缝（Kit 可测）

- 真实实现 `SCScreenCaptureEngine`：**SCScreenshot**（macOS 15 API，目标机 15.x 匹配，无需常驻 SCStream）
  截取光标周围小区域 → 读单像素。loupe 与点击取色共用同一次捕获（省一次截屏开销）。
- **权限探测**：`CGPreflightScreenCaptureAccess()` 布尔查询可注入、可单测；被拒 → `ColorPickerError.permissionDenied`
  （A1 诚实错误，绝不伪造色值）。引导动作：`NSWorkspace.open` 系统设置「隐私与安全性 → 屏幕录制」面板。
- **测试缝**（沿 AwakeEngine 先例）：Kit 定义 `ColorCaptureEngine` 协议 + `MockColorCaptureEngine`；
  控制器只依赖协议。**接口按 loupe 共用捕获需求定为主区域捕获**（builder check 修正——单像素协议喂不了 loupe）：
  `func captureRect(_ rect: CGRect, screen: Int) -> CapturedRegion?` + `var isAuthorized: Bool`；
  `CapturedRegion` 携带 RGBA 缓冲 + 尺寸 + 捕获原点，loupe 图像与点击像素都由同一份缓冲**纯派生**
  （派生函数进 Kit，可单测）。Kit 层颜色用自绘 `RGBA` 结构（hex 转换纯函数化可单测）。

### D3 历史：ColorHistoryStore（Kit，UserDefaults 注入）

- 沿 SettingsStore 先例：`UserDefaults` 构造注入（测试用 suite）；**不进 SettingsStore**（非用户偏好，
  是模块数据；避免设置窗口出现取色器段落——B 档不背设置面）。
- 语义：上限 32、最新在前、**同值去重置顶**（重复取同色不膨胀历史）、清空幂等；
  持久化编码简单（hex 字符串数组，JSON）。
- 调色板窗口 `Window(id: "color-picker")`：色块网格（点击 = 重复制 + 轻微视觉确认）、清空按钮、空态文案。
  复制成功反馈沿系统剪贴板静默语义 + 色块高亮闪烁（不弹 toast——无新增键）。

### D4 上线流水线（沿 awake 全套先例）

- `ColorPickerModule` planned → available；面板行打开调色板窗口；
  `HANDBAR_OPEN_COLORPICKER=1` 冒烟钩子（与 `HANDBAR_OPEN_AWAKE` 同模式）；
  UI 冒烟用例只写不跑（owner GUI 会话人工验收，既知模式）。
- 无菜单图标状态 → `HandyBarApp` 只加路由 + 热键注册，不加图标切换。

### D5 本地化（估 ~12 键，计划阶段钉死清单）

调色板窗口标题、清空按钮、空态、权限引导（错误文案 + 引导按钮 + 重启提示）、取色模式提示（可选）。
沿双语硬门 + `extractionState: "manual"` 手工键惯例；键数 84 → ~96。

## 4. 架构落点

| 文件 | 角色 | 先例 |
|---|---|---|
| `HandyBarKit/ColorPicker/ColorCaptureEngine.swift` | 协议 + `RGBA` + `ColorHex`（hex 转换纯函数）+ 错误枚举 | `AwakeEngine.swift` |
| `HandyBarKit/ColorPicker/MockColorCaptureEngine.swift` | 测试实现 | `MockAwakeEngine.swift` |
| `HandyBarKit/ColorPicker/ColorHistoryStore.swift` | 历史上限/去重/清空/持久化 | `SettingsStore.swift` |
| `HandyBarKit/ColorPicker/ColorPickerController.swift` | @MainActor 状态机：取色模式生命周期、点击/取消、权限拒绝路径 | `AwakeController.swift` |
| `Sources/HandyBar/ColorPicker/SCScreenCaptureEngine.swift` | 真捕获（app target，TCC 面） | `IOPMAwakeEngine.swift` |
| `Sources/HandyBar/ColorPicker/HotKeyRegistrar.swift` | Carbon RegisterEventHotKey 薄封装 | （新，薄） |
| `Sources/HandyBar/ColorPicker/PickerOverlayWindow.swift` | 准星覆盖窗 + loupe | （新） |
| `Sources/HandyBar/ColorPicker/ColorPaletteWindow.swift` | 历史调色板窗口 | `AwakeWindowView.swift` |
| app 接线（App/PanelView/BuiltInModules） | 路由/热键注册/模块 available | awake 同款 |

## 5. 测试策略

| 层 | 内容 |
|---|---|
| `ColorPickerControllerTests`（Mock 引擎） | 热键进入/退出取色模式；**preflight 被拒 → 不进覆盖层 + 报错不伪造**；点击 → 复制调用 + 历史入册 + 自动退出；ESC/右键取消不入册；重入防护 |
| `ColorHistoryStoreTests`（注入 suite UserDefaults） | 上限 32 截断；最新在前；同值去重置顶；清空幂等；重启（新实例）保留 |
| `ColorHexTests` | RGBA → `#RRGGBB` 纯函数边界（0/255、单通道、越界钳制裁决） |
| `ModuleRegistryTests` | color-picker planned → available 钉 |
| 本地化 | 新增键双语全绿（`check_localization.py`） |
| UI | `HANDBAR_OPEN_COLORPICKER` 冒烟用例（只写不跑）；**权限流与热键实感 = owner GUI 会话验收**（TCC 无法自动化） |

捕获 API 无 live 冒烟测试（权限 + GUI 会话前提不可单测环境复现；IOPM 式 live() 先例不适用——如实记录，权限路径由 owner 验收覆盖）。

## 6. 约束

- macOS 15.x / M2 Max 目标机；SCScreenshot 为 15.0+ API。**部署目标随本模块提到 15.0**
  （owner 拍板 2026-12-16：`project.yml` `MACOSX_DEPLOYMENT_TARGET` 14.0 → 15.0 + xcodegen 重生成；
  CI runner 已是 macos-15，无兼容负担。放弃 14.x 支持为已知代价）。
- Screen Recording TCC：首个需要用户授权的模块；授权后需重启 app（系统行为）。
- 本地化双语硬门；零 AGPL 污染（Carbon/SCK/Vision 皆系统框架，全自写）。
- owner 停止点照旧：设计批准 → 计划批准 → 合并/push 批准。

## 7. 已知限制（如实记录进文档与 UI 文案，不假装）

1. **首用需授权 + 重启**：屏幕录制权限授予后系统要求 app 重启才生效——引导文案如实写明。
2. **DRM/安全内容取不到**：受保护视频窗口等区域截出来是黑的——系统行为。
3. **热键固定**：`⌥⇧C` 不可自定义（B 档裁决）；与其他 app 冲突时无法让位——如遇冲突计划阶段换键。
4. **历史仅本机内存 + UserDefaults**：无跨设备同步、无导出。
5. **hex 为原始像素值**（owner 拍板：展示原始值）：P3 屏上取到的是屏幕实际字节，**不做 sRGB 转换**
   （PowerToys 同语义）。跨屏/跨色彩空间数值可能不同——如实记录，与 Digital Color Meter 的显式色彩空间选项相区别。

## 8. Approaches（讨论记录）

- **形态 A 全局热键 + 准星**（owner 选定）vs **B 窗口式调色板**：A 是 ColorPicker 的灵魂形态，B 是 A 的子集
  （反向补窗口才难）；A 代价 = TCC 权限引导首次引入，owner 知情同意。
- **范围 B 标准**（owner 选定）vs A 极简（无历史，取完即丢）vs C 全量（自定义热键/多格式/设置）：
  历史是取色第二刚需；C 的设置面违背 Phase 2 不背设置债哲学。
- **loupe 放大镜**（builder 裁决纳入）：PowerToys/数字color meter 的标志性体验，「对准那个像素」靠它；
  与点击取色共用一次捕获，增量成本低。不设为验收门槛（D 档调优）。

## 9. 留给 builder 的决策

- 覆盖窗具体形态（每屏一窗 vs 单窗跨屏几何）、loupe 倍率/尺寸、色块网格列数、
  `⌥⇧C` 冲突核对结果、hex 大写/小写、清空是否二次确认（倾向不确认——32 条轻数据）。

## 10. 实施记录（2026-12-16 回填）

**交付**：T1-T6 全部完成。部署目标 14.0 → 15.0（owner 拍板）；Kit 协议层
（RGBA/ColorHex/CapturedRegion/引擎协议 + Mock）、ColorHistoryStore（32 上限/去重置顶/
清空/UserDefaults 持久化）、ColorPickerController（preflight 拦截/提交/取消状态机）；
app 侧 SCScreenCaptureEngine + Carbon 热键 ⌥⇧C + 准星覆盖窗（loupe）；接线全套
（调色板窗口/路由/`HANDBAR_OPEN_COLORPICKER` 钩子/模块 available/UI 冒烟只写/本地化 7 键）。

**本地化**：84 → 91 键（+7：权限引导 3 键 + 模式提示 + 调色板清空/空态 + 窗口标题；
`extractionState: "manual"`；双语硬门 `check_localization.py` OK: 91）。

**与设计/草图的偏差（如实记录）**：

1. 真类名 **`SCScreenshotManager`**（草图所称 "SCScreenshot" 类不存在）；区域截图便捷 API
   `captureImage(in:)` 实为 **macOS 15.2+**（§D2/§6 所称 "15.0+ API" 系笔误）→ 主路径加
   availability 守卫，15.0/15.1 走 filter+sourceRect 回退；owner 机 15.8.3 → 主路径生效。
2. **递延项**：回退路径 sourceRect 坐标空间假设（文档 "points in the display's logical
   coordinate system" 按 CG 全局点解读）**headless 不可验证**——仅影响 15.0/15.1 机器的
   多屏取色，owner 机不走此路径；已在 `SCScreenCaptureEngine.captureViaFilterAPI` 注释记录。
3. 热键/覆盖层回调经 `MainActor.assumeIsolated` 桥接 actor 隔离（Carbon/AppKit 主线程派发
   保证，T5 线程模型记录；非 Task hop——热键→覆盖层须同步）。热键注册于 app 启动
   （会话对象随 `HandyBarApp.init` 创建）。
4. 调色板重复制与控制器 copy 闭包共用单一粘贴板写入路径（`ColorPickerSession.copyToPasteboard`；
   Kit copy 闭包私有且冻结）+ `ColorHex.string` hex 单一出处。色块网格列数 builder 裁决：
   adaptive 最小 76pt（默认窗宽恰 4 列）。
5. 清空按钮仅在有条目时出现（幂等语义不变；§9「无二次确认」裁决落地——无确认对话框）。
6. UI 冒烟用例只写不跑（既知模式——owner GUI 会话人工验收）。

**验证**（2026-12-16，本机）：`xcodegen generate` + build SUCCEEDED（零新警告）；全量
HandyBarKitTests **120 执行 / 1 设计内跳过 / 0 失败**（含 CoreML 重测试；24MP 内存
2.48GB < 4.5GB 门）；`check_localization.py` OK: 91；`python3 -m unittest discover
-s Tests/Scripts` 103 OK；UI 冒烟用例只写不跑（target 编译面经 DerivedData 符号+时间戳
物证）。TCC/热键实感/覆盖窗事件投递 = owner GUI 验收（清单见 task-6 报告）。