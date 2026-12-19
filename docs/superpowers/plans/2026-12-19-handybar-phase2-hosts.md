# HandyBar Phase 2 · 地基⑩ Hosts 实施计划

> 上游：设计 `docs/superpowers/specs/2026-12-19-handybar-phase2-hosts-design.md`（owner 批准 2026-12-19）。
> 结构沿地基⑨ LightSwitch 计划；Kit 面更大（解析器/引擎/备份/控制器），收为 **4 任务**
> （T1 Kit 上 / T2 Kit 下 / T3 窗口 UI / T4 接线收口）。Phase 2 roadmap 尾项——本计划收官 = ④–⑩ 全落地。

## Global Constraints

- Kit 层（HandyBarKit）零 AppKit/SwiftUI；`NSAppleScript`/`FileManager` 属 Foundation，
  `inet_pton` 属 Darwin C 系统库，均合规（先例：LightSwitch `SystemAppearanceEngine` 用 NSAppleScript）。
- 模块互不依赖；macOS 15.0；无新 SPM 依赖；`project.yml` folder-based sources（新文件 xcodegen 后自动入册）。
- A1 诚实：读不到 → 如实报错；写失败 → 抛错 + 控制器置 error，**绝不伪造成功**；授权取消 → 「未保存」。
- 本地化门：`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` 必须 `OK: N`。
- commit 惯例 `feat(hosts): 中文描述`（heredoc `git commit -F -`）。
- 全量套件命令必须带 `-only-testing:HandyBarKitTests`；安静窗口协议（settle ≥240s + 零主代理产出；
  **不带显式 timeout**——PowerOCR 先例 SIGTERM）。
- xcstrings 纯追加纪律：只加新键，键序字母落位；提取器噪音（stale 误标/键序重排/comment 回写）
  语义判读（零值变动）后照例 `git checkout --` 还原。
- **无 Info.plist usage description 新增**：提权授权框非 TCC AppleEvents（设计 §4；R1 实证项归 owner 验收）。

## Review Focus（spec 隐含、最可能咬人 → 钉到所属任务的测试）

1. round-trip 字节恒等（未编辑行 verbatim；tab/不规则空格原样）→ T1 测试 4/5/8。
2. parser total 永不抛（垃圾输入）→ T1 测试 10。
3. 校验范围 = 只门编辑边界（存量不规整主机名**不阻塞保存**，owner 裁决）→ T1 测试 17
   （validator 拒下划线 = 编辑边界语义）+ T2 测试 18（controller 不重验全表）。
4. 备份先于写的调用序（写失败时备份仍须在）→ T2 测试 14。
5. 回读裁决（write 抛错 + 内容一致 = 成功带刷新警告；不一致 = 失败留 dirty）→ T2 测试 16/17。
6. 授权取消诚实（dirty 保留 + 「未保存」）→ T2 测试 15。
7. 写脚本文本 + 错误码映射钉值 → T2 引擎测试 21/22。
8. 新增注册 TDD（hosts 存在性先 RED → HostsModule → GREEN；`test_no_planned_modules_remain` 不变量仍成立）→ T4。

## 0. 全局钉值

### 0.1 已核实的先例事实（2026-12-19 主代理核实，builder 不必重查）

- `BuiltInModules.all` = 7 模块全 `.available`；**Hosts 未入册**（BuiltInModules.swift:9–17；
  头部注释 :5–8 明写「Hosts is the remaining phase 2 entry」——T4 同步修订）。
- `ModuleRegistryTests`（:33–38）`test_no_planned_modules_remain` 遍历断言全 available，
  注释「Hosts 留后续轮入册」——T4 同步修订注释；hosts 存在性测试 = **新增注册变体**（非 flip）。
- 面板路由字典 `moduleWindowRouting`（HandyBarPanelView.swift:86–94，7 条）；tap →
  `ModuleWindow.open(id:via:)` 硬置前（缺陷 #1 修复 `4691ec3`，全模块受益口径不变）。
- `HandyBarApp`：7 个 Window scene；light-switch scene :164–168 = 模板；`@StateObject` 控制器 :12–29；
  launch 钩子 `HANDBAR_OPEN_LIGHTSWITCH` :251–253 + 头部注释 :198–204 同步义务。
