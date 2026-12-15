# HandyBar 地基②：perf 方法学鲁棒化 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让 perf 门禁在共享机器上可信——假红有证据、真回归不漏网、判定可复现。三种已知失效模式（硬件振荡 / 忙机争用 / 真实漂移）各走各的判定路径；③基线重录直接复用本期建成的能力。

**Architecture:** 方案 C（owner 2026-12-15 选定）＝ 测试内 Mach 级状态探测 + 稳健统计（median/spread）为归因证据，脚本级（`scripts/perf_gate.py`）判定引擎 + 有界重试。XCTest 门禁断言保持现状（v1 mean-based，R3）——判定智能全部在 harness 层；裸 `xcodebuild` 行为零漂移，脏/噪窗口只多一行 `[perf:verdict-hint]` 引导。

**Tech Stack:** Swift 5 / XCTest / Mach（`getloadavg`、`host_statistics`、`host_statistics64`）/ Python 3 stdlib / xcodebuild / GitHub Actions。

**Spec:** `docs/superpowers/specs/2026-12-15-handybar-phase2-perf-methodology-design.md`（owner 已批准 2026-12-15，方案 C + R1-R7 全数核可）。

## Global Constraints

- **`Fixtures/perf-baseline.json` 全程不动**（A3）——重录归③。本期只改读取代码。
- **零生产代码改动**（A4）——只碰 `Tests/HandyBarKitTests/`、`scripts/`、`Tests/Scripts/`、`.github/workflows/ci.yml`、docs。`CoreMLEngine`/UI 一行不动。
- **XCTest 门禁断言保持现状**（R3）：`average < entry.averageMS × 1.25`，失败文案不变。新增输出全部是附加行。
- **v1 基线在③之前继续门禁**（C2）：harness 判定统计量跟随 schema 版本（v1→mean，v2→median）；v1 文件无 `methodologyVersion` 字段 → 视为 1，**不算漂移**（否则 v1 门禁当场失效，违反 C2）。methodologyVersion 守卫只对「基线版本 > 代码版本」或「v2 但缺必需字段」报错。
- Python 仅 stdlib（C4）；harness 无头可跑（C3）；harness 输出不触碰 xcstrings（C5，68 keys 不变）。
- 运行模式开关只用文件 flag（C1）：`Fixtures/perf-record.flag` 沿用，不引入 env 开关。
- 净窗口/spread/重试初值 = R2（③校准时复核）：load1<2.0 ∧ cpuBusy<25% ∧ thermal==nominal ∧ memFree>15%；spreadLimit=0.25；脏样本 >1/3 判显著脏；重试 ≤2 次、间隔 30s；**FAIL-REGRESSION 不重试**（R1）。
- 退出码（R2）：0=PASS，1=FAIL-REGRESSION，2=WARN-*，3=harness 错误。
- 方法学不许说谎凑绿（A1）：等不到净窗口就如实 WARN-CONTAMINATED + retry-exhausted 注记。
- 趋势测试 `test_large_image_2048_whole_image_trend` 零改动（N3）。
- 模型已在位（`Sources/HandyBar/Resources/Models/`，从主仓复制）；本地验证用 `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarKitTests/CoreMLPerfTests CODE_SIGNING_ALLOWED=NO`。
- 提交信息风格：`feat:` / `test:` / `ci:` / `docs:` 前缀，中文正文（沿仓库惯例）。

## 输出格式契约（Task 1 与 Task 2 的共同真源）

测试侧新增/扩展的行（harness 解析器按此实现，两侧不得各自漂移）：

1. **主行**（扩展现有 `[perf:<label>]` 行，前缀与前三字段不变保 CI grep 兼容）：
   `[perf:perTilePrediction512] iterations=3 averageMS=1072.4 bestMS=1050.1 worstMS=1098.2 medianMS=1072.4 spreadRatio=0.045 dirtyFrac=0.00 hint=none`
   （`hint` ∈ `none|contaminated|noisy`；浮点位数：MS 一位小数、spread 三位、dirtyFrac 两位。）
