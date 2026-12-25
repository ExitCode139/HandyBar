# HandyBar Phase 3 · ⑮ KeyboardManager（键位重映射）设计

> 上游决策：roadmap §5.5 Phase 3 B 级模块（压轴）。⑭ launcher 已收官
> （`8d25de5`）；⑫ Quick Look 实证跳过（`26d932b`）。本文 = ⑮。
> 状态：**实施完成，终审 Ready to merge: Yes with follow-ups**（2026-12-25，
> `26d932b..33e596e` 8 commits；零 C/I；Minor park：录制中捕获改后键码 → 方案 B
> 快追桶候选，owner 可否决）。批量豁免制裁决全部留档 §2，owner 终验收可否决。
> 前置：builder check 完成（2026-12-24，`.superpowers/sdd/2026-12-24-
> handybar-phase3-keyboardmanager/builder-check.md`，verdict **feasible-with-
> caveats**；launcher 设计 §2 裁决：⑮ 属全新权限面，保留独立 builder check）。

## 1. 意图与为什么

全局键位重映射：用户定义 key→key 映射表（如 CapsLock→Ctrl 的按键版、A→Z 整表
互换），CGEventTap active filter 系统级生效 + Accessibility 权限引导 UI。全 repo
首个 **非 Carbon 事件面**（CGEventTap）与首个 **AX 权限面**（此前零 TCC）。
权限矩阵实证（builder check Q2，WWDC19 #701 + Parley PR#95 + note.com 2026 实测）：
**active tap（可改/吞事件）必须有 Accessibility 权限，Input Monitoring 单独不够**
——v1 只请求 AX 一个权限面。未签名 app TCC = 路径档记账（同路径重建/Sparkle
原地更新可保授权；移动/改 id 失效）——诚实文档化（§8 R5）。

## 2. Owner 决策记录与 controller 裁决

- 2026-12-23：owner 批量拍板「都做了吧，中间别停了」——全部中间 HARD GATE 豁免；
  controller 自裁并留档，owner 终验收可否决（批量裁决 R1–R4，R1 已覆盖为
  「ff 合并后及时 push」，owner 2026-12-24）。
- **D1 权限面 = 只请求 Accessibility**（采纳 builder check 建议①）：
  `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])` 登记 +
  pane URL `…?Privacy_Accessibility`；**不**单独请求 Input Monitoring（active tap
  反正要 AX；AX 授权实证联动 post-access，note.com）。引导沿 ColorPicker 先例
  模板（activate 先行 → NSAlert → 「去授权」URL → 「授权后需重启」文案）；
  capability-driven：preflight 有陈旧 false 陷阱 → **以实际 tapCreate 成败为准**
  + 低频轮询 `AXIsProcessTrusted` 自动恢复。
- **D2 v1 范围 = 方案 A 纯 key→key**（采纳建议②并收紧）：映射表条目 =
  **源 keyCode → 目标 keyCode**（无修饰条件——修饰条件组合键 ⌘⇧X→Y 属方案 B
  fast-follow，v1 不做，避免 flags 匹配边缘面）；tap 内**原位改 keyCode**
  （`kCGKeyboardEventKeycode` 字段，down/up 同表同改），**重映射路径零
  CGEventPost**（不需要 post 权限细节/回环处理）。**key→action 亦不做 v1**
  （builder check 标「可选」——裁决：不做，v1 保持纯改码路径；action 类需求
  与 B 一起评估）。方案 C（Karabiner-lite 规则语言）**拒绝**。
- **D3 逃生门（硬性，采纳建议③）**：① 面板 toggle 恒可达（remap 只动键盘，
  鼠标永远可达面板/窗口）；② 回调内处理 `kCGEventTapDisabledByTimeout` /
  `kCGEventTapDisabledByUserInput` → `CGEventTapEnable(tap, true)` 立即重启用
  （Hammerspoon/Grip 生产模式）。**watchdog 轮询与 panic 热键 v1 不带**
  （fast-follow 候选）；停用开关 = 摘 tap（`CGEvent.tapEnable(false)` + 摘
  runloop source，状态持久化）。
- **D4 存储 = UserDefaults JSON**（沿 ColorHistory/TextHistoryStore 先例）：
  Kit 层 store（编码/解码/持久化纯逻辑可测）+ app 层会话消费。不引入文件/
  App Group（无共享需求）。
