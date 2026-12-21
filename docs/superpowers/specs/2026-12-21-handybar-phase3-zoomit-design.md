# HandyBar Phase 3 · ⑬ ZoomIt（屏幕放大 + 标注）设计

> 上游决策：roadmap §5.5 Phase 3 B 级模块；⑫ Quick Look 跳过（owner 2026-12-21，
> QLGenerator 系统扩展形态依赖签名基建，发布基建后可重启）→ ⑬ ZoomIt 开工。
> 本文 = ⑬。状态：**owner 已批准（2026-12-21）**（builder check 已完成 2026-12-21，
> 3 问裁决已并入）。

## 1. 意图与为什么

演示 / 讲解时需要把屏幕某区域放大并就地标注。PowerToys ZoomIt（Sysinternals ZoomIt
移植）= 屏幕放大 + 标注，是演示场景的高频小工具。项目基建全齐：Carbon 全局热键
（×3 实例）、SCScreenshotManager 全屏捕获（ColorPicker/PowerOCR 在用，录屏 TCC 流已有）、
全屏覆盖 NSPanel（×3 先例）。**与 MouseUtils 不同：ZoomIt 需屏幕录制 TCC**（捕获必需，
沿 ColorPicker/PowerOCR 既有权限流，非新增权限面）。

## 2. Owner 决策记录

- 2026-12-21：owner 拍板跳过 ⑫ Quick Look；⑬ ZoomIt 为 roadmap 下一项。
- **v1 范围** = owner 裁决（controller 三路呈报）：**B = 放大 + 基础标注**
  （画笔/箭头/矩形 + 清除）。A 纯放大（无标注）/ C PowerToys 全对齐（含实时字幕/
  录制/休息定时器）未选。
- **退场** = owner 裁决：**B = 瞬态 + 复制到剪贴板**（不存盘）。A 纯瞬态 / C 复制+
  保存文件未选。
- **交互** = owner 裁决：**B = 鼠标为主 + 提示条**（滚轮缩放、拖拽标注、按键辅助）。
  A 纯键盘 / C 悬浮工具栏未选。
- **触发 / 标注参数 / 多屏 / 放大起点** = controller 提议，owner「无异议」（2026-12-21）：
  - 触发：面板按钮 + 全局热键 **⌥⇧Z**（id 4，签名 "HBZI"）→ **标准 BuiltInModule**
    （同 MouseUtils「面板按钮 + 热键 + 覆盖窗」三件套形态；修正此前「非面板模块」判断）。
  - 标注参数：固定高可见色 + 固定线宽，**无撤销、无橡皮，仅清除全部**（C 键）。
  - 多屏：放大**触发时光标所在显示器**。
  - 放大起点：**全屏捕获**（非选区）——按热键即放大当前整屏冻结画面。
- **初始缩放状态** = owner 裁决（builder check Q1，controller 两路呈报）：**A = 入场
  即朝光标放大**——按下热键/点「开始放大」当下即放大到光标处的默认倍率（**钉 2x**），
  再滚轮微调/平移（PowerToys ZoomIt 式入场语义）。B 先 1x 原样整屏未选（入场「放大」
  感弱，对不上 ZoomIt 名字）。
- **builder check 裁决**（2026-12-21，fresh reviewer strata128 核 4 先例后提 3 问）：
  - Q2 捕获时序 = controller 自裁：**隐藏自己的窗口（含已开模块窗）→ 捕获 → 显示
    覆盖层**（否则模块窗口冻进捕获图；PowerOCR `RegionSelectOverlayWindow` 有
    hide/restore 自捕获先例）。见 §5。
  - Q3 TCC 首跑/失败 = controller 自裁：触发时 `CGPreflightScreenCaptureAccess`
    预检；未授权 → 弹系统授权框并给 Logger 提示、**覆盖层不出现**（无空白层），授权
    后需再触发一次；捕获返回 nil/超时 → 同路径（提示 + 不出现）。见 §5/§8-L6。

## 3. 目标 / 非目标

**目标（v1）：**
- 按 ⌥⇧Z / 点面板按钮 → 隐藏自己窗口 → 捕获光标所在屏整屏（冻结）→ 全屏覆盖层
  **入场即朝光标放大 2x**（再滚轮微调）。
- 滚轮缩放（朝光标方向，scale clamp）；空格+拖拽平移；普通拖拽 = 画标注。
- 三标注工具：画笔（自由手绘）/ 箭头（起点→终点）/ 矩形（对角框），固定高可见色 +
  固定线宽；数字键 1/2/3 切换。