- Kit 引擎先例：`SystemAppearanceEngine`（NSAppleScript `executeAndReturnError` + 错误字典映射
  -1743 → .tccDenied）；`MockLightSwitchEngine` 为 Kit 内 public 测试实现。
- `UpscalerController.appSupportDirectory`（:320–325）：Application Support/HandyBar 先例（Kit 内自算，见 N7）。
- xcstrings 现 **154 键**（2026-12-19 实测）。
- 冒烟先例：`UITests/HandyBarUITests/SmokeUITests.swift`:251–274（`HANDBAR_OPEN_LIGHTSWITCH` 钩子
  测试；只写不跑——UI runner 环境阻塞既有留档）。
- 基线套件：**233 executed / 1 skipped / 0 failures**（@`42f1f3a` 安静协议；合并后 `4691ec3`
  两 commit Kit-unobservable，基线沿用）。
- `/etc/hosts` 实文（2026-12-19 实测）：9 行 = 6 注释行（`##`/`# Host Database`/`#`/`# localhost is
  used…`/`# when the system…`/`##`）+ 3 条目行（`127.0.0.1\tlocalhost` /
  `255.255.255.255\tbroadcasthost` / `::1             localhost` 多空格）；root:wheel 644。
- 无 `.entitlements`（非沙盒）；SMJobBless/privileged helper 因无签名排除——唯一提权路径 =
  `do shell script … with administrator privileges`（设计 §4）。

### 0.2 本计划钉死的值

- **N1 · 数据模型（§10 builder 项定稿）**：
  ```swift
  public struct HostsEntry: Hashable, Sendable, Identifiable {
      public let id: UUID            // 会话级稳定（refresh 重新生成；内容哈希会同形碰撞，弃）
      public var ip: String
      public var domains: [String]
      public var comment: String?    // 含 #（内联注释原样保留）；v1 不可编辑（§10 定稿）
      public var raw: String         // 原行字节（未编辑 round-trip 用）；新增条目 = ""
      public var isEdited: Bool      // serialize 决定 canonical vs raw
  }
  public struct HostsDocument: Sendable {
      public var segments: [HostsSegment]
      public var entries: [HostsEntry]  // compactMap 派生
  }
  public enum HostsSegment: Sendable {
      case verbatim(String)          // 空行/注释行/畸形行——写回字节原样（L3）
      case entry(HostsEntry)
  }
  ```
- **N2 · 解析分类（total 永不抛）**：行分类——空行（空/纯空白）/ 注释行（首个非空白字符 `#`）/
  畸形行（其余且首 token 非合法 IP）→ 一律 `verbatim(raw)`；首 token = 合法 IP（IPv4 四段
  0–255 或 `inet_pton(AF_INET6)`）→ `entry`，其后 token 至 `#` 前 = domains，`#` 起 = comment。
  序列化规则：verbatim → 原样；entry.isEdited → canonical `ip\thost1 host2`（原有 comment 追加
  ` #comment`）；否则 → raw。**round-trip 钉值**：无编辑时 `serialize(parse(f)) == f` 对任意文件成立。
- **N3 · 校验边界（owner 裁决 2026-12-19）**：门只在添加/更新边界；**保存不重验全表**（存量
  不规整主机名原样通过，永不阻塞保存）。IPv4 = 4 段纯数字且值 ≤255；IPv6 = `inet_pton` 接受
  （zone id `fe80::1%en0` 拒——hosts 不用）；hostname = RFC 1123：每标签 `[A-Za-z0-9]` 起讫、
  中间可含 `-`、标签 ≤63、总长 ≤253、**下划线拒**、空标签/尾点拒。domains 字段 = 空白分隔
  token 序列，**至少 1 个**。校验失败 → `HostsError.invalidIP/invalidHostname`，不进列表。
- **N4 · 引擎钉值**：`read()` = FileManager 直读 `/etc/hosts`（644 全局可读，无需提权），失败 →
  `.unknown(message)`。`write(content)` = 先写用户临时文件 `hosts-<UUID>.tmp`（0644）→ NSAppleScript：
  `do shell script "cp '<temp>' /etc/hosts && dscacheutil -flushcache && killall -HUP mDNSResponder"
  with administrator privileges` → **`cp` 就地写入保 root:wheel 644 inode（绝不用 `mv`）**；临时文件
  无论成败删除。
