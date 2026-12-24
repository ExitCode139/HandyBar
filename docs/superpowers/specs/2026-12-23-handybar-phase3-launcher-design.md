# HandyBar Phase 3 · ⑭ Launcher（应用快速启动）设计

> 上游决策：roadmap §5.5 Phase 3 B 级模块；⑪ MouseUtils / ⑬ ZoomIt 已收官，
> ⑫ Quick Look 曾跳过（owner 2026-12-21，本批次重审）。本文 = ⑭。
> 状态：**批量豁免制 → 实施完成**（owner 2026-12-23「都做了吧，中间别停了」）
> ——设计批准 HARD GATE 豁免，本文裁决全部留档 §2/§11，owner 终验收可否决。
> 2026-12-24 收官：T1–T3 全评审 Approved + 全分支终审 **Ready to merge: Yes**
> （零 Critical/Important）；终审 M1（打字中移光标跨屏瞬移）已修（屏锁于
> show()，`69654e6`）。owner GUI 验收待终验收：§9 清单 9 项 + 终审追加残留
> 风险 3 项（每显扫描延迟=首显 sluggish 触发器 / 屏幕锁定行为 / 启动焦点交接）。

## 1. 意图与为什么

Spotlight / Alfred 式应用快速启动面板：全局热键 → 浮动搜索面板 → 键入模糊过滤
已安装应用 → ↵ 启动。项目基建全齐：Carbon 全局热键（4 实例在用，本模块 = 第 5
实例）、浮动 NSPanel 先例（×3）、LSUIElement hard-front 路由先例（ModuleWindow
文档化三件套）。**零 TCC 权限**（启动 app 走 NSWorkspace，无录屏/辅助功能需求）
——B 级模块中权限面最干净的一个。

## 2. Owner 决策记录

- 2026-12-23：owner 批量拍板「**都做了吧，中间别停了**」——全部中间 HARD GATE
  （设计批准 / 计划批准 / 执行方式选择 / 逐模块 GUI 验收）豁免；controller 自裁
  并留档，owner 在最终 main 上一次性终验收（批量裁决 R1–R4，见 .planning
  task_plan.md「批量任务」节）。
- **v1 范围 = controller 裁决**：仅应用搜索（已安装 .app 扫描 + 模糊过滤 +
  启动）。文件搜索、插件系统、计算器/网页搜索、从 launcher 启动 HandyBar 自身
  模块——均不做（§3 非目标）。
- **热键 = controller 裁决**：⌥⇧L（沿家族惯例 ⌥⇧C/O/M/Z；id 5，签名 "HBLN"）。
  ⌥Space 否决（全局干扰不间断空格输入），⌘Space 否决（Spotlight 保留）。
- **builder check 豁免裁决**：⑭ 基建与 MouseUtils/ZoomIt 高度同构（热键 +
  面板），风险低 → 不做独立 builder check；SDD 每任务 fresh-subagent 评审保留
  （质量安全网不变）。⑮ KeyboardManager 属全新权限面 → 保留独立 builder check。

## 3. 目标 / 非目标

**目标（v1）：**
- 按 ⌥⇧L / 点面板「Launcher」行 → 浮动搜索面板（光标所在屏顶部居中，
  Spotlight 式）出现，搜索框自动聚焦。
- 键入即模糊过滤已安装应用（子序列匹配 + 连续/前缀/词边界加分），top 8
  结果（图标 + 名称）。
- ↑↓ 选择、↵ 启动应用并收面板；ESC / 点面板外 / 再按热键 = 收起。
- 空查询 = 提示文案（不列全部应用）；无匹配 = 「无匹配应用」提示。
- 中英双语全覆盖；独立测试绿收口（roadmap §5.5 标准）。

**非目标（v1 不做）：**
- 文件/文件夹搜索（NSMetadataQuery / Spotlight 索引集成）——v1.1 候选。
- 从 launcher 启动 HandyBar 自身模块（openWindow 环境捕获复杂度；面板已提供
  模块入口）——v1.1 候选。
