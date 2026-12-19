# HandyBar Phase 2 · Hosts（hosts 文件编辑）设计

> 上游决策：roadmap「A 级模块逐个上线」（主设计文档 §5.2 Phase 2 表：awake → ColorPicker →
> PowerOCR → PowerRename → ImageResizer → LightSwitch → **Hosts**；④–⑨ 已按此表落地，本文 = ⑩ 尾项）。
> 可行性评估分级（§3.2）：**A 级**——但新增 surface：**root 提权写**（`/etc/hosts`
> root:wheel → `osascript do shell script … with administrator privileges` 系统授权框）。
> 状态：**owner 已批准**（2026-12-19；brainstorming 会话：核心形态方案 A + 校验范围
> 「只校验新增/修改」裁决同日；builder check 唯一问题已闭环）。实施计划：
> `docs/superpowers/plans/2026-12-19-handybar-phase2-hosts.md`（`841749e`；SDD 4/4 完成，终审
> Ready to merge）。

## 1. 意图与为什么

Hosts 是 roadmap Phase 2 表的最后一个 A 级模块（macOS 等价物：系统无 GUI 入口，等价操作
= 终端 `sudo vim /etc/hosts`；社区工具 SwitchHosts 的多方案形态 owner 已明确递延，见 §5）。
HandyBar 定位（沿可行性评估 §3.3）：**把 hosts 文件编辑收进统一菜单栏工具箱**——增删改
「IP + 域名」条目不必碰终端或第三方编辑器，提权、备份、DNS 刷新一键完成。

系统能做同样的事，但要三层：开终端 → sudo → 手改格式；菜单栏一次点击直达，且 GUI 条目化
免记 hosts 文件格式（注释/空行/内联注释规则全部由解析器处理）。

完成后：Phase 2 表 7 模块全部落地（④–⑩），roadmap Phase 2 完整收官。

## 2. Owner 决策记录

- **核心形态 = 方案 A 单文件条目管理器**（brainstorming 2026-12-19，owner 两次确认：
  「为单一文件里加减条目」→「做一个 gui 来修改 host 文件」）。
- **多方案切换（SwitchHosts 式）= 明确非目标**（owner：「如果不多套切换的话也行」——
  递延；§5 记录方案 B 取舍备查）。
- **六项设计点呈报无异议，落文档定案**（owner「你先做设计文档吧」）：条目化 + 注释原样保留 /
  三操作 + 保存校验 / 写前自动备份 + 可回滚 / 授权取消 ≠ 成功（A1）/ DNS 刷新同脚本 /
  LightSwitch 模板形态。
- **保存校验范围 = 只校验新增/修改条目**（builder check 2026-12-19 唯一问题，owner 拍板）：
  存量不规整主机名（下划线等）原样通过、永不阻塞保存；校验门在添加/编辑边界，
  G2「不合法不写入」承诺不变（非法数据根本进不了文件）。
- **模块中文名 = 「Hosts 编辑」**（controller 默认提议，N1 先例：owner 验收时可改；
  en = 「Hosts Editor」）。

## 3. 目标 / 非目标

**目标**
- G1：面板「Hosts 编辑」行 → 点击打开专属窗口（双语标题）。
- G2：条目化增/改/删：IP + 域名；校验（IPv4/IPv6/hostname）门在**添加/编辑边界**——
  不合法输入显示原因、不进列表；保存不重验全表（owner 裁决：存量不规整主机名原样
  通过、永不阻塞保存），非法数据永不写入。
- G3：保存管线诚实（A1）：自动备份 → 提权写入 → DNS 缓存刷新 → 回读确认；授权框
  「取消」如实显示「未保存」，绝不伪造成功。
- G4：备份列表 + 一键回滚（保留最近 5 份）。
- G5：本地化中英双语，门 `OK: N`（154 + 新增键）全绿。

**非目标**
- N1：多方案库 / 一键切换（owner 明确递延，§5 B）。
- N2：通配符域名（`*.example.com`）——/etc/hosts 本身不支持。
- N3：定时规则 / 按网络位置自动启用。
- N4：编辑系统注释头（原样保留，见 L3）。
- N5：远程 hosts 同步 / 导入导出（未来候选）。

## 4. 约束

- Kit 层零 AppKit/SwiftUI（§5.2 纪律）：文件读写走 `FileManager`；提权走 `NSAppleScript`
  （Foundation 框架，合规——与 LightSwitch `SystemAppearanceEngine` 同构）；IP 校验走
  Darwin `inet_pton`（C 系统库，非 AppKit）。
