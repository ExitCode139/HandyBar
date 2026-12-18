# HandyBar Phase 2 · 地基⑦ 设计：PowerRename 批量重命名（A 级模块第四个）

> 2026-12-17 · 状态：**owner 批准（2026-12-17）**（builder check 2026-12-17 已完成：Q1 链式/交换 = owner 拍板严格跳过；Q2 正则模板语义 / Q3 大小写自碰撞 / Q4 列表生命周期 = 主代理裁决回填） · 分支：`phase2-powerrename`（自 main `0a0dc60`）
> 上游决策：roadmap「⑦ A 级模块逐个上线」（主设计文档 §5.2 Phase 2 表：awake → ColorPicker → PowerOCR → **PowerRename** → ImageResizer → LightSwitch → Hosts；④⑤⑥ 已按此表落地）。
> owner 拍板（2026-12-17）：**v1 范围 = 最小集**——字面查找/替换 + 正则开关 + 实时预览表 + 应用 + 撤销日志 + 冲突跳过报告；默认提案（实时预览、应用前确认、撤销日志、同名冲突跳过不覆盖）随选项一并通过。

## 1. 背景与定位

PowerRename 是路线图指定的第四个 A 级模块。macOS 等价物是 PowerToys PowerRename——
差异化定位（沿可行性评估 §3.3）：**把批量重命名收进统一菜单栏工具箱**，不与任何
Finder 增强套件拼右键菜单生态。

可行性评估分级（§3.2）：**A 级，0.5–1 周，FileManager + NSRegularExpression，
纯用户态公开 API**——剩余 planned 模块（image-resizer / light-switch）中技术路径最浅的一个。
零新增权限：FileManager 重命名不需要 TCC；NSOpenPanel 用户选定的路径由系统授予访问
（若受保护目录首次访问仍弹系统提示，属正常 TCC 行为，无需自定义 onboarding——
与录屏权限的常驻 preflight 模式不同）。

**形态约束（关键裁决）**：PowerToys PowerRename 深度绑定 Finder 右键菜单
（Finder Sync 扩展），但扩展要求签名 + Team ID——与「无签名起步」owner 裁决冲突，
该路线事实排除。形态定为**独立模块窗口**（沿 Upscaler 窗口先例）：菜单栏面板模块行
打开窗口，拖入文件/文件夹 + NSOpenPanel 添加。无热键（v1 无常驻表面需求，
面板路由即入口；PowerToys 本体亦无热键）。

## 2. 目标 / 非目标

**目标**：
- G1 批量重命名窗口：添加文件（拖拽 + NSOpenPanel 选文件/选文件夹）→ 配置规则
  （查找文本 / 替换文本 / 正则开关）→ **实时预览表**（旧名 → 新名 + 状态行）→
  应用前确认（将改 N / 跳过 M）→ FileManager 执行 → 结果汇总（成功/跳过/失败）。
- G2 冲突与非法语义（A1 诚实）：同名冲突（磁盘已存在或计划内重复）→ **跳过不覆盖** +
  报告原因；非法结果名（空 / 含 `/` 等）→ 标记错误行跳过；应用失败逐文件 Logger 记录，
  绝不伪造成功。
- G3 撤销日志：最近一批重命名**会话内**可撤销（逆向 move + 同样冲突检查），
  应用重启即失效（如实记录，不假装持久）。
- G4 模块行 `power-rename` planned → available，菜单面板路由 + 冒烟钩子 + 本地化键
  走既有上线流水线（沿 PowerOCR T6 全套先例）。

**非目标**：
- Finder 右键集成 / Finder Sync 扩展（签名约束排除，见 §1）。
- 前缀/后缀、大小写转换、序号、日期令牌、本地化变换——owner 最小集裁决；
  均为未来候选，不在 v1。
- 子文件夹递归处理（选文件夹 = 仅顶层常规文件）。
- 跨重启撤销持久化。
- 热键（v1 无常驻表面）。
- 大小写不敏感匹配开关（v1 固定区分大小写——预览表保证全部变更可见，
  记入已知限制 §7；未来候选）。
- 每行勾选启用/停用（v1 列表 = 全部参与，剔除 = 从列表移除该行）。

## 3. 决策

### D1 形态：独立模块窗口（主代理裁决，约束裁决非口味裁决）

