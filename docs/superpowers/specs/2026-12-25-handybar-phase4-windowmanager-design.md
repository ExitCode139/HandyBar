# HandyBar Phase 4 · ⑯ Window Manager（窗口管理）设计

> 上游决策：roadmap §5.5 Phase 4 C 级（有条件）——「窗口管理类（私有 API 逐个
> 评估，可能放弃部分）| 收口标准：单独评估报告」。评估报告已完成：
> `.superpowers/sdd/2026-12-25-handybar-phase4-windowmanager/evaluation-report.md`
> （verdict **FEASIBLE — v1 scoped**；AX 几何写本机探针 err=0 读回验证；Rectangle
> 十年纯公开 AX 生产路线；私有 API 扫描全 drop）。
> 状态：**实施完成，终审 Ready to merge: Yes**（2026-12-25，`f740672..d9189ed`
> 9 commits；零 C/I；两轮 fixup 消解两个坐标 Critical——单屏 y-flip + 主屏锚点，
> 均评审揪出：写读回同错约定无法自我捕获）。Minor park：M1 注释修正已随收官
> commit 落地；M2 flake 证据格式无动作；M3 冻结列表索引漂移（设计固有，§6-8
> 已档，fast-follow `_AXUIElementGetWindow` 候选）owner 可否决。批量豁免制裁决
> 全部留档 §2，owner 终验收可否决。

## 1. 意图与为什么

窗口贴靠：列出目标 app 的窗口 → 一键贴到左半/右半/最大化，或撤销恢复上次
frame。纯公开 AX API（`AXUIElementSetAttributeValue` 写 `kAXPositionAttribute`/
`kAXSizeAttribute`）——Apple 头文件明确 bless 可写的唯一元素类（评估报告 §2，
AXAttributeConstants.h:609-641「windows should offer a writable position/size」）。

为什么值得做：HandyBar 是菜单栏工具箱，窗口管理是桌面效率刚需；Rectangle 证明
公开路线十年可用；权限面与 ⑮ 同一条目（AX-only），已授 ⑮ 的用户**零新弹窗**。

为什么私有 API 全放弃（roadmap 授权「可能放弃」，评估报告 §3 逐个留档）：
CGS/SLS SkyLight 系（yabai 路线）= 每版本抢救黑洞（Sequoia SIP-off → 27.3
bridged 被拒实证）；Dock 注入 = 同款；WindowManagement 私有 XPC = 无头文件；
`_SLPSSetFrontProcessWithOptions`/`_AXUIElementGetWindow` = fast-follow 候选不
入 v1。唯一保留 = `AXFullScreen`/`AXMinSize` **属性名字符串**（非私有函数，
ShiftIt/Rectangle 先例）。公开路线同时避开 macOS 26/27 的活跃变动区（变动全在
私有面）。

## 2. Controller 裁决（D1–D12，HARD GATE 豁免留档）

- **D1 交互模型 = 方案 (a) 面板模块窗口**：模块窗 = 「目标 app 窗口列表 + 每窗
  贴靠按钮组 + 权限状态行」。理由：零新 Carbon 热键（5 个 reserved 键已占满，
  新增 = 扩 ⑮ ReservedKeys + 冲突面白白变大）；零 event tap（无 tap 超时/secure
  input/IME 坑）；Hosts 设置窗形态先例接线成本最低；鼠标恒可达 = 天然逃生门
  （⑮ D3 同哲学）。(b) 全局热键 = fast-follow（键位独立评估）；(c) 拖边 = 拒绝
  （与 Sequoia+ 内建拖边 tiling 直接重叠，且事件面重量级不匹配）。
- **D2 目标 app = last-external-app 跟踪器**（评估 R6「面板触发抢 frontmost」
  的裁决，三选取 (iii) 加强版）：session 持 `lastExternalApp`——init 种子 =
  `NSWorkspace.frontmostApplication`（若 ≠ 自身 pid），此后
  `didActivateApplicationNotification` 更新（排除自身 pid，HandyBar 是 LSUIElement
  开窗必抢 frontmost，直读必列自己）。窗口列表 = **打开时快照**该 app 窗口 +
  手动「刷新」按钮；**不自动刷新**（避免列表在用户眼前跳变的惊喜 UI；切 app 后
  下次打开自然用新目标）。钩子路径（HANDBAR_OPEN_WINDOW_MANAGER=1）同样受益：
  init 种子即当时 frontmost。