- C = 清除全部标注；⌘C = 把带标注画面复制到剪贴板；Esc = 退出即丢弃（瞬态）。
- 底部提示条：显示当前工具 + 可用键，数秒后自动隐藏。
- 多显示器：放大触发时光标所在屏。
- 中英双语全覆盖；独立测试绿收口（roadmap §5.5 标准）。

**非目标（v1 不做）：**
- 实时字幕（live caption，压暗屏幕显示文字）——PowerToys ZoomIt 有，v1 不做。
- 缩放录制（视频管线）——不做。
- 休息定时器（break timer）——不做。
- 标注颜色/线宽自定义、撤销、橡皮——v1 固定色 + 仅清除。
- 保存标注图到文件——瞬态 + 剪贴板复制 only。
- 选区放大（PowerOCR 式 region select）——v1 全屏捕获。
- 热键自定义——v1 固定 ⌥⇧Z。

## 4. 约束

- **屏幕录制 TCC 必需**（SCScreenshotManager 全屏捕获）——ColorPicker/PowerOCR 已有
  权限流先例；首次触发弹系统授权框（**诚实披露：非零权限模块**）。未签名 app TCC 按
  构建漂移（沿先例，已知）。
- Kit 层零 AppKit/SwiftUI（CoreGraphics CGRect/CGPoint 合规——先例：MouseRippleGeometry）。
- 零新框架/target：SCScreenshotManager（ColorPicker/PowerOCR 先例）、HotKeyRegistrar
  （×3 实例）、全屏覆盖 NSPanel（PickerOverlayWindow / RegionSelectOverlayWindow /
  PointerRippleOverlayWindow 先例）、NSPasteboard（剪贴板，系统 API）。
- 模块独立：无跨模块依赖（HotKeyRegistrar = app target 共享 util，原样复用）。
- macOS 15.0；无签名起步。
- 双语 en + zh-Hans（localization 门收口）。

## 5. 方案（已定）

**ZoomIt = 面板按钮 + Carbon 热键 + 全屏放大覆盖层（冻结捕获）+ 标注**：

- **全局热键**：Carbon `RegisterEventHotKey`（`HotKeyRegistrar` 第四实例 ⌥⇧Z，
  kVK_ANSI_Z，signature "HBZI" / id 4，沿 HBPK=1 / HBOC=2 / HBMS=3 先例）。热键本身
  **无需 TCC**；注册失败 → Logger.error 诚实日志，按钮不受影响（沿 L1 先例）。
- **捕获**：`SCScreenshotManager.captureImage`（光标所在屏整屏）→ 冻结静帧。
  （ColorPicker/PowerOCR 先例；屏幕录制 TCC。）多屏取光标所在屏（`NSScreen` 匹配）。
  **时序（builder check Q2 裁决）**：触发 → **隐藏 app 全部可见窗口（含已开模块窗）**
  → 捕获 → 显示覆盖层 → 恢复隐藏窗口（沿 PowerOCR hide/restore 先例）——否则模块
  窗口冻进捕获图。
- **TCC 预检与失败分支（builder check Q3 裁决）**：触发时 `CGPreflightScreenCaptureAccess`
  预检——未授权 → 请求授权（弹系统框）+ Logger 提示，**覆盖层不出现**（无空白层），
  授权后需再触发；已授权但捕获返回 nil/超时（引擎 5s）→ 同失败路径（提示 + 不出现）。
- **入场缩放（owner 裁决 A）**：覆盖层出现即 **朝光标位置放大 2x**（钉值，§11），
  zoom 中心 = 光标处图像坐标；此后滚轮微调、空格+拖拽平移。
- **覆盖窗**：**全屏 consume NSPanel**——成为 key window、捕获全部键盘 + 鼠标输入
  （与 MouseUtils pass-through 涟漪窗不同，与 PowerOCR `RegionSelectOverlayWindow`
  全屏 consume 面板同形态）。冻结图作背景层；放大 = 对图像层做 scale 变换。
  窗口 level / 焦点行为对位 PowerOCR 先例（builder plan 钉值；`hidesOnDeactivate=false`
  为覆盖窗先例类不变量）。
- **缩放 / 平移**：滚轮 = 缩放（朝光标方向，scale clamp [minScale, maxScale]，
  钉值 plan 定）；空格+拖拽 = 平移（pan clamp 进图像边界）；普通拖拽 = 画标注
  （避免平移/绘制冲突——空格修饰键区分）。
- **标注工具**：画笔（自由手绘路径）/ 箭头（起点→终点向量）/ 矩形（对角框向量），
  固定高可见色（builder 钉值，倾向红/黄 + 对比描边保证深浅底可读）+ 固定线宽。
  绘制在**放大坐标系**（标注随 zoom 缩放）。数字键 1/2/3 切换当前工具。