- **N5 · 错误映射（先按文档写、首次实跑校正——L2）**：
  ```swift
  public enum HostsError: Error, Equatable {
      case authCanceled            // AppleScript -128（errUserCanceled）
      case shellFailed(String)     // 其余脚本错误（含 shell 非零退出）；携带 errorMessage
      case unknown(String)         // 引擎内部 IO（临时文件/读取失败）
      case invalidIP(String)       // 编辑边界校验（controller 置，非引擎抛）
      case invalidHostname(String)
  }
  ```
  映射纯函数：错误码 -128 → `.authCanceled`；其余 → `.shellFailed(errorMessage)`；`.unknown`
  仅引擎内部 IO。**R1 spike 归 owner 验收**（设计 §10）：授权框需人工 Touch ID/密码，子代理不可
  执行——A1 诚实披露；取消码/所有权保持/刷新退出码 = §9 验收项 2/3/6 实证，偏差首跑校正。
- **N6 · 回读裁决（A1）**：write 抛错 → 回读比对期望内容；一致 → 判成功 + `lastStatus =
  .flushWarning`（cp 已写、刷新失败降级警告）；不一致 → 判失败（lastError = 原抛错，dirty 保留）。
- **N7 · 备份钉值**：目录 = `~/Library/Application Support/HandyBar/hosts-backups/`（Kit 内自算，
  沿 UpscalerController 先例；测试注入临时目录）；命名 `hosts-<yyyy-MM-dd-HHmmss>.backup`（字典序
  = 时间序；同秒冲突 → 追加 `-<n>` 后缀）；**每次备份后剪旧留最近 5 份**；恢复 = 读备份内容 →
  与保存完全相同的管线（**含先备份当前——回滚也留痕**）。
- **N8 · 控制器语义**：`isDirty` = 上次 refresh/save 后有增/改/删。save 调用序钉值 =
  ① `engine.read()` 取当前盘内容（备份源；失败 → 如实报错，**不备份不写**）→ ② `backupStore.backup`
  （含剪旧）→ ③ `engine.write(serialize(document))` → ④ 回读裁决（N6）→ 成功清 dirty/error +
  `lastStatus = .saved`。restore 同管线（写备份内容；成功 `lastStatus = .restored`）。
  `refresh()` = read → parse → entries + backups 列表，清 dirty/error/status；读失败 → lastError、
  entries 空（诚实）。
- **N9 · scene/钩子/路由钉值**：window id `"hosts"`；钩子 `HANDBAR_OPEN_HOSTS`；路由
  `"hosts": "hosts"`；scene `.defaultSize(width: 420, height: 520)`（设计 ~380–420×~480 取上量级）。
- **N10 · 测试数预期**：T1 后 **252** executed（233+19）；T2 后 **274**（+22）；T4 后 **275**
  （+1 注册）；全绿预期 **275 executed / 1 skipped / 0 failures**。
- **N11 · UI 交互定稿（§10 builder 项）**：添加/编辑**共享表单区**（行内「编辑」载入表单 +
  「取消」退出；**无 sheet**）；域名 = 单 TextField 空白分隔；窗口关闭无 dirty 提示（沿先例）；
  条目列表行 = IP + 域名等宽小字 + 编辑/删除按钮；空态 `hosts.empty`。
- **N12 · 注册钉值**：`HostsModule`：id `"hosts"` / titleKey `module.hosts.title` / category
  `.utilities` / roadmapPhase 2 / `.available`；BuiltInModules 头部注释 + ModuleRegistryTests
  `test_no_planned_modules_remain` 注释同步（Hosts 入册 → Phase 2 收官态）。

### 0.3 本地化键清单（**24 键定稿，154 → 178**；设计估 ~20，定稿 24）