- **D3 v1 贴靠目标 = 左半 / 右半 / 最大化 / 撤销恢复**：左半/右半 = 窗口当前
  所在屏（含窗口 origin 的屏；fallback 主屏）`visibleFrame` 的左/右 halves；
  最大化 = 整屏 `visibleFrame`；撤销 = 会话内 in-memory 恢复上次 frame。四象限/
  上下半/居中/跨屏移动 = **fast-follow**（同一几何引擎纯增量）。
- **D4 写路径 = Rectangle 形态**：`AXUIElementIsAttributeSettable` 预检 →
  size→position→size 三段写（跨屏夹取规避——v1 限当前屏，三段写仍照用以对齐
  Rectangle 生产形态）→ 写后读回校验（2pt 容差）→ 状态行**如实呈现实际落位**
  frame。AX 写 = **提议语义**（xa11y 平台档：succeeds when the window receives
  the request, not when it applies it）——不假报成功，读回什么报什么。
- **D5 fullscreen 处理 = 先退再贴 + 1 次重试**：读 `AXFullScreen`（字符串常量，
  非私有函数）→ true 则写 false → 等过渡（异步，中途读值可能瞬态）→ 重做贴靠
  → 仍失败如实报错。ShiftIt/windowpac 出货模式（arautils：fullscreen 窗口忽略
  resize「without saying so」）。
- **D6 enhancedUI（R8 Electron/Java 干扰）= v1 文档化 + fast-follow**：Rectangle
  PR#285 模式（resize 前临时关 `AXEnhancedUserInterface` 再恢复）留档不入 v1——
  翻他人 app 的 AX 属性有副作用面；v1 靠 D4 诚实报错兜底（Electron 系被拒/被夹
  = 状态行如实 + KNOWN LIMITATIONS 文案）。
- **D7 消息超时 = `AXUIElementSetMessagingTimeout` 短超时（1.5s）**：读超时的
  窗口行标灰禁用按钮，不卡 UI（AXUIElement.h:320 文档建议 + R5）。
- **D8 撤销 = 会话级 in-memory**：身份 key = `(pid, title, subrole, index)` 启发式
  （评估 §3 末档）；恢复 = 写回保存 frame（同 D4 写路径）。title 可能空/重名 →
  错窗恢复低概率可能，文档化不承诺。持久化撤销历史 = 不做（会话生命周期即弃）。
- **D9 权限 = AX-only，⑮ 组件逐字复用**：TCC 面仅 `kTCCServiceAccessibility`
  （与 ⑮ 同条目，已授用户零新弹窗）；复用 map = `KeyboardManagerSession.swift
  :123-144`（showPermissionAlert：NSApp.activate 先行 + Prompt option + 设置 pane
  URL + 重启如实句）+ `:252-268`（1s trust 轮询镜像 + false→true 自动恢复）；
  不自动 alert（capability-driven：写失败/枚举失败才如实报）。未签名 TCC 路径档
  caveat 原样继承（⑮ R5：同路径重建/Sparkle 原地更新保留；移动/改 id 失效 →
  `tccutil reset Accessibility com.exitcode139.handybar` 自助）。
- **D10 category = `.system`**：操作对象是系统级他人窗口 + 全系统行为，与 ⑮
  keyboard-manager 的 `.system` 首例同族（评估报告建议，controller 维持不改判
  `.utilities`）。BuiltInModules 12 → **13**，全 available 不变量保持。
- **D11 Kit 纯度 = 自有 `SnapFrame` 值类型**：Kit 层只 `import Foundation` 约束
  下不赌 CGRect 的 Foundation 再导出——自有 `SnapFrame { x, y, width, height }`
  （Equatable/Codable/Sendable），app 胶水在边界转换 CGRect/AXValue。
  `SnapGeometry`/subrole 过滤/`SnapHistory` 全纯函数 headless 可测（LauncherFuzzy/
  HostsParser 先例）；app 胶水（AX 枚举/写入/权限/接线）薄且**不单测** → owner
  GUI 验收（⑮ 先例）。