2. **样本行**（新，每测量样本一行，紧跟主行之后按 i 升序）：
   `[perf-sample:perTilePrediction512] i=0 t=1765790400.5 ms=1072.4 state=clean load1=0.85 cpuBusy=3.2 thermal=nominal memFree=42.1`
   （`state` ∈ `clean|dirty`；`thermal` ∈ `nominal|fair|serious|critical`；`load1`=pre/post 较大者、`memFree`=pre/post 较小者、`cpuBusy`=该迭代窗口差分、`t`=epoch 秒一位小数。）
3. **verdict-hint 行**（仅 hint≠none 时）：
   `[perf:verdict-hint] perTilePrediction512: dirtyFrac=1.00 spreadRatio=0.012 hint=contaminated — 裸跑判定仅供参考，请运行 scripts/perf_gate.py 归因`
4. **record 行**（扩展现有 `[perf:record]` JSON）：
   `[perf:record] "perTilePrediction512": { "iterations": 3, "averageMS": 1072.42, "bestMS": 1050.12, "worstMS": 1098.20, "medianMS": 1072.42, "spreadRatio": 0.045, "dirtyFrac": 0.0, "samples": [1072.42, 1050.12, 1098.20], "sampleStates": ["clean", "clean", "clean"] }`

**判定表**（harness 纯函数，precedence 自上而下；设计 §5）：

| # | 条件 | 判定 | 重试？ |
|---|---|---|---|
| 1 | dirtyFrac > 1/3 | WARN-CONTAMINATED | 是 |
| 2 | 净 ∧ spreadRatio > 0.25 | WARN-NOISY | 是 |
| 3 | 净 ∧ spread ≤ 0.25 ∧ 门限统计量 > gateLimit | FAIL-REGRESSION | **否**（R1） |
| 4 | 净 ∧ spread ≤ 0.25 ∧ 不超 | PASS | 否 |
| — | 样本状态证据缺失（无 `[perf-sample:]` 行） | WARN-UNATTRIBUTED | 否 |

- `gateLimit = gateStat(entry) × toleranceMultiplier`；`gateStat`：schema v1→`averageMS`，v2→`medianMS`（C2）。
- median/spread/dirtyFrac 由 harness **从样本行重算**（主行字段仅作展示）；spreadRatio=(worst−best)/median。
- 比较一律严格不等（`>` 才触发，等于门限 = PASS，与 XCTest `XCTAssertLessThan` 语义一致）。
- 重试耗尽 → 保留最后判定 + `retry-exhausted` 注记（A1，如实呈现）。
- WARN-UNATTRIBUTED 另含：基线缺失/不可解析。零条可解析主行（模型缺失 XCTSkip / 构建失败）→ harness 错误 exit 3（与「跑了但无法归因」区分）。

---

### Task 1: 测试内机器状态探测 + 稳健统计 + verdict-hint（Swift）

**Files:**
- Create: `Tests/HandyBarKitTests/PerfMachineProbe.swift`（测试 target 新文件；`project.yml` 的 `sources: [Tests/HandyBarKitTests]` 递归收录，**需重跑 `xcodegen generate`**）
- Modify: `Tests/HandyBarKitTests/CoreMLPerfTests.swift`（TimingBox 扩展、两个 gated 测试的 measure 块、`report()`；断言行不动）

**Interfaces:**
- Consumes: 无（叶子；不改生产代码）。
- Produces: `PerfMachineProbe.swift` 的 `MachineSample` / `ProbedSample` 类型；`CoreMLPerfTests` 输出新增上述契约 1-4 行。

- [ ] **Step 1: 新建 `PerfMachineProbe.swift`**