`Window(id: "power-rename")` scene + 面板模块行路由（沿 `power-ocr` 路由先例）+
`HANDBAR_OPEN_POWERRENAME` 冒烟钩子。默认尺寸提议 **720×540**（预览表需要宽度；
计划阶段钉死）。文件入口双通道：
- **拖拽**：文件/文件夹拖入窗口（沿 Upscaler 拖入区先例）；仅 POSIX 常规文件参与
  （目录含 `.app`/`.bundle` 忽略并 Logger 记录）；同 URL 去重。
- **NSOpenPanel**：「添加文件」（canChooseFiles，多选）+「选择文件夹」
  （canChooseDirectories，枚举顶层常规文件，不递归）。

### D2 规则模型（Kit 纯函数，可单测）

```swift
struct RenameRule { var find: String; var replace: String; var useRegex: Bool }
```

- 作用对象 = **文件名 basename（含扩展名），路径不变**（主代理裁决：与 PowerToys
  行为一致，扩展名可被模式匹配到——预览表全透明）。
- `useRegex = false`：字面全量替换（区分大小写）；`useRegex = true`：
  NSRegularExpression 全量匹配替换（语法错误 → 整表标记规则错误，应用禁用）。
  正则模式替换串走**模板语义**（`$1` 捕获引用，`string(byReplacingMatches:withTemplate:)`
  自然实现——主代理裁决，builder check Q2：行业惯例（PowerToys/sed/.NET 同构）；
  字面 `$` 的重解释透明性由实时预览表保证，A1 不受损；UI 附一行 `$1` 提示文案）。
- `find` 为空 → 规则未定义：全部文件按「无变化」列出（**修订 B，owner 裁决
  2026-12-17 GUI 验收**——原「预览空表」与拖入即列的预期冲突；PowerToys 式，
  拖入文件立即可见）+ 应用禁用 + 提示文案（不当错误行）。
- 新名 == 旧名 → 状态「无变化」（应用时跳过，不计入失败）。

### D3 计划与应用（Kit，FileManager，零 AppKit）

- `RenamePlanner.plan(files: [URL], rule: RenameRule) -> [RenameItem]`——纯函数：
  逐项产出 `(oldURL, proposedNewName, status)`；status ∈ `ready / noChange /
  conflict / invalid / ruleError`。冲突判定 = 目标路径磁盘已存在（**排除自身 =
  同文件判定**：NSURL resource identifier 比对，覆盖大小写不敏感卷上的
  case-variant 自碰撞——主代理裁决，builder check Q3）**或** 计划内新名重复
  （先产出者保留，后产者 conflict——顺序 = 文件列表顺序，如实记录；
  重名检测尊重卷的大小写敏感性）。大小写专属重命名（`file.txt → FILE.TXT`）=
  `ready`（moveItem 元数据级成功），非 conflict 亦非 noChange（noChange = 精确
  字符串相等）。**同批链式/交换**（A→B 且 B→C，或 A↔B）按「目标磁盘存在」
  → conflict 跳过，不做两阶段临时名 staging——owner 拍板（builder check Q1，
  2026-12-17），记 §7。
- `apply`：逐文件 `FileManager.moveItem`；部分失败不阻塞整批（逐项结果 +
  Logger 诚实记录）；成功项产出撤销记录 `[(oldURL, newURL)]`。
- `undo(batch:)`：逆向 move，复用同一冲突规则（旧路径被占 → 跳过 + 报告）；
  返回逐项结果。

### D4 预览与应用 UX

- 预览表实时重算（纯函数、千文件内开销可忽略，无需 debounce——builder 定实现）。
  行状态着色/图标：ready / noChange（弱化）/ conflict / invalid / ruleError。
- **应用前确认**（owner 通过默认）：确认对话框呈「将重命名 N 项，跳过 M 项
  （冲突 c / 无变化 u / 非法 i）」→ 确认才执行。
- 执行后**结果汇总**：成功/跳过/失败计数 + 失败原因摘要 + 「撤销上一批」按钮。
- **应用后状态（列表跟随磁盘现实）**：apply 成功后列表 URL 更新为新路径、规则
  保留、重新 plan（可立即做第二段变换）；undo 后回退旧路径再 plan；失败项留在
  原 URL（磁盘现实）——主代理裁决（builder check Q4），避免「列表陈旧 →
  二次应用全失败波」。