| key | en | zh-Hans |
|---|---|---|
| `module.hosts.title` | Hosts Editor | Hosts 编辑 |
| `window.hosts.title` | Hosts Editor | Hosts 编辑 |
| `hosts.field.ip` | IP | IP |
| `hosts.field.domains` | Hostnames (space-separated) | 域名（空格分隔） |
| `hosts.action.add` | Add | 添加 |
| `hosts.action.update` | Update | 更新 |
| `hosts.action.cancel` | Cancel | 取消 |
| `hosts.action.save` | Save | 保存 |
| `hosts.action.edit` | Edit | 编辑 |
| `hosts.action.delete` | Delete | 删除 |
| `hosts.action.restore` | Restore | 恢复 |
| `hosts.badge.dirty` | Unsaved changes | 未保存的更改 |
| `hosts.status.saved` | Saved | 已保存 |
| `hosts.status.canceled` | Not saved — authorization canceled | 未保存——已取消授权 |
| `hosts.status.restored` | Restored from backup | 已从备份恢复 |
| `hosts.status.flush-warning` | Saved, but DNS cache refresh failed | 已保存，但 DNS 缓存刷新失败 |
| `hosts.error.save` | Couldn't save the hosts file. | 无法保存 hosts 文件。 |
| `hosts.error.read` | Couldn't read the hosts file. | 无法读取 hosts 文件。 |
| `hosts.error.invalid-ip` | Invalid IP address. | IP 地址不合法。 |
| `hosts.error.invalid-hostname` | Invalid hostname. | 域名不合法。 |
| `hosts.backup.title.format` | Backups (%d) | 备份（%d） |
| `hosts.backup.empty` | No backups yet. | 暂无备份。 |
| `hosts.empty` | No entries. | 暂无条目。 |
| `hosts.hint.comments` | Comments and blank lines are preserved when saving. | 保存时注释与空行原样保留。 |

UI 错误映射（T3 钉值）：`.authCanceled` → `status.canceled`；`.invalidIP` → `error.invalid-ip`；
`.invalidHostname` → `error.invalid-hostname`；`.shellFailed`/`.unknown`（保存/读取语境）→
`error.save`/`error.read`（controller 不区分语境时统一 `error.save`，细节 A1 不伪造）。
状态行：`.saved`/`.restored` → 对应键；`.flushWarning` → `status.flush-warning`。

## Task 1 · Kit 上：条目模型 + 解析器 + 校验器 + 19 条单测

**文件**：新建 `Sources/HandyBarKit/Hosts/HostsEntry.swift`、`HostsFileParser.swift`、
`HostsValidator.swift` + `Tests/HandyBarKitTests/HostsFileParserTests.swift`、
`HostsValidatorTests.swift`。**无 xcstrings 改动**（键 T4 追加）。

### Step 1 · 模型 + 解析器（N1/N2 接口，先写测试文件 = TDD RED）

```swift
public enum HostsFileParser {
    public static func parse(_ text: String) -> HostsDocument    // total，永不抛
    public static func serialize(_ document: HostsDocument) -> String
}
```
fixture 钉值：`defaultFile` = 真实 `/etc/hosts` 9 行（0.1 实测）；`battery` = 内联注释/多域名/
IPv6/不规则空格/尾随空行/畸形行（**不含 CRLF**——v1 LF 范围，CRLF 边缘留 known-limitation 候选）。

### Step 2 · 校验器（N3）

```swift
public enum HostsValidator {
    public static func isValidIPv4(_ s: String) -> Bool
    public static func isValidIPv6(_ s: String) -> Bool   // inet_pton(AF_INET6)，Darwin
    public static func isValidHostname(_ s: String) -> Bool
}
```

### Step 3 · 测试（19 条，钉值）

`HostsFileParserTests`（10）：
1. `test_parse_default_file`（3 entries + 6 verbatim；字段逐一断言）
2. `test_blank_and_comment_lines_verbatim`（空行/`# 注` → verbatim，不进 entries）
3. `test_malformed_line_verbatim`（`not-an-ip localhost` → verbatim）
4. `test_round_trip_default_file_byte_identical`（N2 钉值）
5. `test_round_trip_fixture_battery_byte_identical`
6. `test_inline_comment_preserved`（comment 含 `#`）
7. `test_multiple_domains_parsed`
8. `test_unedited_entry_raw_verbatim`（不规则空格 serialize 后原样）
9. `test_edited_entry_canonical_serialization`（`ip\th1 h2` + ` #comment`）
10. `test_parse_never_throws_on_garbage`（二进制样/`###`/`1.2.3` 垃圾 fixture → 不抛）