```swift
import Foundation
import Darwin

/// Per-iteration machine-state probe for the perf gate (地基② design §6.1).
/// Mach-level, ~µs per snapshot — must not perturb timing (C6). No shell-out.
struct MachineSample {
    let load1: Double            // getloadavg()[0]
    let cpuBusyPercent: Double   // HOST_CPU_LOAD_INFO tick delta over the sample window
    let thermal: ThermalBand
    let memFreePercent: Double   // 100 * (free + inactive) / total pages (HOST_VM_INFO64)
    let timestamp: Double        // epoch seconds (CFAbsoluteTimeGetCurrent 转 epoch)
}

enum ThermalBand: String { case nominal, fair, serious, critical
    init(_ s: ProcessInfo.ThermalState) {
        switch s { case .nominal: self = .nominal; case .fair: self = .fair
        case .serious: self = .serious; case .critical: self = .critical
        @unknown default: self = .critical }
    }
}

/// 净窗口判据初值（R2；③校准时复核）：load1 < 2.0 ∧ cpuBusy < 25% ∧
/// thermal == .nominal ∧ memFree > 15%。
func isCleanWindow(_ s: MachineSample) -> Bool {
    s.load1 < 2.0 && s.cpuBusyPercent < 25.0 && s.thermal == .nominal && s.memFreePercent > 15.0
}

struct ProbedSample { let ms: Double; let probe: MachineSample; let dirty: Bool }

/// 每测量迭代前后各采一次（设计 §9）：cpuBusy = post 相对 pre 的 tick 差分
/// （即该迭代的测量窗口）；load1/thermal/memFree 取 pre/post 中较差者
/// （load1 取 max、memFree 取 min、thermal 取 band 序较大者）。迭代 dirty =
/// pre 或 post 任一不满足净窗口判据（保守）。首次快照无需差分前置：
/// pre 快照本身记录 CPU ticks 基线，diff 在迭代内部完成。
struct MachineProbe {
    private var previousCPUTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?
    mutating func snapshot() -> MachineSample { ... }   // host_statistics HOST_CPU_LOAD_INFO + host_statistics64 HOST_VM_INFO64 + getloadavg + ProcessInfo.thermalState
    mutating func sampleWindow(pre: MachineSample, post: MachineSample) -> MachineSample { ... } // 合成：cpuBusy 用 pre/post ticks 差分；其余取较差者
}
```

实现要点（§9 留给构建者的部分）：`host_statistics` 用 `HOST_CPU_LOAD_INFO` 填 `host_cpu_load_info`，ticks 累计值；差分公式 `busy% = 100 * Δ(user+system+nice) / Δ(user+system+nice+idle)`。`host_statistics64` 用 `HOST_VM_INFO64` 填 `vm_statistics64`：`total = free_count + active_count + inactive_count + wire_count + ...`（用 `vm_statistics64` 全量页数字段求和作 total，memFree = `(free_count + inactive_count) / total * 100`）。Mach 调用失败（极不可能）→ 返回 `load1: 0, cpuBusy: 0, thermal: .nominal, memFree: 100` 并让 `dirty=true` 兜底？——**不**：失败应让样本标 dirty（诚实，A1），构建者选一种兜底并在注释里写明。

- [ ] **Step 2: `CoreMLPerfTests.swift` — TimingBox 携带探测**

`TimingBox`（第 387-409 行）扩展：`recordMS` 保留（趋势测试用）；新增 `recordSample(_ ms: Double, probe: MachineProbe)` 或等价——measure 块内改为：

```swift
measure(options: options) {
    var probe = machineProbe            // 每迭代局部副本（struct）
    let pre = probe.snapshot()
    let start = CFAbsoluteTimeGetCurrent()
    do { ...prediction...; let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
         let post = probe.snapshot()
         box.recordProbed(ProbedSample(ms: ms, probe: ..., dirty: !isCleanWindow(...)))
    } catch { box.recordError(error) }
}
```

（具体合成方式：`MachineProbe.sampleWindow(pre:post:)` 返回合成样本；dirty = 合成样本不满足 `isCleanWindow`。构建者定型，语义按上述。）`machineProbe` 在 warmup 前初始化（struct 值语义，每测试独立）。

- [ ] **Step 3: `report()` 扩展（第 197-215 行）**

保持：主行前三字段、断言 `average < entry.averageMS × toleranceMultiplier`、失败文案——**逐字不动**（R3/V5）。新增：
1. 从 box 的 ProbedSample 列表算 median / spreadRatio / dirtyFrac；
2. 主行追加 `medianMS=… spreadRatio=… dirtyFrac=… hint=…`（契约 1）；
3. 主行后逐样本打 `[perf-sample:…]` 行（契约 2）；
4. `hint` = dirtyFrac > 1/3 → `contaminated`；否则 spreadRatio > 0.25 → `noisy`；否则 `none`。hint≠none 时打 `[perf:verdict-hint] …` 行（契约 3）。
5. record 模式 JSON 追加 medianMS/spreadRatio/dirtyFrac/samples/sampleStates（契约 4）。

