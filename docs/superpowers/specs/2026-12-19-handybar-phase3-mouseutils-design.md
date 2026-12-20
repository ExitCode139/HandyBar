# HandyBar Phase 3 · ⑪ MouseUtils（查找鼠标）设计

> 上游决策：roadmap §5.5 Phase 3 B 级模块；owner 2026-12-19 拍板「都做」（五模块：
> MouseUtils → Quick Look → ZoomIt → launcher → KeyboardManager，从易到难，controller 提议顺序）。
> 本文 = ⑪，Phase 3 开工模块。状态：**owner 已批准（2026-12-20）**。
> **修订 v1.1（2026-12-20）**：owner GUI 验收反馈 → 裁决② 涟漪外观修订为彩虹色系
> （A1 三环各一色相）；见 §2 决策记录与 §5 裁决②。

## 1. 意图与为什么

找不到鼠标？一键/一热键在光标当前位置泛起涟漪高亮。PowerToys Mouse Utilities 家族里
最高频的小痛点；**零权限**（Carbon 热键先例 + 覆盖窗先例 ×2，全 API 项目内已验证），
Phase 3 五模块里路面最薄的一个——开工头模块，为后续模块铺路不添堵。

## 2. Owner 决策记录

- 2026-12-19：owner 拍板「都做」（Phase 3 五模块全做，顺序从易到难）。
- v1 范围 = **controller 裁决**（owner 批准本文时可否决）：**仅「查找鼠标」**
  （面板按钮 + ⌥⇧M 全局热键 + 涟漪覆盖层）。jiggler / 双击 Ctrl / 指针自定义 =
  未来候选（§8/§10）。
- 2026-12-20（GUI 验收反馈，裁决② 修订）：owner 反馈涟漪过黑 → 希望多色/彩虹，
  应对不同桌面主题配色。controller 呈三路：**A 固定彩虹色系**（零权限，环体改
  彩色描边）/ **B 跟随系统强调色**（controlAccentColor，单色非彩虹，accent 近壁纸
  色时仍不清）/ **C 采样壁纸色**（需屏幕录制 TCC 或私有壁纸 API——打破零权限卖点、
  跨版本脆弱，否决）。owner 选 **A**，形态 **A1 = 三环各一色相**（光谱弧）；
  A2（单环 conic 彩虹渐变）记为已考虑备选（渐变环在 scale 动画下表现需实测，未选）。

## 3. 目标 / 非目标

**目标（v1）：**
- 一键在光标位置显示涟漪高亮（面板窗口按钮触发）。
- 全局热键 ⌥⇧M（任意 app 前台时可用；**零 TCC 权限**——Carbon RegisterEventHotKey）。
- 涟漪覆盖层：光标处三环扩散动画，~1.4s 自动消失；**纯信息性——点击穿透**（不吞下层 app 点击）。
- 多显示器：涟漪出现在光标所在屏；屏幕边缘/角落触发时完整可见（clamp）。
- 中英双语全覆盖；独立测试绿收口（roadmap §5.5 标准）。

**非目标（v1 不做）：**
- 鼠标抖动器（jiggler）——与 Awake 职能重叠；CGEventPost 权限面未验证（§8）。
- 双击 Ctrl 触发（PowerToys 招牌交互）——需全局按键监视 → TCC（§5 否决理由）。
- 指针大小/颜色自定义——写系统设置，侵入性高。
- 热键自定义——v1 固定 ⌥⇧M。
- 涟漪样式/时长设置项。

## 4. 约束

- Kit 层零 AppKit/SwiftUI（CoreGraphics 类型 CGRect/CGPoint 合规——先例：
  ImageResizer Kit 已 import CoreGraphics/ImageIO）。
- **零新权限**：无 TCC、无 Info.plist usage description 改动、无 entitlements。
- 零新框架/target：全部 API 项目内先例（Carbon 热键 ×2 实例、覆盖窗 ×2、
  注册/路由/钩子管线 ×8 模块）。
- 模块独立：无跨模块依赖（HotKeyRegistrar = app target 共享 util，原样复用）。
- macOS 15.0；无签名起步（TCC 对未签名 app 按构建漂移——本设计整体绕开 TCC）。
- 双语 en + zh-Hans（localization 门收口）。

## 5. 方案（已定）

**查找鼠标 = 按钮 + Carbon 热键 + 涟漪覆盖层**，三个面全有项目内先例：

- **全局热键**：Carbon `RegisterEventHotKey`（`HotKeyRegistrar`，ColorPicker ⌥⇧C /
  PowerOCR ⌥⇧O 已用；头文件核实记录在案；**无需 TCC**，未签名稳定）。第三实例
  ⌥⇧M（kVK_ANSI_M，SDK 头文件核实值留 plan 钉；signature "HBMS" / id 3，沿
  HBPK=1 / HBOC=2 先例）。注册失败 → Logger.error 诚实日志，按钮不受影响（L1）。