- **D5 category = `.system`**（builder check 建议 `.utilities` 沿 mouse-utils/
  zoomit，controller 改判）：全局输入层工具语义上就是系统级；`.system` 枚举
  值自 Phase 0 定义至今零实例，⑮ 为首个。
- **D6 保留键校验 = 警告不阻塞**：内置 5 个 Carbon 热键（⌥⇧C/O/M/Z/L）的
  keyCode 若被纳入映射表 → 热键行为改变（tap 改码先于 Carbon 匹配）。Kit 层
  纯逻辑校验 API（`ReservedKeys` 常量 + 冲突检测），UI 显示警告行、允许保存
  （用户自决）；不硬阻塞。
- **D7 secure input / IME = 文档化零代码**：密码框聚焦时 key 事件不到 tap
  （remap 静默暂停——正确的安全行为，不绕过）；CJK 组字期间 remap 字母键可能
  干扰组字（无公开探测 API，Karabiner 以 per-rule 开关处理，超 v1）。§9 已知
  限制如实写入设置窗帮助文案。
- **D8 无 Carbon pause 热键**：鼠标可达逃生门已覆盖锁死最坏情形；pause 热键
  （id 6 候选 ⌃⌥⌘K）留 v1.x 评估呈报 owner。

## 3. 范围（v1 钉死）

**做**：key→key 映射表（增删改、启停）+ session tap 引擎 + AX 权限引导 +
设置窗（Hosts 模式）+ 面板图标/路由 + 保留键警告 + UserDefaults 持久化。

**不做**（非目标）：修饰条件组合键 / flagsChanged remap（CapsLock→Ctrl 类）/
layer / key→action / 规则语言 / per-app 条件 / 导入导出 / 多配置文件——全部
fast-follow 候选（B 方案）或另立评估。

## 4. 技术设计

### 4.1 Kit 层（纯逻辑，headless 可测）—— `Sources/HandyBarKit/KeyboardManager/`

- **`RemapRule`**（值类型，Codable）：`sourceKeyCode: Int` / `targetKeyCode: Int`；
  校验：`sourceKeyCode != targetKeyCode`（自映射拒绝）、keyCode 合法域
  （0...127，超出拒绝——`CGEventTypes` 虚拟 keyCode 域）。
- **`RemapTable`**（值类型，Codable）：`[RemapRule]`；
  - `lookup(keyCode:) -> Int?`（O(1) 字典或线性——N 小，线性即可，钉死查表
    语义：重复源以最后一条为准？**否**——添加时即拒绝重复源，表内源唯一）；
  - `adding(_:) -> RemapTable?` / 校验 API：重复源拒绝、自映射拒绝；
  - `conflictsWithReservedKeys() -> [Int]`（D6：与内置热键 keyCode 的交集，
    警告用）。
- **`ReservedKeys`**：内置 Carbon 热键 keyCode 常量表（kVK_ANSI_C=8 / O=31 /
  M=46 / Z=6 / L=37——Events.h 钉值，2026-12-24 勘误）+ 修饰符说明注释。
- **`KeyName`**：keyCode → 显示名纯函数（`name(for: Int) -> String?`；覆盖
  ASCII 字母/数字/常见特殊键 ~80 项；未知 keyCode 返回 nil → UI 显示
  `KeyCode 99` 兜底）。测试抽样断言。
- **`RemapStore`**：UserDefaults JSON 编解码（`encode(table:)` / `decode(Data?)
  -> RemapTable`，坏数据 → 空表 + 诚实日志，不 crash）+ 启用状态键。

### 4.2 App 层（薄胶水，沿惯例不单测，走 owner GUI 验收）—— `Sources/HandyBar/KeyboardManager/`