**Run:** `xcodegen generate && xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar CODE_SIGNING_ALLOWED=NO`（编译绿）→ `xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarKitTests/CoreMLPerfTests CODE_SIGNING_ALLOWED=NO`（**V2**：输出含契约 1-3 行；strata 忙时预期 hint=contaminated + 若干 dirty 样本——这正是探测在工作的证据）。断言行为与今日一致（**V5**：失败文案逐字相同；hint 行纯附加）。

- [ ] **Step 4: 提交**

`git add Tests/HandyBarKitTests/PerfMachineProbe.swift Tests/HandyBarKitTests/CoreMLPerfTests.swift && git commit -m "feat: perf 门禁机器状态探测 + median/spread 统计 + verdict-hint 行（地基② Task 1）"`

---

### Task 2: harness 纯核心——解析器 + 判定引擎 + 重试策略（Python，TDD）

**Files:**
- Create: `scripts/perf_gate.py`（本任务只含纯函数 + `--replay` CLI；编排归 Task 4）
- Create: `Tests/Scripts/test_perf_gate.py`

**Interfaces:**
- Consumes: 输出格式契约（上文「输出格式契约」节——逐字实现，不得漂移）。
- Produces: 供 Task 3/4 消费的纯函数集（下列签名即契约）：

```python
Verdict = str  # "PASS" | "FAIL-REGRESSION" | "WARN-CONTAMINATED" | "WARN-NOISY" | "WARN-UNATTRIBUTED"

@dataclass(frozen=True)
class Sample: index: int; ms: float; state: str; t: float = 0.0
@dataclass(frozen=True)
class PerfRun:
    label: str; average_ms: float; best_ms: float; worst_ms: float
    samples: list[Sample]                      # 可为空（老格式日志 → UNATTRIBUTED）
    def median_ms(self) -> float: ...
    def spread_ratio(self) -> float: ...       # (worst-best)/median
    def dirty_frac(self) -> float: ...

def parse_perf_log(text: str) -> list[PerfRun]: ...
    # 解析 [perf:<label>] 主行 + [perf-sample:<label>] 行；忽略 [perf-trend:…]、
    # [perf:record]、[perf:verdict-hint]、其余一切行。主行缺 averageMS/bestMS/worstMS
    # → 该行不可解析（跳过并计数）；medianMS/spreadRatio/dirtyFrac/hint 可选（重算覆盖）。

def verdict_for_run(run: PerfRun, gate_limit_ms: float, *,
                    spread_limit: float = 0.25, dirty_frac_limit: float = 1.0/3.0) -> Verdict:
    # 判定表（严格 >；样本为空 → WARN-UNATTRIBUTED）

def should_retry(verdict: Verdict, retries_used: int, max_retries: int = 2) -> bool:
    # 仅 CONTAMINATED/NOISY 且未达上限 → True（R1：FAIL 永不重试）

EXIT_CODES = {"PASS": 0, "FAIL-REGRESSION": 1,
              "WARN-CONTAMINATED": 2, "WARN-NOISY": 2, "WARN-UNATTRIBUTED": 2}
```

- [ ] **Step 1: 先写 `Tests/Scripts/test_perf_gate.py`（TDD——红）**