- 模块互不依赖；macOS 15.0；commit 惯例 `feat(hosts): 中文描述`。
- **新 surface：root 提权写**：`/etc/hosts` = root:wheel 644（2026-12-19 实测）；无签名
  app 唯一可行路径 = `do shell script "…" with administrator privileges`（系统授权框，
  Touch ID/密码）；SMJobBless/privileged helper 因无签名排除。该授权框非 TCC AppleEvents
  → **无需新增 usage description**（R1 spike 实证项，与 LightSwitch 不同）。
- 本地化门 `scripts/check_localization.py` 必须保持全绿。
- **新增注册而非 flip**：`BuiltInModules.all` 现 7 模块全 available，Hosts 未入册
  （`ModuleRegistryTests.test_no_planned_modules_remain` 钉全 available 态）→ 本轮 TDD =
  hosts 存在性测试先 RED → 新增 `HostsModule` → GREEN，不变量仍成立。

## 5. 方案（已定）

**A · 单文件条目管理器（owner 拍板）**：/etc/hosts 是唯一真相源，解析成「IP + 域名」条目
列表增删改，保存 = 备份 + 提权写回。数据模型 = 单文件 + 备份副本，范围最小，覆盖
「偶尔加个开发域名」主场景。
**B · 多方案切换 SwitchHosts 式（owner 明确递延）**：方案库存 app，/etc/hosts 变成生效
方案的镜像 → 需方案 CRUD UI + 冲突处理（外部手改会被覆盖）+ 首次导入口径，范围大；
owner 场景无多套切换需求，不做。将来若需要，A 的条目模型可演进为 B（备份目录即天然
方案存储位）。

## 6. 架构

### Kit 层（HandyBarKit/Hosts/）

```
HostsEntry.swift           条目模型（id/ip/domains/comment + raw 原行）
HostsFileParser.swift      解析 + 序列化（total，永不抛）
HostsValidator.swift       IPv4/IPv6/hostname 校验（inet_pton + RFC 1123 标签）
HostsBackupStore.swift     备份副本管理（目录注入可测）
HostsFileEngine.swift      协议 + 错误枚举
SystemHostsEngine.swift    真实实现（读 = 直读；写 = NSAppleScript 提权）
MockHostsEngine.swift      测试实现
HostsController.swift      状态机（@MainActor，沿 LightSwitchController 先例）
```

- **`HostsEntry`**：Hashable/Sendable——`id`（会话级稳定，策略留 builder §10）、
  `ip: String`、`domains: [String]`、`comment: String?`（含 #，内联注释保留）、
  `raw: String`（原行字节）。
- **解析规则（钉值，total 永不抛）**：
  - 行分类：空行（空/纯空白）/ 注释行（首个非空白字符为 #）/ 条目行（其余）。
    空行与注释行**不进编辑列表**，写回时字节原样保留（L3）。
  - 条目行：首个空白分隔 token = IP；其后 token 至 # 前 = domains；# 起 = 内联注释。
  - **畸形行**（非空非注释但解析不出合法 IP 打头）= 照注释行原样保留——parser total，
    对任意文件永不抛。
  - **round-trip 钉值**：无编辑时 `serialize(parse(f)) == f` 对任意文件成立（性质测试
    钉：默认 macOS 9 行文件 + fixture 电池，含内联注释/多域名/IPv6 形态）。
  - **仅被编辑的条目重序列化**：规范形 `ip\thost1 host2`（原有内联注释时追加
    ` #comment`）；未编辑行字节原样。
- **校验（钉值）**：IPv4 = 4 段十进制 0–255；IPv6 = `inet_pton(AF_INET6)` 接受
  （`::1`、全形态）；hostname = RFC 1123 标签（字母数字 + 连字符、不以连字符开头/结尾、
  每标签 ≤63、总长 ≤253）。校验失败 → 错误带原因，**不进列表**。
- **校验范围（owner 裁决 2026-12-19，builder check 唯一问题）**：门在**添加/编辑边界**——
  新增/修改条目过校验才进列表（不合法 → inline 原因）；**保存不重验全表**——存量
  不规整主机名（下划线 `dev_server.local`、尾点等，现实中常见）原样通过，永不阻塞
  保存。G2「不合法不写入」不变：非法数据进不了文件。
- **新条目追加位置（controller 裁决，builder check skipped 项）**：追加到文件末尾
  （最简且可预测；hosts 语义位置无关）。