- **覆盖层**（builder check 裁决 ①）：**小号 pass-through 窗**——`ignoresMouseEvents
  = true` + `.nonactivatingPanel` + `.screenSaver` level（先例窗口形态，但**不全屏、
  不吞点击**）。涟漪 = 信息性动画：用户移鼠标到光标即可，无需点击交互。否决
  「对位先例全屏 consume 面板」（吞关闭点击 → 二次点击 papercut）与「pass-through +
  全局 mouseDown 监视」（无必要的监视面）。自动消失 ~1.4s 钉值。
- **涟漪外观**（裁决② **v1.1**，owner 2026-12-20 修订，见 §2）：**彩虹色系 A1**——
  三环光谱弧各一色相：红橙 `#FF453A` / 绿 `#34C759` / 紫 `#AF52DE`（固定 sRGB 值，
  controller 裁决：中深饱和度 = 深浅壁纸皆可读，且避开动态色 cgColor 解析坑；
  色值为外观钉值，复验时可低成本微调）+ 白 1pt 内衬保留（深底高光）。
  **黑 2.5pt 外描边移除**（owner 反馈：过黑）——彩色描边自身承担浅底可读性。
  三环 staggered scale + opacity 时序不变。**回退 F1**：若复验显示浅壁纸可读性
  不足 → 加 0.75pt 黑外细线（三层描边，预留不预做）。
  原裁决②（黑描边 + 白环双描边，`drawTargetMarker` 先例）由本修订取代；
  几何/动画/穿透/窗配置全部不变。
- **涟漪几何**：纯函数（Kit，可测）——光标快照 + 所在屏 frame → overlay frame
  （居中 + 边缘 clamp）；多屏取光标所在屏。

**否决的替代方案：**
- **双击 Ctrl 触发**：需 `NSEvent.addGlobalMonitorForEvents(.keyDown)` 全局按键监视
  → Apple 文档明言需 accessibility 信任（AXIsProcessTrusted）→ 重权限 + 未签名 app
  TCC 按构建漂移（每次重构建授权失效）→ **递延至签名基建**（§10）。
- **仅按钮无热键**：找鼠标的核心价值在「鼠标找不到时」，热键是招牌交互；
  Carbon 热键零成本（现成基建）→ 否决。
- **含 jiggler**：与 Awake（assertion 式防睡眠）重叠；唯一增量（对忽略 assertion 的
  app 模拟用户在场）属边角；CGEventPost 权限面未验证 → 先 spike 再议（§10）。
- **含指针自定义**：写系统设置（universalaccess 域）侵入性高，违反「零新权限/低侵入」
  定位 → §10。

## 6. 架构

### Kit 层（HandyBarKit/MouseUtils/）

- `MouseUtilsModule`（入 BuiltInModules.all，第 9 模块）：id `"mouse-utils"` /
  titleKey `module.mouse-utils.title` / category `.utilities` / **roadmapPhase 3**
  （Int 字段，无需改枚举）/ `.available`；BuiltInModules 头部注释修订（Phase 3 开篇）。
- `MouseRippleGeometry`（纯值 + 纯函数，可测）：
  - `overlayFrame(cursor: CGPoint, screenFrame: CGRect, size: CGFloat) -> CGRect`
    ——涟漪以光标为中心，clamp 进 screenFrame（边缘/角落触发完整可见）。
  - `defaultRippleSize: CGFloat = 120`（钉值）。
  - **无 controller**：v1 无设置、无状态面（热键失败 = 日志 only，沿 ColorPicker/
    PowerOCR 先例）——对照 LightSwitchController 有状态场景，本模块不需要。

### App 层（Sources/HandyBar/MouseUtils/）

- `MouseUtilsWindowView`：大按钮「查找鼠标」+ 一句描述 + 热键提示（⌥⇧M）。
- `PointerRippleOverlayWindow`（+ 内容视图）：**小号 pass-through 窗**
  （`ignoresMouseEvents = true`，非全屏——与先例全屏 consume 面板不同，裁决理由 §5）；
  三环扩散动画（彩虹色系：三环各一色相 #FF453A/#34C759/#AF52DE + 白 1pt 内衬，
  黑外描边移除——裁决② v1.1；staggered scale + opacity，总时长 ~1.4s 钉值）；
  自动消失；`.nonactivatingPanel` + `.screenSaver` level 沿先例。
- 触发路径：按钮（窗内）或热键（全局）→ 同一 `showRipple()`：光标快照 =
  触发时 `NSEvent.mouseLocation`；屏 = 光标所在屏（`NSScreen` 匹配）。