`HostsValidatorTests`（9）：
11. `test_ipv4_valid`（0.0.0.0/127.0.0.1/255.255.255.255/192.168.1.1）
12. `test_ipv4_rejects`（999.1.1.1/256.0.0.1/1.2.3/1.2.3.4.5/abc/空）
13. `test_ipv6_accepts`（::1/::/fe80::1/0:0:0:0:0:0:0:1/2001:db8::ff00:42:8329）
14. `test_ipv6_rejects`（1::2::3/fe80::1%en0/127.0.0.1/abc/空）
15. `test_hostname_valid`（localhost/example.com/dev.local/a-b.example.com/sub.domain.example.com）
16. `test_hostname_rejects_hyphen_edges`（-foo.com/foo-.com）
17. `test_hostname_rejects_underscore`（dev_server.local——owner 裁决语境：编辑边界拒；存量不重验）
18. `test_hostname_rejects_empty_labels`（foo..com/.foo/foo./空）
19. `test_hostname_length_bounds`（63 标签 OK / 64 拒；总长 253 OK / 254 拒）

**门**：`xcodebuild build-for-testing` SUCCEEDED 零 warning + 定向
`xcodebuild test -only-testing:HandyBarKitTests/HostsFileParserTests -only-testing:HandyBarKitTests/HostsValidatorTests`
全绿（全量套件留 T4 安静协议一次跑，N10）。
**Commit**：`feat(hosts): Kit 上——条目模型/解析器/校验器 + 19 条单测`

## Task 2 · Kit 下：引擎 + Mock + 备份 + 控制器 + 22 条单测

**文件**：新建 `Sources/HandyBarKit/Hosts/HostsFileEngine.swift`（协议 + `HostsError` +
`HostsStatus`）、`SystemHostsEngine.swift`、`MockHostsEngine.swift`、`HostsBackupStore.swift`、
`HostsController.swift` + `Tests/HandyBarKitTests/HostsBackupStoreTests.swift`、
`HostsControllerTests.swift`、`SystemHostsEngineTests.swift`。

### Step 1 · 协议 + 错误（N5/N6 接口）

```swift
public protocol HostsEngine {
    func read() throws -> String
    func write(_ content: String) throws
}
public enum HostsStatus: Equatable { case saved, restored, flushWarning }
```

### Step 2 · `SystemHostsEngine`（N4/N5）

- `read()`：FileManager 直读 `/etc/hosts`（UTF-8）；失败 → `.unknown(message)`。
- `write(_:)`：临时文件 `hosts-<UUID>.tmp`（0644）→ N4 脚本（**纯函数**
  `static func writeScript(tempPath: String) -> String` 可测）→ `NSAppleScript.executeAndReturnError`
  → 错误经**纯函数** `static func mapAppleScriptError(_ info: [String: Any]) -> HostsError`
  （`NSAppleScriptErrorNumber` = -128 → `.authCanceled`；其余 → `.shellFailed(errorMessage)`）；
  临时文件无论成败删除。

### Step 3 · `MockHostsEngine`（Kit 内 public，沿 MockLightSwitchEngine 先例）

可变 `content` + `readError`/`writeError` 注入 + `writtenContents` 记录 + **`applyContentOnWriteError:
Bool = false`**（true = 先应用内容再抛错——N6 回读裁决场景专用；默认 false = 失败不改内容）。

### Step 4 · `HostsBackupStore`（N7）

```swift
public struct HostsBackup: Hashable, Sendable, Identifiable { public let url: URL; public let createdAt: Date }  // id = url
public final class HostsBackupStore {
    public init(directory: URL? = nil)   // nil → Application Support/HandyBar/hosts-backups（Kit 内自算）
    public func backups() -> [HostsBackup]                       // 新→旧
    @discardableResult public func backup(content: String) throws -> HostsBackup  // 创建 + 剪旧留 5
}
```

### Step 5 · `HostsController`（N8，@MainActor，沿 LightSwitchController 形态）

```swift
@Published public private(set) var entries: [HostsEntry] = []
@Published public private(set) var isDirty: Bool = false
@Published public private(set) var lastError: HostsError?
@Published public private(set) var lastStatus: HostsStatus?
@Published public private(set) var backups: [HostsBackup] = []
public init(engine: HostsEngine, backupStore: HostsBackupStore)
public func refresh()
public func addEntry(ip: String, domains: [String])      // N3 门 → 非法置 lastError；合法 append segment（isEdited=true, raw=""）+ dirty
public func updateEntry(id: UUID, ip: String, domains: [String])  // 同门；isEdited=true
public func deleteEntry(id: UUID)                        // 移除 segment + dirty
public func save()                                       // N8 调用序钉值
public func restore(_ backup: HostsBackup)               // 同管线（备份内容；成功 .restored）
```