- **清除**：C = 清除全部标注（无撤销、无橡皮）。
- **复制**：⌘C = 把带标注的整屏画面渲染为 NSImage → `NSPasteboard`（writeObjects）。
- **退出**：Esc = 关覆盖窗、丢弃（瞬态，不存盘）。
- **提示条**：屏幕底部按键提示条（当前工具 + 可用键），数秒后自动隐藏（builder 钉
  时序；切工具可短暂重现——builder 定）。
- **几何纯函数**（Kit，可测，对照 MouseRippleGeometry 先例）：zoom scale clamp、
  zoom 中心计算（朝光标）、pan clamp、标注坐标变换（屏幕坐标 ↔ 放大图像坐标）。

**否决的替代方案：**
- **纯键盘交互（A）**：macOS 用户期待滚轮/拖拽；纯键盘有学习成本 → owner 选 B。
- **悬浮工具栏（C）**：UI chrome 重，遮挡画面 → 否决。
- **实时捕获流（SCStream 连续）而非冻结静帧**：ZoomIt 语义 = 冻结后标注，连续流增
  权限/性能负担无收益 → 冻结捕获（SCScreenshotManager 单帧）。
- **保存文件（C 退场）**：ZoomIt 用法存盘少见，增文件管线 → owner 选瞬态+剪贴板。
- **选区放大**：PowerOCR 有 region-select 先例，但 ZoomIt 语义 = 全屏快速放大 → 全屏。
- **撤销/橡皮/多色**：超出「画笔/箭头/矩形 + 清除」口径 → v1 最小，未来候选（§10）。

## 6. 架构

### Kit 层（HandyBarKit/ZoomIt/）

- `ZoomItModule`（入 BuiltInModules.all，第 10 模块）：id `"zoomit"` / titleKey
  `module.zoomit.title` / category `.utilities` / roadmapPhase 3 / `.available`；
  BuiltInModules 头部注释同步。
- `ZoomItGeometry`（纯值 + 纯函数，可测）：
  - `zoomScale(current: CGFloat, delta: CGFloat, min: CGFloat, max: CGFloat) -> CGFloat`
    ——滚轮增量 → clamp 后 scale。
  - `zoomCenter(cursor: CGPoint, ...) -> CGPoint`——朝光标缩放的中心点。
  - `panClamp(offset: CGSize, imageSize: CGSize, scale: CGFloat) -> CGSize`——平移边界。
  - `annotationCoordinateTransform`——屏幕坐标 ↔ 放大图像坐标（标注落点）。
  - scale min/max、线宽、色值等钉值常量（builder 定，plan 钉）。
- **无 controller**：v1 无设置、无状态面（沿 MouseUtils；热键失败 = 日志 only）。

### App 层（Sources/HandyBar/ZoomIt/）

- `ZoomItWindowView`：大按钮「开始放大」+ 一句描述 + 热键提示（⌥⇧Z）。
- `ZoomItOverlayWindow`（+ 内容视图）：全屏 consume NSPanel；冻结捕获图像层；
  zoom/pan 变换；标注绘制层（画笔/箭头/矩形）；底部提示条；输入处理
  （滚轮/空格+拖拽/拖拽/数字键/C/⌘C/Esc）。
- `ZoomItSession`（对照 `MouseUtilsSession`）：热键注册（第四实例 ⌥⇧Z）+ 捕获编排 +
  覆盖窗生命周期 + 剪贴板复制。
- 标注模型（画笔/箭头/矩形 stroke，存放大坐标）：纯值部分可落 Kit（可测），渲染落 app。
- 接线（HandyBarApp.swift，沿 9 模块管线）：scene id `"zoomit"` + `.defaultSize`
  （钉值）；钩子 `HANDBAR_OPEN_ZOOMIT`（第 10 个）+ 头部注释同步；HotKeyRegistrar
  第四实例（⌥⇧Z，install 失败诚实日志）。
- 路由：`moduleWindowRouting` +1 `"zoomit": "zoomit"`。

### 本地化（键数 182 → N；纯追加字母序，plan 定稿逐字表）

候选键（builder plan 定稿）：`module.zoomit.title` / `window.zoomit.title` /
`zoomit.description` / `zoomit.action.start` / `zoomit.hint.hotkey` / 工具名
（`zoomit.tool.pen` / `.arrow` / `.rect`）/ 提示条文案。

## 7. 测试策略