测试用例清单（全部 stdlib `unittest`，无模型、无子进程，CI 可跑）：
1. `test_parse_main_line_full` / `test_parse_sample_lines` / `test_parse_ignores_trend_record_hint_lines` / `test_parse_unparseable_main_line_skipped`
2. `test_verdict_contaminated_beats_low_spread`（**precedence**：2/3 脏 ∧ spread 0.012 → CONTAMINATED，不是 FAIL——1686 争用事故签名）
3. `test_verdict_noisy_clean_high_spread`（[878, 1913, 1236] 全净 → spread≈0.84 → NOISY——878↔1913 振荡事故签名）
4. `test_verdict_fail_regression_clean_low_spread_over_gate`（[11850, 11860, 11840] 净 ∧ 低 spread ∧ gateLimit=10249.9 → FAIL-REGRESSION——whole-image 真漂移签名）
5. `test_verdict_pass` / `test_verdict_boundaries`（dirtyFrac 恰 =1/3 → 不判脏；spread 恰 =0.25 → 不判噪；统计量恰 =gateLimit → PASS）
6. `test_verdict_unattributed_no_samples`（老格式日志：主行可解析、零样本行 → UNATTRIBUTED）
7. `test_retry_policy`（CONTAMINATED/NOISY → retry；FAIL/PASS → stop；达上限 → stop）
8. `test_spread_and_median_computation`（中位数偶数样本取中间两数平均；spread 公式）

- [ ] **Step 2: 实现 `scripts/perf_gate.py` 纯核心至全绿**

`--replay <logfile>` CLI：解析 → 对每个 run 用 `Fixtures/perf-baseline.json` 的对应 entry 算 gateLimit（本任务先固定 mean-based——schema 版本感知归 Task 3）→ 打判定报告到 stdout → 退出码按 `EXIT_CODES`（多 run 取最差：FAIL > WARN > PASS；UNATTRIBUTED 视为 WARN）。报告格式草图（Task 4 编排复用）：

```
== HandyBar perf gate (replay) ==
perTilePrediction512: WARN-CONTAMINATED  median=1686.0ms gate=1340.5ms spread=0.012 dirtyFrac=1.00 samples=dirty×3
wholeImage512x4:      FAIL-REGRESSION   median=11850.0ms gate=10249.9ms spread=0.002 dirtyFrac=0.00 samples=clean×3
```

- [ ] **Step 3: 验证 + 提交**

**Run:** `python3 -m unittest discover -s Tests/Scripts -v`（新测试全绿 + 既有 31 不回归）→ `python3 scripts/perf_gate.py --replay <用 Task 1 实跑日志存盘的文件>`（手工核对判定与肉眼一致）。
`git add scripts/perf_gate.py Tests/Scripts/test_perf_gate.py && git commit -m "feat(scripts): perf_gate 判定引擎 + 解析器纯函数 + 历史事故重放单测（地基② Task 2）"`

---

### Task 3: 基线 schema v2 读取 + methodologyVersion 守卫（Swift + harness）

**Files:**
- Modify: `Tests/HandyBarKitTests/CoreMLPerfTests.swift`（`PerfBaseline`/`PerfEntry` 解码 + `loadValidatedBaseline` 守卫）
- Modify: `scripts/perf_gate.py`（`load_baseline` + `gate_stat_ms`）
- Modify: `Tests/Scripts/test_perf_gate.py`（reader 用例）

**Interfaces:**
- Consumes: Task 2 纯函数集；现有基线身份守卫模式（tolerance/model/computeUnits，第 229-242 行）。
- Produces: Swift 侧可解码 v1+v2 基线；harness 侧 `load_baseline(path) -> BaselineConfig | raises BaselineError`、`gate_stat_ms(entry, schema_version) -> float`。

- [ ] **Step 1: Swift 解码扩展**

`PerfEntry` 增可选字段：`medianMS: Double?`、`spreadRatio: Double?`、`samples: [Double]?`、`sampleStates: [String]?`（v1 文件无这些键 → nil，Codable 自动）。`PerfBaseline` 增 `methodologyVersion: Int?`（v1 无 → nil，读时 `?? 1`）。断言逻辑不变（仍用 `averageMS`——R3，v2 entry 保留 averageMS 供趋势与门禁）。

- [ ] **Step 2: Swift 守卫扩展（`loadValidatedBaseline`）**

新增一条 guard（沿既有模式抛 `BaselineConfigError`）：

```swift
let bv = loaded.methodologyVersion ?? 1   // v1 文件无字段 → 1；C2：旧版本不算漂移
guard bv <= 2 else {
    throw BaselineConfigError("baseline methodologyVersion \(bv) exceeds the code's supported version 2 — re-record the baseline (Fixtures/perf-record.flag)")
}
if loaded.schemaVersion == 2 {
    guard loaded.perTilePrediction512.medianMS != nil, loaded.wholeImage512x4.medianMS != nil else {
        throw BaselineConfigError("schemaVersion 2 baseline missing medianMS in one or more entries — re-record")
    }
}
```