### D5 撤销：会话内最近一批（主代理裁决）

- App 级持有（窗口关闭/重开不丢；**应用重启失效**——不做持久化，PowerToys 亦无
  跨重启撤销；记入 §7）。撤销槽仅最近一批：应用 B 批后 A 批不可撤销
  （列表跟随磁盘现实，见 D4）。
- 撤销按钮可用条件 = 批次存在且未撤销；撤销执行时逐项冲突重检（期间文件被移动/
  占用 → 跳过 + 报告，不伪造）。

### D6 上线流水线（沿 PowerOCR T6 全套先例）

模块 flip（TDD：ModuleRegistryTests planned 列表移除 + available 测试）→
`moduleWindowRouting["power-rename"]` → `HANDBAR_OPEN_POWERRENAME` 钩子 →
冒烟用例（只写不跑，owner GUI 人工验收）→ xcstrings 新键
（`extractionState: "manual"`，干净基线纪律）→ 本地化门（96 → 估 ~110 键，
清单计划阶段钉死）+ 脚本单测门。

### D7 本地化（估 ~14 键，计划阶段钉死清单）

窗口标题、拖入提示、添加文件/选择文件夹、查找/替换标签、正则开关、
预览表头、行状态词（无变化/冲突/非法/规则错误）、应用、确认文案、
结果汇总、撤销、空态等。中英双语逐键过 `check_localization.py`。

## 4. 架构落点

```
Sources/HandyBarKit/PowerRename/
  RenameRule.swift        —— 规则模型 + 校验（纯）
  RenamePlanner.swift     —— plan/apply/undo + RenameItem/结果模型（FileManager，零 AppKit）
Sources/HandyBar/PowerRename/
  PowerRenameWindow.swift —— SwiftUI 窗口内容（文件列表/规则输入/预览表/确认/汇总/撤销）
Sources/HandyBar/App/HandyBarApp.swift        —— Window scene + 撤销持有者 + 接线（仅增）
Sources/HandyBar/App/HandyBarPanelView.swift  —— 路由 +1 行
Sources/HandyBarKit/Modules/BuiltInModules.swift —— power-rename flip
Tests/HandyBarKitTests/RenamePlannerTests.swift   —— 临时目录 fixture 单测
Tests/HandyBarKitTests/ModuleRegistryTests.swift  —— flip（TDD）
Sources/HandyBar/Resources/Localizable.xcstrings  —— +~14 键
UITests/HandyBarUITests/SmokeUITests.swift        —— POWERRENAME 用例（只写不跑）
```

零外涉：ColorPicker / Awake / PowerOCR / Upscaler / Settings / Sparkle 行为一行不动
（上线流水线文件除外——沿用先例的仅增改动）。

## 5. 测试策略

**Kit 单测（核心，临时目录 fixture，无 TCC/AppKit 依赖）**：
- 字面替换（多处匹配/无匹配/含空格与中文）；正则替换（特殊字符转义、多匹配、
  语法错误 → ruleError）；basename-only（路径不变断言）。
- noChange 判定；invalid（结果空名/含 `/`）；conflict（磁盘已存在/计划内重复/
  排除自身）；find 为空 → 规则未定义语义。
- **大小写专属重命名 = ready**（resource identifier 同文件排除，非虚假 conflict；
  builder check Q3）；**链式/交换 = conflict 跳过**（owner 拍板语义钉死）。
- 正则**模板语义**（`$1` 捕获引用替换；builder check Q2 钉死后测试矩阵明确）。
- apply：全成功/部分失败（逐项结果 + 不阻塞）；undo：往返一致/旧路径被占跳过/
  批次不存在幂等。
- 模块 flip：`test_powerrename_is_available_phase2`（沿 PowerOCR flip 先例）。

**App 层**：build + build-for-testing 绿；冒烟用例只写不跑；
owner GUI 人工验收（拖拽/选夹/预览/确认/应用/撤销/冲突报告/双语）。

## 6. 约束

- 部署目标 macOS 15.0（沿既有）；SwiftUI 窗口 + Kit 纯函数分层（沿先例）。
- **零新增权限**；无签名起步约束 → 禁一切扩展形态（D1 裁决的根据）。
- 零 Upscayl AGPL 污染；中英双语过本地化门；A1 诚实（失败/冲突/非法全如实呈报，
  绝不伪造成功或静默吞错）。