- **D12 私有 API = 全 drop 留档**：评估报告 §3 扫描表即留档（逐个：是什么/买到
  什么/稳定性证据/verdict）；roadmap「可能放弃」授权行使完毕。fast-follow 唯一
  候选 = `_AXUIElementGetWindow`（窗口 id 精确身份，替代 D8 启发式 key）——独立
  评估后再入。

## 3. Kit 层（纯逻辑，headless 可测）—— `Sources/HandyBarKit/WindowManager/`

- **`SnapFrame`**（值类型，Equatable/Codable/Sendable）：`x/y/width/height:
  CGFloat`（CGFloat 属 Foundation，无 CoreGraphics import 需求——实现时若发现
  CGFloat 不足再降级 Double，评审项）。派生：`minX/maxX/minY/maxY/midX/midY`、
  `inset/shifted` 等纯helper。
- **`SnapTarget`**（enum: `leftHalf`/`rightHalf`/`maximize`，String raw，Codable）。
- **`SnapGeometry`**（enum/namespace，纯静态函数）：
  - `targetFrame(for: SnapTarget, windowFrame: SnapFrame, screenVisibleFrame:
    SnapFrame) -> SnapFrame`——左半 = (screen.minX, screen.minY, w/2, h)；右半 =
    (screen.maxX − w/2, …)；最大化 = 整 screen。结果恒 ⊆ screen（夹取）。
  - `screenContaining(windowFrame:screenVisibles:) -> SnapFrame?`——含窗口
    origin 的屏 visibleFrame；无命中 → nil（调用方 fallback 主屏）。
  - `isSameFrame(_:_:tolerance:) -> Bool`——读回校验（默认 2pt）。
- **`WindowSnapshot`**（struct，Identifiable/Equatable/Sendable）：`pid: Int32`/
  `appName: String`/`title: String`/`subrole: String?`/`frame: SnapFrame`——app
  胶水从 AX 构建的纯数据快照。
- **`isStandardWindow(subrole:) -> Bool`**（纯函数）：`subrole == "AXStandardWindow"`
  （kAXStandardWindowSubrole 字符串；排 dialog/panel，Amethyst 先例）。
- **`SnapHistory`**（class 或 struct+mutating，会话级 in-memory，D8）：
  `remember(key: WindowIdentityKey, frame: SnapFrame)` / `restoreFrame(for:) ->
  SnapFrame?` / `hasHistory(for:) -> Bool`。
- **`WindowIdentityKey`**（struct，Hashable，Equatable）：`(pid: Int32, title:
  String, subrole: String?, index: Int)` 启发式身份。

## 4. App 层（薄胶水，不单测，走 owner GUI 验收）—— `Sources/HandyBar/WindowManager/`

- **`WindowManagerSession`**（`@MainActor final class NSObject, ObservableObject`，
  ⑮ session 形态）：
  - `@Published private(set)`：`windows: [WindowSnapshot]`（打开时快照）、
    `targetApp: (pid: Int32, name: String)?`（lastExternalApp）、`isTrusted: Bool`、
    `lastError: String?`（诚实诊断，verbatim 呈现）、`snapStatus: [windowKey:
    String]`（每窗写后读回的实际落位摘要）。
  - lastExternalApp 跟踪（D2）：init 种子 + `NSWorkspace.notificationCenter`
    `didActivateApplicationNotification` 观察者（排除自身 pid）。
  - AX 枚举：`AXUIElementCreateApplication(pid)` → `kAXWindowsAttribute` copy →
    逐窗 `kAXTitleAttribute`/`kAXSubroleAttribute`/`kAXPositionAttribute`/
    `kAXSizeAttribute` 读（AXValue unwrap CGPoint/CGSize → SnapFrame）→
    `isStandardWindow` 过滤 → `WindowSnapshot[]`。`AXUIElementSetMessagingTimeout`
    1.5s（D7）；读失败行标灰（UI 侧按 lastError/枚举失败呈现）。
  - R4 fallback：列表模式直接枚举 `kAXWindowsAttribute`，**不依赖
    `kAXFocusedWindow`**（探针实测 NoValue -25212 免疫）；「哪个窗被贴」由用户
    点行内按钮显式指定，无默认目标。
  - 贴靠执行（D4/D5）：`snap(window:target:)`——IsAttributeSettable 预检 →
    AXFullScreen 检查（true → 写 false → async 1s 重试 1 次，windowpac 模式）→
    size→position→size 三段写 → 读回（2pt）→ `snapStatus` 如实落位 →
    `SnapHistory.remember`（撤销可用）。
  - 撤销：`undo(window:)`——`SnapHistory.restoreFrame` → 同写路径 → 清该 key
    历史。
  - 权限：D9 逐字复用 ⑮ 模板（alert + 轮询 + 不自动弹）。
  - 持久化：**无**（会话级；窗口列表/撤销历史都不存盘——与 ⑮ 不同，无 store）。