### Step 6 · 测试（22 条，钉值）

`HostsBackupStoreTests`（4，临时目录注入）：
1. `test_backup_creates_named_file`（`hosts-<ts>.backup` 存在 + 内容一致）
2. `test_prune_keeps_five_newest`（造 7 → 留 5，删最旧 2）
3. `test_backups_newest_first`
4. `test_backup_creates_directory_if_missing`

`HostsControllerTests`（16，Mock 引擎 + 临时目录 store）：
5. `test_initial_state_empty_not_dirty`
6. `test_refresh_parses_entries`
7. `test_refresh_read_failure_honest`（readError → lastError 置、entries 空）
8. `test_add_valid_entry_gates_pass_and_sets_dirty`
9. `test_add_invalid_ip_rejected_not_added`（lastError = .invalidIP，entries 不变）
10. `test_add_invalid_hostname_rejected`
11. `test_edit_entry_sets_dirty`（updateEntry 合法 → isEdited + dirty）
12. `test_delete_entry_sets_dirty`
13. `test_save_success_clears_dirty`（writtenContents[0] == 期望序列化钉值 + lastStatus .saved）
14. `test_save_backs_up_before_write`（writeError 置 → save 失败 → **备份文件仍存在且含原内容** = 调用序钉值）
15. `test_save_auth_canceled_keeps_dirty`（.authCanceled → lastError 置、dirty 保留、无状态行成功）
16. `test_save_readback_mismatch_is_failure`（writeError 默认 apply=false → 回读不一致 → 失败）
17. `test_save_write_error_readback_match_success_with_flush_warning`（apply=true → 一致 →
    lastStatus .flushWarning、dirty 清、lastError 清——N6 钉值）
18. `test_existing_irregular_hostname_does_not_block_save`（**owner 裁决钉值**：文件含
    `10.0.0.1 dev_server.local` → refresh 入列 → 编辑他条保存成功；不规直行 serialize 原样）
19. `test_restore_uses_same_pipeline`（restore → 先备份当前 → 写备份内容 → writtenContents 钉值）
20. `test_restore_success_sets_restored_status`（dirty 清 + lastStatus .restored）

`SystemHostsEngineTests`（2，纯函数）：
21. `test_write_script_text`（含 `cp '<path>' /etc/hosts` + `dscacheutil -flushcache` +
    `killall -HUP mDNSResponder` + `with administrator privileges`）
22. `test_error_mapping_documented`（-128 → .authCanceled；其余码 → .shellFailed(message)）

**门**：`build-for-testing` SUCCEEDED 零 warning + 定向三套件全绿（定向
`-only-testing:HandyBarKitTests/HostsBackupStoreTests` 等三项）。
**Commit**：`feat(hosts): Kit 下——引擎/Mock/备份/控制器 + 22 条单测`

## Task 3 · App：HostsWindowView

**文件**：新建 `Sources/HandyBar/Hosts/HostsWindowView.swift`（1 文件）。

- 形态沿 `LightSwitchWindowView` + PowerRename 列表结构：`@EnvironmentObject hosts: HostsController`。
- 布局（N11 钉值）：① 添加/编辑共享表单（IP + 域名 TextField + 添加/更新按钮；编辑态加「取消」）；
  ② HStack：dirty 徽标（`hosts.badge.dirty`）+ 保存按钮（`!isDirty` disabled）；
  ③ 条目 List（空态 `hosts.empty`；行 = IP + 域名 `.font(.system(.caption, design: .monospaced))`
  + 编辑/删除按钮；编辑 → 载入表单）；④ 状态行（0.3 错误映射钉值；caption 次要色）；
  ⑤ Disclosure「备份 (N)」（`hosts.backup.title.format`，String(format:) + verbatim 沿 Awake 先例；
  空态 `hosts.backup.empty`；行 = 时间 + 恢复按钮）；⑥ 底部提示 `hosts.hint.comments`。
- `.onAppear { hosts.refresh() }`；`.frame(minWidth: 380)`（尺寸由 scene defaultSize 承担，N9）。
- **无自动化测试**（SwiftUI 不可钉，沿面板/冒烟先例）；门 = `xcodebuild build` SUCCEEDED 零 warning
  + localization 门仍 **OK: 154**（本任务无新键；键 T4 追加）。