- **`HostsFileEngine` 协议**：
  - `func read() throws -> String`——读 /etc/hosts（644 全局可读，无需提权）。
  - `func write(_ content: String) throws`——提权写 + DNS 刷新；失败抛错（A1）。
- **`SystemHostsEngine` 实现要点**：
  - 写脚本（钉值）：content 先写用户临时文件（0644）→ NSAppleScript：
    `do shell script "cp '<temp>' /etc/hosts && dscacheutil -flushcache && killall -HUP mDNSResponder"
    with administrator privileges`。`cp` 就地写入既有文件 → 保 root:wheel 644 inode
    （R1 spike 实证项；**不用 `mv`**——会换 inode 带跑权限位）。
  - **错误映射**：授权框取消 → `.authCanceled`（AppleScript 错误码 R1 spike 钉死，
    文档预期 -128「User canceled」）；shell 非零退出 → `.shellFailed(String)`；
    其余 → `.unknown(String)`。映射先按文档写、**首次实跑校正**（A1 诚实披露，L2）。
  - **回读裁决（A1）**：write 抛错但回读内容 == 期望 → 判成功（刷新失败降级为警告，
    罕见）；不一致 → 判失败。cp 与刷新同脚本，刷新失败不得误报「未写入」。
- **`HostsBackupStore`**：目录 = `~/Library/Application Support/HandyBar/hosts-backups/`
  （沿 `UpscalerController.appSupportDirectory` 先例）；命名 `hosts-<时间戳>.backup`；
  **保留最近 5 份**（每次保存前剪旧）；恢复 = 读备份内容 → 走与保存完全相同的写管线
  （含先备份当前——回滚也留痕）。目录注入可测。
- **`HostsController`**（@MainActor ObservableObject）：`entries` / `isDirty` /
  `lastError` / `backups` + 动作：refresh（从盘重载并清 dirty）、add/update/delete
  （置 dirty）、save（序列化 → **先备份** → engine.write → 回读 → 成功清 dirty /
  失败留 dirty）、restore（同 save 管线）。**备份先于写**的调用序 = 测试钉值。

### App 层（Sources/HandyBar/Hosts/）

- **`HostsWindowView`**（沿 LightSwitchWindowView + PowerRename 列表结构）：
  - 条目列表（List 行：IP + 域名等宽小字；逐行编辑/删除）；
  - 添加条目（IP 字段 + 域名 + 确认；校验失败 inline 原因）；
  - 保存按钮：dirty 门控（无改动 disabled）+「未保存的更改」徽标；
  - 状态行：保存结果 / 授权取消「未保存」/ 刷新警告（A1）；
  - 备份区（disclosure「备份 (N)」）：列表 + 恢复按钮（恢复同弹授权框）；
  - 尺寸沿小窗先例量级（宽 ~380–420 / 高 ~480，plan 钉值）。
- **接线**（沿 LightSwitch T3 先例，5 处）：
  1. `BuiltInModules`：新增 `HostsModule`（id "hosts" / category .utilities / phase 2 /
     .available）+ ModuleRegistryTests hosts 存在性测试先 RED（TDD 新增注册变体）；
  2. `HandyBarApp`：`@StateObject hosts` + window scene（id: "hosts"）；
  3. `PanelView` 路由 +1（hosts 行 → `ModuleWindow.open`——缺陷 #1 修复后的硬置前路径，
     全模块受益口径不变）；
  4. `MenuBarLabelView.onAppear` 钩子 `HANDBAR_OPEN_HOSTS` + 头部注释同步；
  5. 冒烟测试新行断言（只写不跑，先例）。

### 本地化（估算 ~20 键，154 → ~174）

`module.hosts.title` / `window.hosts.title` / 条目添加-编辑-删除-保存 / IP 与域名字段
标签 / 校验错误（invalidIP / invalidHostname）/ 保存成功 / 授权取消「未保存」/ 保存失败 /
dirty 徽标 / 备份区标题 / 恢复 / 恢复成功 / 注释保留提示 / 空态等——plan 阶段定稿键表。
**无 Info.plist usage description 新增**（授权框非 TCC，R1 实证）。

## 7. 测试策略

- **TDD 新增注册**：ModuleRegistryTests `hosts` 存在 + available 测试先 RED →
  HostsModule → GREEN；`test_no_planned_modules_remain` 不变量仍成立。