- 插件/扩展系统（PowerToys Run 式）、计算器、网页搜索、汇率转换。
- 热键自定义 UI——v1 固定 ⌥⇧L（与其余 4 热键模块一致）。
- 运行中应用状态识别/优先（重复启动已运行 app = 系统置前后，可接受）。
-  frecency/最近使用排序——v1 纯查询相关度排序。

## 4. 约束

- **零 TCC 权限**（诚实披露：B 级中唯一零权限面模块；NSWorkspace 启动 app
  无需授权）。
- Kit 层零 AppKit/SwiftUI（纯 Foundation——模糊评分纯函数）。
- 零新框架/target：HotKeyRegistrar（第 5 实例）、NSPanel 先例
  （PickerOverlayWindow / RegionSelectOverlayWindow / PointerRippleOverlayWindow）、
  NSWorkspace / FileManager（系统 API）。
- 模块独立：无跨模块依赖。
- LSUIElement 激活特性：沿 ModuleWindow 文档化 hard-front 先例（NSApp.activate
  请求 + makeKeyAndOrderFront + orderFrontRegardless）。
- macOS 15.0；无签名起步。
- 双语 en + zh-Hans（localization 门收口）。

## 5. 方案（已定）

**Launcher = Carbon 热键 + 浮动搜索 NSPanel + 模糊应用过滤 + NSWorkspace 启动**：

- **全局热键**：Carbon `RegisterEventHotKey`（`HotKeyRegistrar` 第五实例 ⌥⇧L，
  kVK_ANSI_L，signature "HBLN" / id 5，沿 HBPK=1 / HBOC=2 / HBMS=3 / HBZI=4
  先例）。热键本身无需 TCC；注册失败 → Logger.error 诚实日志，面板按钮不受
  影响（沿 L1 先例）。
- **索引**：FileManager 扫四根（/Applications、/System/Applications、
  /System/Applications/Utilities、~/Applications）收集 .app bundle →
  `Bundle(url:)` 读 bundleIdentifier，显示名 = 文件系统 displayName（系统本地
  化）→ 按 bundleIdentifier 去重。**每次显示重建索引**（成本低、无过期状态；
  实测 >100ms 则改首显构建 + 缓存，L4）。
- **模糊评分（Kit 纯函数）**：大小写不敏感子序列匹配；评分 = 每命中字符基础分
  + 连续命中 run 加分 + 词边界（空格/camelCase 边界）加分 + 前缀命中加分；
  无匹配 → nil。排序 = 分数降序，平票按名称升序确定性 tiebreak（测试稳定）。
- **面板**：`LauncherPanelWindow`（NSPanel subclass，canBecomeKey = true，
  level .floating，hidesOnDeactivate = false）+ SwiftUI 内容视图（搜索框 +
  结果列表）。几何：宽 620，**光标所在屏**顶部居中（沿 ZoomIt 多屏裁决），
  顶距 = visibleFrame 高 22%；高度动态（≤8 结果 × 行高 40 + 搜索区，上限
  ~420）。
- **激活时序**：显示 = NSApp.activate(ignoringOtherApps:) 请求 +
  makeKeyAndOrderFront + orderFrontRegardless（ModuleWindow 先例三件套）。
- **输入**：搜索框自动聚焦（成为 first responder）；↑↓ 移动选择（首显自动选
  第一条）；↵ = NSWorkspace.openApplication 启动 → 收面板 → NSApp.deactivate
  还焦点；ESC = 收起；面板 resignKey（点外）= 收起；显示中再按 ⌥⇧L = 收起
  （toggle）。
- **结果行**：图标 24pt（NSWorkspace.icon(forFile:) 按行懒加载）+ 名称；选中
  行高亮 = secondary 0.15 圆角（沿面板 hover idiom）。
- **空查询**：仅提示文案，不列结果。**无匹配**：「无匹配应用」。