- **Commit**：`feat(hosts): 专属窗口 UI（条目列表/共享表单/备份区/状态行）`

## Task 4 · 接线收口（注册 TDD + scene + 路由 + 钩子 + 本地化 + 冒烟）

**文件**（6 处，沿 LightSwitch T3 先例；**无 project.yml 改动**——无 usage description）：

1. `ModuleRegistryTests.swift`（**TDD 先 RED**）：新增 `test_hosts_is_available_phase2`
   （available + phase 2 双断言）；`test_no_planned_modules_remain` 注释同步（Hosts 入册，不变量仍全 available）。
2. `BuiltInModules.swift`：新增 `HostsModule`（N12）+ `BuiltInModules.all` +1（第 8 条）+ 头部注释
   修订（「Hosts is the remaining phase 2 entry」→ 8 模块全入册，Phase 2 收官）。
3. `HandyBarApp.swift`：`@StateObject private var hosts = HostsController(engine: SystemHostsEngine(),
   backupStore: HostsBackupStore())`；Window scene id `hosts`（`window.hosts.title`，N9 尺寸 420×520）；
   `MenuBarLabelView` 钩子 `HANDBAR_OPEN_HOSTS`（含 logger 行 + 头部注释 :198–204 同步）。
4. `HandyBarPanelView.swift`：`moduleWindowRouting` +1 `"hosts": "hosts"`。
5. `Localizable.xcstrings`：0.3 键表纯追加（**24 键定稿 → 门 178**）；键序字母落位；往返字节级核验。
6. `SmokeUITests.swift`：+1 冒烟 `HANDBAR_OPEN_HOSTS`（只写不跑，沿 :251–274 先例；签名元素 =
   en/zh 静态文本或按钮 + 窗口标题 `Hosts Editor`/`Hosts 编辑` 双谓词）。

**门（全绿才收）**：
- `xcodebuild build` + `build-for-testing` SUCCEEDED 零 warning
- `python3 scripts/check_localization.py ...` → **`OK: 178`**
- xcstrings 往返零漂移（纯追加）
- 全量 KitTests 安静协议（settle ≥240s + 前台低产出 + 不带显式 timeout）→
  **275 executed / 1 skipped / 0 failures**（N10）
- 脚本单测无涉及（无脚本改动）

**Commit**：`feat(hosts): 接线收口——注册/scene/路由/钩子/本地化/冒烟`

## 执行顺序与依赖

T1 → T2 → T3 → T4 → 全分支终审。T2 依赖 T1（controller 消费 parser/validator）；T3 依赖 T2
（视图消费 controller）；T4 最后（注册 + 键）。**不并行**（同 target；T3/T4 同 App target）。
各任务子代理 = fresh reviewer/实现者按 SDD 派发（strata 远程优先，路由策略见 AGENTS.md）。

## 风险与已知坑

- **R1 spike 归 owner**（N5 A1 披露）：授权框需人工 Touch ID/密码，子代理不可执行；取消码
  -128/所有权保持/刷新退出码按文档写，**首次实跑校正**（设计 §9 项 2/3/6；同构 LightSwitch
  -1743 识别先例）。
- **刷新命令退出码变体**：`killall -HUP mDNSResponder` 非零不得误报「未写入」——回读裁决兜底
  （N6，测试 17 钉值）。
- **cp inode 所有权**：`cp` 就地写保 root:wheel 644（**绝不用 `mv`**）；owner 验收项 6 实证。
- **perf 门**：T4 全量跑须安静窗口协议（settle ≥240s + 前台低产出 + **不带显式 timeout**）。
- **xcstrings 提取器噪音**：owner Xcode 会话可能触发 stale 误标/键序重排/comment 回写 →
  语义判读（零值变动）后照例还原。
- **CRLF 文件**：v1 LF 范围（N2 fixture 不含 CRLF）；CRLF 行的 verbatim 保留仍成立，编辑条目
  canonical 化会引入 LF——留 known-limitation 候选（终审收口定稿）。
- **`NSAppleScript` 执行线程**：@MainActor 下同步执行（L5 已定案：阻塞期间天然防重复保存）；
  不做异步化（YAGNI）。