（「漂移→re-record」按危险方向解释：基线比代码新 / v2 缺字段才报错；v1 兼容是 C2 的明确要求，设计 §6.3 与 C2 冲突时以 C2 为准——此裁决记入计划注记。）

- [ ] **Step 3: harness reader（Python）**

```python
def load_baseline(path: str) -> dict:   # 抛 BaselineError（文件缺失/JSON 坏/版本不支持/字段缺失）
def gate_stat_ms(entry: dict, schema_version: int) -> float:
    # v1 → entry["averageMS"]；v2 → entry["medianMS"]（C2）
```

`--replay` 与（Task 4 的）主流程改用它算 gateLimit。`toleranceMultiplier` 从基线读（与代码常量 1.25 的守卫在 Swift 侧已有；harness 侧只做「基线声明值 × 1.25」？——**不**：harness 直接用基线文件的 `toleranceMultiplier`，因为 harness 不承载 Swift 常量；若两者漂移由 Swift 门禁暴露。注释写明。）

测试用例：`test_load_baseline_v1_ok`（mean 统计量）、`test_load_baseline_v2_ok`（median 统计量）、`test_load_baseline_v3_rejected`、`test_load_baseline_v2_missing_median_rejected`、`test_load_baseline_missing_file_raises`、`test_gate_stat_version_aware`。

- [ ] **Step 4: 验证 + 提交**

**Run:** `python3 -m unittest discover -s Tests/Scripts`（全绿）→ `xcodebuild build … CODE_SIGNING_ALLOWED=NO`（Swift 编译绿）→ 本地跑 perf 类确认 v1 基线下门禁行为与 Task 1 后一致（V5 延伸）。
`git add -A && git commit -m "feat: 基线 schema v2 读取 + methodologyVersion 守卫（Swift 解码 + harness 版本感知 gateStat）（地基② Task 3）"`

---

### Task 4: harness 编排——子进程、有界重试、record 模式、证据报告

**Files:**
- Modify: `scripts/perf_gate.py`（编排层；纯核心不动）
- Modify: `Tests/Scripts/test_perf_gate.py`（编排层用例，注入假 runner/假探测）

**Interfaces:**
- Consumes: Task 2 纯函数、Task 3 reader。
- Produces: `main(argv)` CLI：`python3 scripts/perf_gate.py [--replay LOG | 默认实跑] [--record] [--record-out DIR] [--sessions N] [--max-retries N] [--retry-delay S] [--spread-limit F] [--baseline PATH]`。默认 = 实跑 + 判定 + 重试 + 报告，退出码按 `EXIT_CODES`/3。

- [ ] **Step 1: 实跑编排**

1. 预探测（轻量，Python 侧）：`os.getloadavg()[0]`；`vm_stat` 解析 memFree%（与 Swift 同式：(free+inactive)/total，页大小取 `vm_stat` 首行）；热状态 best-effort `pmset -g therm`（失败→unknown，不阻塞）。预探测**只记录进报告**，不在跑前阻塞（权威净/脏判定来自样本行）——例外：`--record` 模式预探测不净 → **拒录 exit 3**（A1，省墙钟）。
2. `subprocess.run`：`xcodebuild test -project HandyBar.xcodeproj -scheme HandyBar -only-testing:HandyBarKitTests/CoreMLPerfTests CODE_SIGNING_ALLOWED=NO`，stdout+stderr 落盘日志文件（`--log <path>` 可选，默认 tempfile）。
3. 解析 → 每 run 判定 → `should_retry` 循环（间隔 `--retry-delay` 默认 30s，上限 `--max-retries` 默认 2；每次重试整跑重放）。
4. CONTAMINATED/NOISY 判定 → best-effort `ps -A -o pid,pcpu,comm -r | head -8` 快照入报告（失败不致命）。
5. 报告：判定 + 每 run 证据表（median/gate/spread/dirtyFrac/样本状态）+ 机器状态 + 重试注记（含 retry-exhausted）+ ps 快照。多 run 取最差（FAIL > WARN > PASS）。零条可解析主行 → exit 3（消息指明模型缺失/构建失败可能）。