- **Kit**：`ZoomItGeometryTests`（~8 条：zoom clamp / 中心计算 / pan clamp / 坐标
  变换 / 尺寸常量）+ `ModuleRegistryTests` +1（zoomit available + phase 3）——
  **TDD RED→GREEN**。
- **全量预期**：284 → **~292 executed / 1 skipped / 0 failures**（安静协议；精确数
  plan 钉）。
- **冒烟**：`HANDBAR_OPEN_ZOOMIT` 钩子测试（只写不跑，沿先例）。
- **不可自动化面（诚实 TDD 说明，沿先例）**：放大/平移/标注观感、提示条、热键全局
  生效、剪贴板复制结果、录屏 TCC 首次授权 = owner GUI 验收（§9），不进单测。

## 8. 已知限制（终审收口定稿）

- L1：**屏幕录制 TCC**——首次触发弹授权框；未签名 app TCC 按构建漂移（沿
  ColorPicker/PowerOCR 先例，已知）。**非零权限模块**（诚实披露）。
- L2：**热键冲突 = 日志 only**——⌥⇧Z 被占用时 RegisterEventHotKey 失败 → Logger.error
  + 按钮不受影响（沿 L1 MouseUtils 先例）。
- L3：**冻结捕获**——触发后屏幕变化（如视频播放）不跟随（ZoomIt 语义，设计选择）。
- L4：**全屏覆盖层细节对位先例**——level / 焦点行为 plan 钉值；特定桌面配置
  （Stage Manager / 全屏 app 上方）表现留首跑校正。
- L5：**Secure input 未验证**——密码框安全输入期间 Carbon 热键投递可能被系统抑制
  （按钮不受影响）；首次实跑校正。
- L6：**TCC 首跑需二次触发**——首次未授权时本次触发不出现覆盖层（设计选择，§5 Q3
  裁决）；授权后需再按一次热键/按钮。系统授权框本身弹出时机由 macOS 决定。

## 9. Owner GUI 验收清单（合并前，沿先例）

1. 面板「ZoomIt」行可点 → 窗口打开（双语标题）。
2. 点「开始放大」→ 当前屏冻结并**立即朝光标放大 2x**（放大起点 = 光标所在屏；
   HandyBar 自身窗口不入镜）。
3. 滚轮缩放（朝光标方向）、空格+拖拽平移。
4. 1/2/3 切工具，拖拽画笔/箭头/矩形，C 清除全部。
5. ⌘C → 带标注画面进剪贴板（粘贴进聊天/文档验证）。
6. Esc → 退出即丢弃。
7. 提示条出现 / 自动隐藏。
8. 聚焦其他 app → 按 ⌥⇧Z → 放大启动（全局热键；**首次弹屏幕录制授权框**）。
9. 多显示器（如有）：各屏分别触发 → 放大正确的屏。
10. 中文界面全键覆盖（切 zh-Hans 过一遍）；英文界面核对。

## 10. 留给 builder 的（未来候选，非 v1）

- 实时字幕（live caption，压暗屏幕显示文字）。
- 缩放录制（视频管线，AVFoundation）。
- 休息定时器（break timer）。
- 标注颜色/线宽自定义、撤销（Cmd+Z）、橡皮。
- 保存标注图到文件。
- 选区放大（PowerOCR 式 region select）。
- 热键自定义 UI（Carbon 热键可配置化）。

## 11. Builder 钉值（controller 裁决，owner 可否决）

以下为「不改做什么」的实现细节，controller 自裁，plan 阶段钉值：
- **初始 scale = 2x**（owner 裁决 A，入场朝光标放大）；zoom scale clamp 范围
  **1x–8x**（1x = 还原整屏原样，允许滚轮回到底）。
- 标注固定色值（倾向高可见红/黄 + 对比描边）+ 线宽（**线宽按放大坐标系恒定**——
  标注随 zoom 同比缩放，保证「画多宽看多宽」的所见即所得；像素语义 plan 钉）。
- 提示条自动隐藏时序 + 切工具是否重现。
- 覆盖窗 level / 焦点行为（对位 PowerOCR `RegionSelectOverlayWindow` 先例）。
- 标注模型落 Kit（纯值）vs app 的边界（倾向纯值落 Kit 可测）。
- 本地化键表逐字定稿。
- **覆盖层激活期间再按 ⌥⇧Z = 忽略**（不重启、不叠加；Esc 退出后才接受新触发）。
- **⌘C 复制后停留不退出**（复制是中途动作，Esc 才是退场；提示条短暂反馈「已复制」）。
- **多屏：非目标屏保持完全可交互**（覆盖层只在目标屏，不抢全局输入）。