**否决的替代方案：**
- **⌥Space 热键**：全局干扰不间断空格输入（Alfred 默认即此，用户须改键）→
  沿家族惯例 ⌥⇧L。
- **Window scene（Window id）而非 NSPanel**：launcher 需 canBecomeKey +
  floating level + resignKey 监听，Window scene 不满足 → NSPanel（先例 ×3）。
- **v1 含文件搜索**：NSMetadataQuery 引入索引依赖 + 潜在全盘访问权限面 +
  结果噪声 → 递延 v1.1，v1 保持零权限面。
- **v1 含模块启动**：openWindow 为 environment-only，跨会话捕获增耦合；面板行
  已是模块入口 → v1.1 候选。
- **索引持久缓存**：引入过期状态（装/卸 app）+ 失效逻辑；四根扫描成本低 →
  每次显示重建。

## 6. 架构

### Kit 层（HandyBarKit/Launcher/）

- `LauncherModule`（入 BuiltInModules.all，第 11 模块）：id `"launcher"` /
  titleKey `module.launcher.title` / category **`.productivity`** / roadmapPhase 3
  / `.available`；BuiltInModules 头部注释同步（10 → 11 模块）。
- `LauncherFuzzy`（纯值 + 纯函数，可测）：
  - `score(query: String, candidate: String) -> Int?`——nil = 无匹配；评分构成
    见 §5（具体权重 plan 钉值 + 测试钉序）。
  - `rank<T>(query: String, items: [T], name: (T) -> String, limit: Int) -> [T]`
    ——泛型排序（分数降序 + 名称升序 tiebreak + limit 截断），保原元素。
- **无 controller**：v1 无设置、无状态面（沿 MouseUtils/ZoomIt；热键失败 =
  日志 only）。

### App 层（Sources/HandyBar/Launcher/）

- `LauncherSession`（对照 MouseUtilsSession/ZoomItSession）：热键注册（第五
  实例）+ 面板生命周期 + 查询状态（ObservableObject：query / results /
  selection）+ show/hide/toggle 编排 + 启动动作。
- `LauncherAppIndex`：四根扫描 → `[LauncherApp]`（name / bundleID / url；图标
  懒加载）；bundleIdentifier 去重。根列表可注入（测试用临时目录夹具）。
- `LauncherPanelWindow`（+ `LauncherPanelView`）：NSPanel subclass + SwiftUI
  内容（搜索框 + 结果行 + 空提示/无匹配态）。
- 接线（HandyBarApp.swift，沿 10 模块管线）：`@StateObject LauncherSession` +
  面板注入 `.environmentObject(launcher)`（沿 awake 先例）+ 钩子
  `HANDBAR_OPEN_LAUNCHER`（第 11 个，启动即显面板）+ 头部注释同步。
- 路由：`HandyBarPanelView` 特殊分支——`"launcher"` **不走** moduleWindowRouting
  （无 Window scene），onTap 直接经 environmentObject 调 `launcher.toggle()`；
  `moduleIcons` +1 `"launcher": "magnifyingglass"`（现注释已预留「⑭⑮ add their
  mappings when they ship」）。
- **不新增 Window scene**（launcher = 面板 only）。

### 本地化（键数 192 → ~195；纯追加字母序，plan 定稿逐字表）

候选键（3 个）：`module.launcher.title` / `launcher.search.placeholder` /
`launcher.no-matches`。快捷键提示（↑↓ ↵ esc）为语言无关符号，**不建键**（硬
编码于提示行）。

## 7. 测试策略

- **Kit**：`LauncherFuzzyTests`（~10 条 **TDD RED→GREEN**）：子序列命中/未命中、
  大小写不敏感、连续 run 加分定序、前缀加分、词边界加分、平票 tiebreak 确定
  性、limit 截断、rank 泛型保元素、空串 query 行为钉死、特殊字符/emoji 候选名。