- 接线（HandyBarApp.swift，沿 8 模块管线）：scene id `"mouse-utils"` +
  `.defaultSize(width: 360, height: 220)`（钉值）；钩子 `HANDBAR_OPEN_MOUSE_UTILS`
  （第 9 个）+ 头部注释同步；HotKeyRegistrar 第三实例（⌥⇧M，install 失败诚实日志）。
- 路由：`moduleWindowRouting` +1 `"mouse-utils": "mouse-utils"`。

### 本地化（5 键，177 → 182；纯追加字母序，plan 定稿逐字表）

| key | en | zh-Hans |
|---|---|---|
| `module.mouse-utils.title` | Mouse Utils | 鼠标工具 |
| `window.mouse-utils.title` | Mouse Utils | 鼠标工具 |
| `mouseutils.description` | Highlights your cursor when you've lost it. | 找不到鼠标时，一键高亮光标位置。 |
| `mouseutils.action.find` | Find my mouse | 查找鼠标 |
| `mouseutils.hint.hotkey` | You can also press ⌥⇧M anywhere. | 也可以随时按 ⌥⇧M 查找鼠标。 |

## 7. 测试策略

- **Kit**：`MouseRippleGeometryTests`（~7 条：居中 / 四边 clamp / 角落 / 尺寸常量 /
  屏外光标兜底）+ `ModuleRegistryTests` +1（mouse-utils available + phase 3；
  `test_no_planned_modules_remain` 注释同步 Phase 3 开篇）——**TDD RED→GREEN**。
- **全量预期**：275 → **~283 executed / 1 skipped / 0 failures**（安静协议；精确数
  plan 钉）。
- **冒烟**：`HANDBAR_OPEN_MOUSE_UTILS` 钩子测试（只写不跑，沿 :251–274 先例）。
- **不可自动化面（诚实 TDD 说明，沿先例）**：涟漪动画观感 / 热键全局生效 / 多屏
  = owner GUI 验收（§9），不进单测。

## 8. 已知限制（终审收口定稿，2026-12-20）

- L1：**热键冲突 = 日志 only**——⌥⇧M 被其他 app 占用时 RegisterEventHotKey 失败 →
  Logger.error + 窗内提示文案可能失真（沿 ColorPicker/PowerOCR 先例；按钮不受影响）。
  **终审确认保留**：动态提示需暴露 install 失败态 + 条件 UI，超出 v1 范围且与 §6
  「无 controller/无状态」owner 批准决策相悖；按钮路径不受影响 = 用户相关保证。
- L2：**Secure input 未验证**——密码框安全输入期间 Carbon 热键投递可能被系统抑制
  （按钮不受影响）；首次实跑校正（A1 诚实披露）。
- L3：**涟漪 = 触发时光标快照**——触发后光标移动不跟随（设计选择，非缺陷）。
- L4：**覆盖层窗口细节对位先例**——level / 焦点行为 plan 钉值 + 先例对位；特定
  桌面配置（Stage Manager / 全屏 app 上方）表现留首跑校正。
  **终审注记**：涟漪窗 `hidesOnDeactivate = false` 为覆盖窗先例类不变量
  （PickerOverlayWindow :69 / RegionSelectOverlayWindow :50 同款），已镜像并留档
  plan P9 终审注记——非产品限制，是 plan 文本缺项。

## 9. Owner GUI 验收清单（合并前，沿先例）

1. 面板「鼠标工具」行可点 → 窗口打开（双语标题）。
2. 点「查找鼠标」→ 光标处**彩虹三环**（红橙/绿/紫，裁决② v1.1），~1.4s 自动消失；
   **目检环居中扩散、无向左下漂移**（CALayer 默认 anchorPoint 0.5/0.5 = 中心缩放；
   终审 ledger ④ 闭合观察项）；**当前壁纸下三色环可读性满意**（F1 回退候选判别）。
3. 聚焦其他 app → 按 ⌥⇧M → 涟漪出现（全局热键生效，**无权限弹框**）。
4. 涟漪显示期间点击 → 点击**穿透**到下层 app（覆盖层不拦截、不吞点击）。
5. 屏幕边缘/角落附近触发 → 涟漪完整可见（不被裁切）。
6. 多显示器（如有）：各屏分别触发 → 涟漪出现在正确的屏。
7. 中文界面全键覆盖（切 zh-Hans 过一遍）；英文界面核对。

## 10. 留给 builder 的（未来候选，非 v1）

- 双击 Ctrl 触发（待签名基建落地，TCC 稳定后）。
- 鼠标抖动器 jiggler（先 spike CGEventPost 权限面）。
- 指针大小/颜色自定义（系统设置写入，评估侵入性后定）。
- 热键自定义 UI（Carbon 热键可配置化）。
- 涟漪样式/时长设置项。
- `HotKeyRegistrar` 文件迁移（ColorPicker/ → 共享位置；卫生项，非必需——本模块原样复用）。