# HandyBar Phase 3 · ⑫ Quick Look 扩展——跳过留档（2026-12-24）

> 上游决策：roadmap §5.5 Phase 3 B 级模块。owner 2026-12-21 首次跳过（理由：
> QLGenerator 系统扩展形态依赖签名基建）。2026-12-23 批次重审（owner「都做了吧」）
> 要求**可行性实证先行**：ad-hoc 签名形态可加载 → 建骨架；不可加载 → 留档证据跳过。
> 本文 = 实证结论与跳过留档。

## 1. Verdict：NOT LOADABLE（本机实证，复核首次跳过决定）

macOS 15.8.3 (arm64) 实测：ad-hoc 签名的 Quick Look Preview Extension（`.appex`，
扩展点 `com.apple.quicklook.preview`）**无法进入 pkd 的插件协议库**——系统永远
不会为它提供预览服务。

- 失败面收敛到 **pkd 摄取层（silent rejection，零日志）**：
  构建/签名验证（`codesign --verify --deep --strict` valid）、LaunchServices 注册
  （`lsregister -dump` 含扩展点关联）、BTM（`[enabled, allowed, visible, notified]`，
  无需用户审批）、自定义 UTI 管线（`uti-check` 解析正确）——**全部通过**。
  唯 `pluginkit -m -p com.apple.quicklook.preview` 永不含探针条目；对照正常扩展
  （Transmission）pkd 记录 7350 字节含完整服务字段，探针仅 23 字节空壳记录。
- 尝试矩阵穷尽无效：全新 identifier（排除 tombstone）/ 标准安装位置（排除 temp
  目录惩罚）/ `pluginkit -a` 显式注册 / host 启动激活 / bundle 元数据对齐 Xcode
  产物 / 沙箱 entitlement 开关——结果一致。
- 与本机全部正常 QL 扩展的唯一系统性差异 = **签名身份**：working 样本 100%
  Developer ID + Team ID（Transmission/XMind/IINA/OneDrive），ad-hoc/无签名 = 0。
- 本机 `security find-identity -v -p codesigning` → **0 valid identities**：
  唯一已知加载路径（Developer ID）短期不可满足。

## 2. API 现实（复活前必读）

| 形态 | 状态 |
|------|------|
| Legacy `.qlgenerator` bundle | **macOS 15 起已移除**（非弃用警告） |
| Quick Look Preview Extension（`.appex`） | 唯一形态且活跃；`QLPreviewingController`（view-based）或 `QLPreviewProvider`（data-based） |

## 3. 复活条件（未来若满足可重探，预期通过）

1. 项目加入 Apple Developer Program，取得 **Developer ID Application 证书**（Team ID）。
2. host app 与 appex 均用该证书签名（host 是否同样需要 Team ID 未由本探针判定，
   复活时一并复验）。
3. 用真实 Xcode 工程构建（穷尽手构 bundle 元数据差异）。
4. UTI 管线已实证可用——骨架 = `.appex` + `QLPreviewingController` + 自定义 UTI 导出。

## 4. 裁决记录

- 2026-12-24：controller 依批次预批准规则（「不可加载 → 留档证据跳过，不阻塞批次」）
  裁决 ⑫ **跳过**；复核而非推翻 owner 2026-12-21 决定——本次将理由从「依赖签名
  基建」具体化为「ad-hoc 形态被 pkd 摄取层静默拒收 + 本机 0 签名身份」的硬实证。
- 探针全程未弱化任何系统安全机制（spctl/csrutil/SIP/Gatekeeper 零改动）；探针产物
  已清理注销，scratch 证据留存 `T/opencode/qlprobe{,2}`（临时目录，不入库）。
- 完整探针报告（含 E1–E9 证据、尝试矩阵、引用、清理记录）：
  `.superpowers/sdd/2026-12-24-handybar-phase3-quicklook/probe-report.md`（本地留档，
  未入库；核心结论已摘录于本文）。