- **`KeyboardManagerSession`**（`@MainActor final class: NSObject,
  ObservableObject`——沿 LauncherSession 形态；NSWindowDelegate 不需要但
  NSObject 沿惯例保留）：
  - tap 生命周期：`CGEvent.tapCreate(tap: .cgSessionEventTap, place:
    .headInsertEventTap, options: .defaultTap, eventsOfInterest: (1<<keyDown)|
    (1<<keyUp), callback:, userInfo:)`（**session 位置**——HID 文档称 root-only，
    builder check 实证非 root 可建但照用出货位置 session）；CFMachPort →
    runloop source（commonModes）→ `CGEvent.tapEnable`。
  - 回调（静态 C 函数 + userInfo 状态盒，沿 HotKeyRegistrar.HandlerBox 先例）：
    disable 事件 → re-enable（D3）；keyDown/keyUp → `RemapTable.lookup` 命中 →
    `CGEventSetIntegerValueField(event, kCGKeyboardEventKeycode, target)` →
    `Unmanaged.passUnretained(event)` 放行；未命中透传。**热路径零 I/O 零锁**
    （表为不可变值类型快照，会话内 atomically 交换）。
  - 权限：`AXIsProcessTrusted` 低频轮询（1s Timer，非热路径）驱动状态行 +
    授权后自动拉起 tap；`showPermissionAlert()` 沿 ColorPicker 模板
    （HandyBarApp.swift:401-427：activate 先行 → NSAlert → request 系 API 登记
    → pane URL → 「授权后需重启 HandyBar」文案如实）。
  - 启用开关：停用 = tapEnable(false) + 摘 source（持久化）；启用 = 完整拉起。
    （收口注记，终审 Minor-2：实施定钉 **disable-only**——停用仅 tapEnable(false)
    + 清 box.tap，摘 source 留 teardown；重启用走 startTap 快照校验路径。计划
    Step 1 本就二选一钉死 disable-only，实施合规，本行措辞以实施为准。）
- **`KeyboardManagerWindowView`**（Hosts 模式：视图零业务逻辑，只消费会话公开
  面）：映射列表（源键名 → 目标键名 + 删除钮）+ 添加区（源键**录制捕获**：
  「录制」按钮态 → 本地 NSEvent monitor 捕获下一 keyDown 的 keyCode + KeyName
  显示；目标键同法）+ 启用 toggle + 权限状态行 + 「去授权」按钮 + 保留键警告
  行（D6）+ 已知限制帮助文案（D7：secure input / IME / 未签名 TCC 路径档）。

### 4.3 接线（T3）

- `BuiltInModules.all` +1：`KeyboardManagerModule`（id `"keyboard-manager"` /
  titleKey `"module.keyboard-manager.title"` / **category `.system`** / phase 3 /
  available）+ 头注释更新（12 modules）。
- `HandyBarPanelView.moduleIcons` +1（SF Symbol `"keyboard"`）+
  `moduleWindowRouting` +1（标准 Window 路由——⑮ 有设置窗，**不需要** launcher
  式 onTap 特例）。
- `HandyBarApp.swift`：`@StateObject private var keyboardManager =
  KeyboardManagerSession()` + `Window(id: "keyboard-manager")` scene（沿
  mouse-utils/hosts 形态）+ `HANDBAR_OPEN_KEYBOARD_MANAGER=1` 启动钩子 +
  environmentObject 注入。
- xcstrings（现 196 keys 基线）：`module.keyboard-manager.title` /
  `window.keyboard-manager.title` / UI 字符串 ~8-10 键（en + zh-Hans 双份，
  字母序位手动插入，extractor 噪声丢弃惯例）。

## 5. 测试策略（repo 惯例：Kit 纯逻辑 + XCTest，app 层薄不单测）

Kit 测试（`Tests/HandyBarKitTests/KeyboardManager*Tests.swift`）预估 ~14 测：
RemapRule 合法/自映射拒绝/keyCode 域越界拒绝；RemapTable lookup 命中/未命中/
重复源拒绝/添加校验；ReservedKeys 冲突检测（含 C/O/M/Z/L 各一 + 空交集）；
KeyName 抽样（字母/数字/Return/未知 nil）；RemapStore JSON 往返/坏数据→空表/
启用状态。全部精确断言（沿 LauncherFuzzyTests 钉值惯例）。

app 层（tap/权限/UI）无法 headless 验证 → owner GUI 验收 §9 模式。

## 6. 三门（每任务 + 收口）

1. `xcodebuild -project HandyBar.xcodeproj -scheme HandyBar -configuration Debug
   build CODE_SIGNING_ALLOWED=NO`（零新 warning）
2. `python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings`
3. `-scheme HandyBar test -only-testing:HandyBarKitTests`（现基线 306-1S-0F；
   全套 ~20min——CoreML 24MP 内存测试 ~16min；后台无上限跑 + 日志重定向；
   `CoreMLPerfTests.test_per_tile_prediction_512` 已知环境 flake，quiet-window
   复跑 PASS = 非回归）