- Kit 零 AppKit（os Logger 允许，沿先例）；xcstrings 干净基线纪律。

## 7. 已知限制（如实记录进文档与 UI 文案，不假装）

- **无 Finder 右键集成**：必须打开窗口手动添加文件（形态约束的直接代价；
  未来若签名/公证落地可重估 Finder Sync 路线）。
- 选文件夹不递归子目录（顶层常规文件）。
- 撤销仅会话内最近一批，重启失效。
- 匹配固定区分大小写（无开关；预览表保证透明）。
- 前缀/后缀/大小写/序号/日期令牌不在 v1（owner 最小集裁决）。
- 受保护目录（Desktop/Documents/Downloads）首次访问可能弹系统 TCC 提示——
  正常 macOS 行为，非本模块缺陷。
- **同批链式/交换不支持**：A→B 且 B→C（或 A↔B 交换）按冲突跳过——PowerToys
  以两阶段临时名 staging 支持，本模块有意不实现（owner 拍板 2026-12-17）。
- **剔行后撤销的孤儿边界**：应用一批后剔除某行（行尾删除），再撤销最近一批——
  被剔行文件会移回磁盘旧名，但不再出现在窗口列表。无数据丢失（文件留在磁盘
  原名，可重新添加），撤销计数如实。剔行只清汇总、不作废撤销槽（T3 评审裁决：
  忠实 removeFiles 钉死语义；作废槽会连带剥夺剩余行的撤销能力，两害相权取前者）。
- **跨模块复用键无编译期保护**：确认对话框 Cancel 按钮与行尾删除按钮 a11y label
  复用 `upscaler.action.cancel` / `upscaler.action.remove`（20 键定稿不含通用动作词，
  T4 裁决复用）——若未来该两键被改名/移除，PowerRename UI 会静默回落显示裸键串
  （不崩溃）；沿 colorpicker.error.permission.* 跨模块复用先例同款。

## 8. Approaches（讨论记录）

**形态三选**：
- **A 独立模块窗口（选定）**：沿 Upscaler 窗口先例，零新集成面，0.5–1 周估算成立，
  无签名约束下唯一可行路线。
- B Finder Sync 扩展（右键菜单）：PowerToys 原生形态，但要求签名 + Team ID +
  扩展生命周期管理——与无签名起步裁决冲突，事实排除。
- C Finder Quick Action / Shortcuts 集成：不可控表面（无法承载预览/撤销/汇总语义），
  且脱离 app 模块系统，排除。

**引擎落点**：
- **A Kit 纯函数 + FileManager apply（选定）**：plan/apply/undo 全部可单测
  （临时目录 fixture），沿「模块逻辑归 Kit」项目先例（ColorCaptureEngine/
  TextHistoryStore/OCRPickerController 同构）。
- B App 层直接实现：不可单测，违反先例，排除。

**v1 范围**：owner 拍板**最小集**（字面 + 正则 + 预览 + 应用 + 撤销 + 冲突报告）；
中等（+前缀后缀/大小写）与丰富（+序号/日期）为未来候选。

**链式/交换处理**：**严格跳过 + 记已知限制（选定，owner 拍板 2026-12-17）**——
按既有冲突规则自然落地（目标磁盘存在 → conflict），零新增算法；vs
两阶段临时名 staging（排除：apply 算法/失败清理/撤销语义/测试面显著变重，
0.5–1 周估算作废；PowerToys parity gap 在最小集哲学下有意接受，记 §7）。

## 9. 留给 builder 的决策

- SwiftUI 具体布局（列表/预览表分区、状态行视觉编码）、拖拽区视觉、
  确认对话框形态（confirmationDialog vs NSAlert）、结果汇总呈现（banner vs alert）。
- NSOpenPanel 参数细节、URL 去重口径（path string vs standardized）、
  隐藏文件是否入列（提议：入列，常规文件一视同仁）。
- 撤销持有者的具体实现位置（App 级 @StateObject vs 窗口 model 上提）与
  可用性判定细节。
- 预览重算的触发方式（.onChange vs Combine）——开销可忽略，任选直接方案。
- 本地化键精确清单与文案（~14 键估值的定稿）、窗口默认尺寸微调。