- [ ] **Step 2: record 模式**

`--record`：预探测净 → `touch Fixtures/perf-record.flag` → 实跑 → 解析 `[perf:record]` 行 + 样本行 → **全部 gated 样本 state=clean 才出候选**（中途变脏 → 拒录 exit 3，消息建议重跑）→ 组装 v2 JSON（schemaVersion 2 / methodologyVersion 2 / recordedState{load1,memFreePercent,thermal,probes:"swift+py"} / recordingProtocol{sessions,measureIterations:2,warmup:1,cleanWindowRequired:true} / machine（`sysctl -n hw.model`）/ macOS（`sw_vers -productVersion`）/ computeUnits "cpuAndGPU" / modelID "x4plus" / modelFileName / fixture / toleranceMultiplier（从 v1 基线继承）/ methodology 文本 / 两 entry 含 medianMS+spreadRatio+samples+sampleStates）→ **候选 JSON 只打 stdout**（进度全走 stderr，重定向即得纯 JSON）；`--record-out DIR --sessions N` → N 个 `session-<i>.json`。收尾 `rm -f` record flag。

- [ ] **Step 3: 编排层单测（注入，无真实子进程）**

`FakeRunner`（返回预置日志文本）驱动：重试循环计数与间隔参数传递、retry-exhausted 注记、ps 快照仅脏判定触发、record 拒录两路径（预探测不净 / 样本中途脏）、exit 3 零解析行路径、record 候选 JSON 结构完整性（对照 v2 schema 字段清单断言键集合）。

- [ ] **Step 4: 验证 + 提交**

**Run:** `python3 -m unittest discover -s Tests/Scripts`（全绿）→ 实跑一次 `python3 scripts/perf_gate.py`（strata 忙时预期 WARN-CONTAMINATED + retry 注记 + ps 快照——**V3** 预演；记录实际输出到 Task 5 的验证记录）。
`git add -A && git commit -m "feat(scripts): perf_gate 编排（子进程/有界重试/record 模式/证据报告）（地基② Task 4）"`

---

### Task 5: CI 接线 + 文档同步 + 全量验证（V3-V6）+ owner 报告

**Files:**
- Modify: `.github/workflows/ci.yml`（nightly-perf job）
- Modify: `docs/superpowers/specs/2026-12-15-handybar-phase2-perf-methodology-design.md`（实施状态 + 验证记录附录）
- Modify: `docs/superpowers/specs/2026-12-14-handybar-phase2-streaming-blend-design.md`（§105 路线行加 ② 文档指针，一行）
- Append: `/Users/jay/Documents/默认项目/HandyBar/.planning/2026-12-12-handybar-phase0/progress.md`（pwf 台账里程碑条目）

- [ ] **Step 1: nightly-perf 接线（warn-only 不变，A5）**

替换 `CoreML perf …` step 的 run 块（`touch Fixtures/perf-large.flag` 保留——趋势数据仍要；`continue-on-error: true` 保留）：

```yaml
      - name: CoreML perf gate (perf_gate.py — verdict + attribution, warn-only)
        id: perf
        continue-on-error: true
        run: |
          set -o pipefail
          # FILE flag（xcodebuild 洗 env）：开启 2048 趋势测试（nightly-only）。
          touch Fixtures/perf-large.flag
          # 判定引擎自带预探测/重试/证据报告；退出码 0/1/2/3 全部 warn-only
          # （runner 硬件 ≠ owner 机器，门禁仅 owner 机权威）。
          python3 scripts/perf_gate.py 2>&1 | tee "$RUNNER_TEMP/perf.log"
```

`Surface perf results` step：保留 `[perf` grep 块；追加 harness 报告（`tail` 判定行或全量报告）入 step summary；`::warning::` 文案更新为引用 harness 判定（「reproduce on the owner machine with: python3 scripts/perf_gate.py」）。阻塞套件（build-test/parity-e2e）零改动。

- [ ] **Step 2: 全量验证**