**注意**：新增 Swift 文件 → `xcodegen generate` 先行（pbxproj gitignored，
目录 glob 生成；project.yml 无需改动）。

## 7. Owner GUI 验收清单（§9 模式，末尾停止点）

1. 权限引导全链：首次「去授权」→ alert → 系统设置 Accessibility 列表出现
   HandyBar → 勾选 → **重启 app**（陈旧 false 陷阱）→ 状态行翻绿 → tap 拉起。
2. 重映射生效：建一条映射（如 A→Z 不可行——物理键位；用 1→2 之类安全对）→
   目标 app 打出映射后字符；down/up 同改验证（无卡键）。
3. autorepeat：长按映射源键，重复事件同样映射。
4. 停用开关：toggle 停用 → 映射立即失效；重启 app 后状态持久。
5. 逃生门：错误映射表导致键盘异常时，鼠标可达面板 → toggle 停用恢复。
6. tap 自动禁用恢复：（可选构造）慢回调场景后 re-enable 生效。
7. secure input：密码框聚焦时 remap 静默暂停（预期行为，非 bug）。
8. 保留键警告：映射 ⌥⇧L 的 L 键 → 警告行出现 + launcher 热键行为变化确认。
9. 未签名 TCC：重建同路径 app 后授权保留确认（路径档行为）；移动 app 后失效
   → 重新引导路径可用。
10. `HANDBAR_OPEN_KEYBOARD_MANAGER=1` 钩子直开设置窗。
11. 禁用修复流（T2 评审 Critical 修复验收项，2026-12-25）：启用 → 禁用 →
    增/删规则 → 重新启用 → **新表立即生效**（禁用期间新增的映射生效；已删除
    的映射不再触发；无旧快照残留）。

## 8. 风险（builder check R1–R10 摘要，缓解已入设计）

R1 secure input 阻断（D7 文档化）/ R2 tap 超时自动禁用（D3 回调 re-enable 硬性）/
R3 与 5 个 Carbon 热键交互（D6 警告）/ R4 AX 权限 UX 陈旧值（D1 capability-
driven + 轮询）/ R5 未签名 TCC 路径档（诚实文档化 + Sparkle 原地更新优势 +
`tccutil reset Accessibility com.exitcode139.handybar` 自助）/ R6 IME 干扰
（D7）/ R7 锁死（D3 鼠标逃生门）/ R8 回环（v1 无 post 路径，天然免疫）/
R9 多 tap 共存（head insert 先见，正常）/ R10 MAS 不可行（无关——站外分发）。

## 9. 已知限制（设置窗帮助文案如实呈现）

- 密码框等 secure input 场景 remap 暂停（系统安全行为）。
- CJK 组字期间 remap 字母键可能干扰组字（无公开探测 API）。
- 修饰键（⌘/⌥/⇧/⌃/CapsLock 本身）不可重映射（v1 纯 key→key）。
- 授权绑定文件路径（未签名）：移动 app / 改 bundle id 需重新授权。

## 10. SDD 任务拆分（预估）

- **T1 Kit**：RemapRule/RemapTable/ReservedKeys/KeyName/RemapStore + ~14 测
  （TDD；xcodegen 后跑 Kit 套件）。
- **T2 app 层**：KeyboardManagerSession（tap 引擎 + 权限 + re-enable）+
  KeyboardManagerWindowView（Hosts 模式）。
- **T3 接线**：BuiltInModules/图标/路由/scene/钩子/xcstrings + 三门全量 +
  xcodegen。

## 11. 引用

- builder check 报告（SDK 行号/权限矩阵/探针/风险表全量）：
  `.superpowers/sdd/2026-12-24-handybar-phase3-keyboardmanager/builder-check.md`
- WWDC19 #701（listen-only→IM / modifying→AX）；Parley PR#95 实测矩阵；
  note.com macOS 27.2 实测（AX 翻转 post-access + 陈旧 preflight）——URL 全量
  见 builder check §Citations。
- repo 先例：ColorPicker 权限 alert（HandyBarApp.swift:401-427）/ Hosts 设置窗
  （HostsWindowView.swift）/ HotKeyRegistrar.HandlerBox（状态盒）/
  LauncherSession（@MainActor NSObject ObservableObject 会话形态）。