- **Kit 单测**（Mock + 临时目录驱动，KitTests）：
  - parser：三行分类 / 畸形行原样保留 / round-trip 性质（默认文件 + fixture 电池）/
    编辑条目规范序列化 / 内联注释保留 / 多域名行；
  - validator：IPv4 边界（0–255 / 256 拒）/ IPv6（`::1`、全形态）/ hostname 边界
    （连字符位置 / 标签长 / 总长）；
  - BackupStore：命名 / 剪 5 / 恢复内容字节一致；
  - Controller：dirty 追踪 / 保存顺序（备份先于写钉值）/ 取消错误 → dirty 保留 /
    成功 → 回读清 dirty / restore 管线 / **存量不规整主机名条目（下划线）在列 →
    保存成功**（校验范围裁决钉值）/ 编辑边界校验（非法输入不进列表）。
- **不可自动化面（诚实 TDD 说明，沿 LightSwitch 先例）**：真实授权框 + cp 所有权保持 +
  DNS 刷新 + 错误码映射 = R1 spike（首次实跑校正）+ owner Xcode 实证（§9）。

## 8. 已知限制（草案 → 终审收口定稿）

- L1：**外部编辑无冲突检测**——终端手改 /etc/hosts 后在 HandyBar 保存 = last-write-wins
  覆盖；兜底 = 写前备份保有被覆盖内容（可恢复）。冲突检测（当前 ≠ 加载基线 → 提示）
  留未来候选。
- L2：**错误码映射按文档**——授权取消 / shell 失败的错误码首次实跑校正（R1 spike；
  A1 诚实披露，同构 LightSwitch -1743 识别）。
- L3：**注释行不进编辑列表**——写回字节原样保留；用户视野仅条目（透明性靠备份 +
  未来「显示原文」候选）。
- L4：**提权授权框不可单测**——Mock 覆盖管线；真实弹框行为 = owner 实证（§9 第 3 项）。
- L5：**授权框同步阻塞调用线程**——`do shell script … with administrator privileges`
  阻塞至用户响应（同构 LightSwitch L3；系统弹框前台可交互、无挂死；主线程阻塞期间
  天然防重复保存）；异步化留后续迭代候选。（controller 裁决，builder check skipped 项）
- L6：**CRLF 文件编辑边界**（终审收口定稿 2026-12-19）——v1 LF 范围：CRLF 行 verbatim
  保留、round-trip 安全；但编辑 CRLF 文件中的条目会将其规范化为 LF（文件内混合行尾），
  且行尾 `\r` 会使该条目的 domains 带尾随 CR（实测 CR ∉ `CharacterSet.whitespaces`，
  视图拆分不剥离）→ 编辑边界报 invalid-hostname，需用户重输域名。
- L7：**关窗重开丢弃未保存编辑**（终审新发现，收口定稿）——窗口关闭后重新打开触发
  onAppear refresh → 未保存编辑被静默丢弃（窗口关闭无 dirty 提示，§10 已递延）；
  控制器对象生命周期随 app（关窗不销毁），非文档持久化——App 层注释已同步修正措辞。

## 9. Owner GUI 验收清单（合并前，沿先例）

1. 面板「Hosts 编辑」行可点 → 窗口打开（双语标题）。
2. 加条目（如 `127.0.0.1 test.local`）→ 保存 → **弹系统授权框**（Touch ID/密码）→
   回读确认；`cat /etc/hosts` 见新条目、注释头完好；DNS 即时生效
   （`ping test.local` 解析到 127.0.0.1）。
3. 授权框点「取消」→ 窗口如实显示「未保存」，文件未变（A1）。
4. 编辑/删除条目 → 保存生效；非法输入（如 `999.1.1.1` / 带空格域名）→ 显示原因、
   不进列表（校验门在编辑边界，owner 裁决；存量不规整主机名不阻塞保存）。
5. 备份区显示保存前副本 → 恢复 → /etc/hosts 回滚。
6. 保存后 `ls -l /etc/hosts` 仍 root:wheel 644（R1 所有权保持实证）。
7. 中文界面全键覆盖（切 zh-Hans 过一遍）；英文界面核对。

## 10. 留给 builder 的

- R1 spike：授权框真实行为 + 取消错误码钉死 + cp 所有权保持 + 刷新命令退出码
  （首次实跑校正错误映射）。
- 键表定稿（~20 键）+ 窗口尺寸钉值 + 条目编辑交互细节（inline vs sheet）。
- HostsEntry id 稳定策略（UUID 会话级 vs 内容哈希）。
- 窗口关闭时 dirty 提示 = v1 不做（未来候选，沿先例无关闭提示）。