- `ModuleRegistryTests` +1（`test_launcher_is_available_phase3`）+ 不变量注释
  同步（no_planned_modules_remain，10 → 11）。
- **全量预期**：293 → **~303 executed / 1 skipped / 0 failures**（安静协议；
  精确数 plan 钉）。
- **冒烟**：`HANDBAR_OPEN_LAUNCHER` 钩子（只写不跑，沿先例）。
- **不可自动化面（诚实 TDD 说明，沿先例）**：面板外观/聚焦/hard-front 行为、
  热键全局生效、启动与焦点归还、多屏几何 = owner GUI 验收（§9），不进单测。

## 8. 已知限制

- L1：**热键冲突 = 日志 only**——⌥⇧L 被占用时 RegisterEventHotKey 失败 →
  Logger.error + 面板按钮不受影响（沿先例）。
- L2：**LSUIElement 激活特性**——hard-front 三件套 best-effort；极端配置
  （Stage Manager / 全屏 app 上方）仍可能不置顶，首跑校正（沿 ModuleWindow
  文档）。
- L3：**无运行状态识别**——重复启动已运行 app = 系统置前（可接受，不重复实例）。
- L4：**扫描性能未实测**——四根扫描预期 <100ms；实测超标改首显构建 + 缓存。
- L5：**Secure input 未验证**——密码框安全输入期间 Carbon 热键投递可能被系统
  抑制（沿 ZoomIt L5）；首跑校正。
- L6：**图标懒加载闪帧**——结果行首显可能 1 帧无图标（NSWorkspace 缓存预热），
  可接受。

## 9. Owner GUI 验收清单（批次终验收，沿先例）

1. 面板「Launcher」行可点 → 搜索面板出现（双语标题，光标所在屏顶部居中）。
2. 聚焦其他 app 按 ⌥⇧L → 面板出现（全局热键）；再按 = 收起（toggle）。
3. 键入模糊过滤：前缀/连续/词边界/大小写不敏感均命中；top 8；↑↓ 选择跟随。
4. ↵ 启动目标 app + 面板收起 + 焦点归还目标 app；已运行 app 重复启动 = 置前。
5. ESC / 点面板外 / 热键 = 三种收起路径。
6. 空查询 = 提示文案；无匹配 = 「无匹配应用」。
7. 搜索框自动聚焦（面板出现即可键入）。
8. 多显示器（如有）：面板出现在光标所在屏。
9. 中文界面全键覆盖（切 zh-Hans 过一遍）；英文界面核对。

## 10. 留给 builder 的（未来候选，非 v1）

- 文件/文件夹搜索（NSMetadataQuery + Spotlight 索引）。
- 从 launcher 启动 HandyBar 自身模块。
- 插件系统 / 计算器 / 网页搜索。
- frecency 排序、运行中应用状态识别与优先。
- 热键自定义 UI。
- 索引缓存 + 增量刷新（若扫描变慢）。

## 11. Controller 裁决（owner 可否决）

以下为「不改做什么」的实现细节，controller 自裁，plan 阶段钉值：
- **评分权重细节**（基础/run/边界/前缀加分具体值，plan 钉 + 测试钉序）。
- **结果上限 = 8、行高 40、面板宽 620、顶距 = visibleFrame 高 22%**（Spotlight
  idiom 近似）。
- **图标 = NSWorkspace.icon(forFile:) 24pt 懒加载**。
- **索引 = 每次显示重建**（L4 实测超标再改缓存）。
- **启动后焦点归还 = NSApp.deactivate**（openApplication 默认配置已激活目标）。
- **category = .productivity**。
- **图标 symbol = magnifyingglass**（区别于 ZoomIt plus.magnifyingglass）。
- **本地化 3 键**（title / placeholder / no-matches；快捷键提示语言无关不建键）。
- **空查询不走 scorer**（app 层直接显示提示）。
- **tiebreak = 名称升序**（确定性，测试稳定）。