- **V3（争用复现）**：strata 忙时跑 `python3 scripts/perf_gate.py` → 预期 WARN-CONTAMINATED（或 NOISY），**不是 FAIL**；证据含 dirty 样本 + ps 快照。若此刻恰有净窗口 → 如实记录实际判定（两种都是有效验证，A1）。
- **V4（净分类）**：若净窗口出现 → whole-image vs v1 基线预期 **FAIL-REGRESSION**（已知 +45% 漂移，门禁有牙齿的证明）；per-tile 净窗口预期 PASS。**若无净窗口 → 如实记录「deferred to ③」，合成重放（Task 2 单测）已覆盖判定逻辑**——不制造假绿。
- **V5（裸跑回归）**：`xcodebuild test … -only-testing:HandyBarKitTests/CoreMLPerfTests` → 断言文案与今日逐字一致；hint 行仅在脏/噪时附加。
- **V6（常规检查）**：`python3 scripts/check_localization.py Sources/HandyBar/Resources/Localizable.xcstrings` → 68 keys OK；`python3 -m unittest discover -s Tests/Scripts` → 31 既有 + 新增全绿；`xcodebuild build -project HandyBar.xcodeproj -scheme HandyBar CODE_SIGNING_ALLOWED=NO` 绿；`git status` 确认 `Fixtures/perf-baseline.json` 零改动（A3）。

- [ ] **Step 3: 文档同步**

②设计文档头部状态行追加「已实施（日期）+ 计划 `docs/superpowers/plans/2026-12-15-…`」；文末追加「实施记录」节：任务完成表 + V3-V6 实测结果 + 偏差记录（如无写「无」）。Phase 2 流式混合设计文档 §105 路线行追加 `（→ 2026-12-15-handybar-phase2-perf-methodology-design.md）`。

- [ ] **Step 4: pwf 台账 + 提交**

向 `/Users/jay/Documents/默认项目/HandyBar/.planning/2026-12-12-handybar-phase0/progress.md` 追加里程碑条目（地基②完成：判定语义落地、V 结果、下一步③）。
`git add -A && git commit -m "ci: nightly-perf 接线 perf_gate + 地基②实施记录与验证结果（地基② Task 5）"`

- [ ] **Step 5: owner 报告**

向 owner 汇报：判定语义表 + V3-V6 实测结果 + 「③就绪」声明（净窗口跑 `python3 scripts/perf_gate.py --record` → v2 候选 → 转录基线 → whole-image 红消）。**合并/推送决策 = owner 停止点。**

---

## 验证矩阵（设计 §7 → 任务）

| 设计条目 | 落点 | 说明 |
|---|---|---|
| V1 单测（判定表 + 事故重放 + 重试 + 解析） | Task 2 Step 1-2 | 三事故签名全部入单测 |
| V2 测试内标注行 | Task 1 Step 3 | 本地实跑核对契约 1-3 |
| V3 争用 → CONTAMINATED | Task 4 Step 4（预演）+ Task 5 Step 2 | 净窗口不可得时如实记录 |
| V4 净分类（whole-image FAIL / per-tile PASS） | Task 5 Step 2 | 条件性：无净窗口 → deferred ③ |
| V5 裸跑断言零漂移 | Task 1 Step 3 + Task 3 Step 4 + Task 5 Step 2 | 断言逐字不动 |
| V6 常规检查 | Task 5 Step 2 | localization 68 / unittest / build / A3 |

## 风险与回滚

- **Mach API 细节翻车**（Task 1）：探测失败不得让测试变红——兜底策略（标 dirty 或标 unknown→UNATTRIBUTED）在 Step 1 定型并注释；单测不覆盖 Mach 层（不可测），靠 V2 实跑验证。
- **XCTest measure 块内 snapshot 扰动计时**（C6）：snapshot ~µs 级；若 V2 实测 spread 异常放大，回退为「每迭代仅 post 采样」。
- **harness 编排 bug 弄脏工作区**（record flag 残留）：收尾 `rm -f` + `git status` 检查；flag 本就 gitignored。
- 全部改动限于测试 target / scripts / CI 配置 / docs——回滚 = revert 提交，零生产影响。