- **`WindowManagerWindowView`**（Hosts 模式，视图零业务逻辑）：
  - 目标行：`targetApp` 名 + 「刷新」按钮（重跑枚举快照）。
  - 窗口列表：行 = 标题（空 → 「(无标题)」+ index 兜底显示）+ 当前 frame 摘要 +
    按钮组【左半】【右半】【最大化】【撤销】（撤销钮仅 `hasHistory` 时启用）。
  - 贴靠状态：行下 `snapStatus` 如实摘要（「已贴至 (x, y, w×h)」或被拒/夹取
    实值）。
  - 权限状态行：`isTrusted` 绿/红 + 「授予辅助功能权限…」钮（⑮ 模板）；
    `lastError` 如实行。
  - 空态：无窗口/未识别目标 app 文案。
  - 已知限制帮助区（§6 八条，LocalizedStringKey）。
  - 全部字符串 `LocalizedStringKey`；xcstrings 键随本任务加（⑮ 先例）。

## 5. 模块注册与接线

- `WindowManagerModule`：id `"window-manager"` / titleKey
  `"module.window-manager.title"` / category **`.system`**（D10）/ roadmapPhase
  **4** / availability `.available`。BuiltInModules 12→13。
- 面板：`moduleIcons["window-manager"] = "macwindow"`（SF Symbol；实现时 NSImage
  探针验证存在性，⑮ T3 同法）；`moduleWindowRouting["window-manager"] =
  "window-manager"`（标准路由，有 Window scene）。
- `HandyBarApp`：`@StateObject WindowManagerSession()` + Window scene（沿 ⑮
  `:222` 形态，environmentObject 注入）+ `HANDBAR_OPEN_WINDOW_MANAGER=1` 钩子
  （ZOOMIT/⑮ 形态）+ 钩子文档注释追加。
- Registry 测试：`test_window_manager_is_available_phase4` + 收官不变量注释
  12→13。

## 6. KNOWN LIMITATIONS（设置窗帮助文案如实呈现，评估报告 §6 八条）

1. AX 写 = **提议**：个别 app 可拒绝/夹取尺寸（Electron/Java 系尤甚）；状态行
   如实呈现写后读回结果，不假报成功。
2. Fullscreen 窗口需先退出 fullscreen 才能贴靠（自动处理 + 1 次重试；极端 app
   可能退出失败 → 如实报错）。
3. **不能跨 Space/桌面移动窗口**（Apple 无公开 API；Amethyst/yabai 路线均已死
   心）；贴靠作用于窗口当前所在 Space。
4. Stage Manager 开启时窗口成组重排可能覆盖贴靠结果（无探测 API，不承诺）。
5. 与 Sequoia+ 内建拖边 tiling 并存时行为叠加（帮助文案提示系统设置项存在）。
6. 授权绑定文件路径（未签名档）：移动 app / 改 bundle id 需重授；同路径重建/
   Sparkle 原地更新保留。已授 ⑮ 的用户零新弹窗。
7. 无全局热键（v1）——贴靠 = 面板点击流；热键 = fast-follow。
8. 窗口身份用启发式 key（title 可能空/重名）——撤销恢复偶发错窗可能（低概率，
   文档化）。

## 7. Owner GUI 验收清单（末尾停止点，⑮ §7 模式）

1. 权限引导全链：「去授权」→ alert → 系统设置 → 勾选 → 重启 → 状态行翻绿
   （已授 ⑮ 用户应零弹窗直接绿）。
2. 目标 app 识别：在任意 app（如 Finder/日历）→ 点模块 → 列表 = **该 app** 的
   窗口（不是 HandyBar 自己；R6 裁决验收）。
3. 左半贴靠：点【左半】→ 窗口落位 = 所在屏 visibleFrame 左半（读回摘要一致）。
4. 右半/最大化：同上。
5. 撤销：贴靠后点【撤销】→ 恢复上次 frame；再点撤销钮禁用（历史已清）。
6. fullscreen 窗口贴靠：fullscreen 窗口点贴靠 → 自动退出 fullscreen → 贴靠成功
   （或极端 app 如实报错）。
7. 忙/无响应 app：行列标灰按钮禁用，UI 不卡（D7 超时）。
8. Electron app（如 VS Code）：被拒/被夹时状态行如实（D4/D6 诚实语义）。
9. 刷新按钮：移动窗口后点刷新 → frame 摘要更新。
10. 空态：目标 app 无标准窗口 → 空态文案。
11. `HANDBAR_OPEN_WINDOW_MANAGER=1` 钩子直开。
12. 帮助区八条限制文案齐（§6）。

## 8. 风险（评估报告 R1–R10 摘要，缓解已入裁决）

R1 AX 写被拒/被夹（D4 读回+预检+如实）/ R2 fullscreen 忽略 resize（D5 先退再贴
+重试）/ R3 跨屏尺寸夹取时序（v1 限当前屏规避；fast-follow 三段写已对齐）/
R4 kAXFocusedWindow NoValue（D2 列表模式免疫）/ R5 忙 app 读超时（D7 短超时+
标灰）/ R6 面板抢 frontmost（D2 last-external 跟踪器）/ R7 未签名 TCC 路径档
（D9 继承 ⑮ 自助文档）/ R8 Electron enhancedUI 干扰（D6 文档化+fast-follow）/
R9 过渡中写被丢弃（D5 重试 + D4 读回收敛）/ R10 与内建 tiling/同类工具并存
（§6-5 文案提示）。

## 9. Fast-follow 桶（不入 v1，留档）

- 全局热键贴靠（D1-b；新 Carbon 注册 + ⑮ ReservedKeys 扩表独立评估）。
- 四象限/上下半/居中贴靠目标（同一 SnapGeometry 纯增量）。
- 跨屏移动（size→position→size 三段写 + stutter 注记，Rectangle 形态）。
- enhancedUI 临时关/恢复（Rectangle PR#285，D6）。
- AXObserver live 订阅（窗口增删实时刷新列表）。
- `_AXUIElementGetWindow` 私有函数（窗口 id 精确身份，替代 D8 启发式 key；
  独立评估后再入，D12）。
- 撤销历史持久化（跨会话）。

## 10. 引用

- 评估报告（API 表/私有扫描/权限/先例/探针/R1-R10/引用全档）：
  `.superpowers/sdd/2026-12-25-handybar-phase4-windowmanager/evaluation-report.md`
- ⑮ 权限组件：`Sources/HandyBar/KeyboardManager/KeyboardManagerSession.swift
  :123-144`（alert）/ `:252-268`（轮询）/ `:66-79`（init）。
- 模块注册先例：`Sources/HandyBarKit/Modules/BuiltInModules.swift`（12 模块 +
  keyboard-manager `.system` 首例）；`HandyBarPanelView.swift:93-104/:135-147`；
  `HandyBarApp.swift:222`（scene）/`:256-263`（钩子文档）。
- roadmap 收口标准：`docs/superpowers/specs/2026-12-12-handybar-design.md:134`。
- 本地化：xcstrings 现 213 keys；门 = `scripts/check_localization.py`。