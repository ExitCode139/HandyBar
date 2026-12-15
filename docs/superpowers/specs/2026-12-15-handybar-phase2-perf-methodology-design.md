# HandyBar 地基②：perf 方法学鲁棒化 —— 短设计

- 日期：2026-12-15
- 状态：**owner 已批准（2026-12-15）**——方案 C + R1-R7 裁决全数核可，进入 writing-plans；**已实施（2026-12-15）**——计划 `docs/superpowers/plans/2026-12-15-handybar-phase2-perf-methodology.md`
- 前序：Phase 2 地基①（流式混合）已合并推送（`main` @ `109896a`）；地基②规格来源 = Phase 2 设计文档 §「② perf 方法学鲁棒化（另文短设计 + owner 对话）」
- 分支：`phase2-perf-methodology`

## 1. 意图与 why

现行门禁（`CoreMLPerfTests` + `Fixtures/perf-baseline.json`）：3 样本均值 < 基线 × 1.25。三次已定性的事故证明它在共享机器上不可信：

1. **硬件分钟级振荡**：per-tile 跨 harness 878↔1913（2026-12-14 Phase 1 事故）；基线自身 spread 已达 40%（best 878 / worst 1236）——振荡被固化进基线。
2. **忙机争用假红**：strata 引擎常驻（观测到 CPU 98% / RAM 85.8%，且正在服务会话——本机多数时间可能是脏的）→ per-tile 1686 vs 门槛 1340.5（2026-12-15 合并验证事故；树逐字节相同、spread 仅 1.2%、争用为时段性）。
3. **真实漂移**：带混合重构后 whole-image 8200→~11850ms（+45%），跨两次独立运行差 0.3%——稳定，非噪声（2026-12-14/15）。

**核心缺口**：现行方法学区分不了 2 和 3——两者都表现为「超阈值」，归因全靠人肉调查（本轮 idle 复测的痛点）。owner 裁决：idle 复测并入本地基；方法学必须自带归因。

目标一句话：**假红有证据、真回归不漏网、判定可复现。**

## 2. 目标 / 非目标 / 反目标

**目标**
- G1 机器状态探测 + 样本标注（测试内，Mach 级 API，无外部依赖）
- G2 稳健统计（median / spread）成为归因主统计量
- G3 脚本级有界重试 + 判定引擎（`scripts/perf_gate.py`）：PASS / FAIL-REGRESSION / WARN-CONTAMINATED / WARN-NOISY / WARN-UNATTRIBUTED
- G4 基线 schema v2（median + spread + 录制时机器状态 + 录制协议字段）+ v1 兼容门禁（③重录前继续有效）
- G5 harness `--record` 模式：净窗口门禁式录制（③直接执行）
- G6 CI nightly-perf 接线（warn-only 不变）

**非目标**
- N1 ③基线重录的执行——后续任务；②只建能力 + 用 v1 基线验证
- N2 阶段级计时分解（decode/tile/predict/merge/encode）——需给生产代码（CoreMLEngine）加计时钩子，排除；记为未来候选（它能让「+45% 去哪了」自解释）
- N3 2048 trend 测试改动——维持现状
- N4 跨机器/多基线管理——不在本期

**反目标**（技术上成功也算失败）
- A1 在脏机器上制造「干净」判定——方法学不许说谎凑绿
- A2 对统计不可信样本硬门禁（噪声窗口的均值）
- A3 ②期间触碰 `Fixtures/perf-baseline.json`（重录归③）
- A4 生产代码改动（CoreMLEngine/UI 零改动）
- A5 把 CI perf 变成阻塞门禁（nightly 维持 warn-only）

## 3. 约束

- C1 `xcodebuild test` 洗掉 shell 环境 → 运行模式开关只能用文件 flag（既有机制，沿用）
- C2 v1 基线在③之前继续门禁；harness 判定统计量跟随基线 schema 版本（v1→mean 比对，v2→median 比对）
- C3 测试无模型时 XCTSkip（既有模式）；harness 无头可跑（CI）
- C4 harness 仅 Python 3 标准库（仓库脚本惯例：fetch_models / parity_check / check_localization）
- C5 harness 输出为开发者向 → 不触碰 xcstrings / 本地化（68 keys 不变）
- C6 测试内探测不得扰动计时（Mach 调用 ~µs 级，可接受）

## 4. 方案（owner 2026-12-15 选定 C）

- **A. 探测 + 标注**：照常测，结果附机器状态；脏机超阈 → WARN，净机超阈 → FAIL。最简单，但脏机结果仍需人跟进——归因还是手工，正是本痛点。弃。
- **B. 探测 + 有界重试（脚本为主）**：脏则整跑重试，只拿净窗口做门禁。置信度高，但无测试内样本标注，median/spread 归因缺失，重试粒度粗（整跑重放）。弃。
- **C. 混合（选定）**：测试内状态采样 + 稳健统计，脚本级有界重试 + 判定引擎。三种已知失效模式各走各的判定路径。代价：两层协调（verdict-hint 行引导裸跑用户去 harness）。

## 5. 判定语义（核心）

判定表（precedence 自上而下；脏探测优先——争用是最可操作的状态）：

| # | 机器状态 | spread | 统计量 vs 门槛 | 判定 |
|---|---|---|---|---|
| 1 | 显著脏样本 | 任意 | 任意 | WARN-CONTAMINATED |
| 2 | 净 | > spreadLimit | 任意 | WARN-NOISY |
| 3 | 净 | ≤ spreadLimit | 超 | FAIL-REGRESSION |
| 4 | 净 | ≤ spreadLimit | 不超 | PASS |

- **显著脏样本**：>1/3 测量迭代带脏标注（初值，我的裁决 R2）。
- **spreadRatio** = (worst − best) / median；spreadLimit 初值 0.25（R2，③校准时复核）。
- **重试**：判定 1/2 → 脚本有界重试（≤2 次追加，间隔 30s，R2）；**FAIL-REGRESSION 不重试**——净窗口低 spread 的超阈正是要抓的东西，重试会稀释门禁的牙齿（R1）；重试耗尽 → 终判定附「retry-exhausted」注记，如实呈现（A1）。
- **verdict-hint**：裸 `xcodebuild` 跑到判定 1/2 情形时，测试内打一行醒目 `[perf:verdict-hint]` 引导用 `scripts/perf_gate.py` 归因；XCTest 断言本身保持现状（R3，见下）。

## 6. 组件草图

### 6.1 测试内（`CoreMLPerfTests.swift` 扩展）
- 探测模块：load1（`getloadavg`）、系统 CPU busy%（`host_statistics` HOST_CPU_LOAD_INFO 差分采样）、热状态（`ProcessInfo.thermalState`）、内存 free%（`host_statistics64` HOST_VM_INFO64）。
- 净窗口初值判据（R2，③校准）：load1 < 2.0 ∧ cpuBusy < 25% ∧ thermal == .nominal ∧ memFree > 15%。
- 每个测量迭代前后各采一次探测，样本标注 `{ms, state, t}`；探测时间线随结果输出。
- `[perf:]` 行扩展：medianMS、spreadRatio、逐样本状态、探测时间线；触发判定 1/2 时加打 `[perf:verdict-hint]`。
- record 模式（`perf-record.flag`）沿用 + 增发 median/spread 字段（供③转录 v2）。
- **XCTest 门禁断言保持现状**（v1 mean-based；R3）：裸跑行为零漂移，判定智能全部在 harness 层。理由：最小行为变更；「不对噪声硬门禁」的原则在判定层实现，不靠削弱测试内断言。

### 6.2 Harness（`scripts/perf_gate.py`，新增）
- 流程：预探测 → xcodebuild 跑 perf 类 → 解析 `[perf:]` 行 → 判定引擎 → 判定 1/2 则有界重试 → 终报告（判定 + 证据表 + 机器状态 + retry 注记）。
- **判定引擎 = 纯函数**（输入：解析后的行 + 探测数据）→ 可单测、可重放历史事故（R4）。
- `--record` 模式：要求净窗口（探测不净 → 拒录，A1）；session 数参数化（③定）；输出 v2 JSON 候选（recordedState + 协议字段齐全）。
- 退出码（R2）：0 = PASS；1 = FAIL-REGRESSION；2 = WARN-*；3 = harness 错误。
- 诊断增强：脏判定时 best-effort `ps` top-CPU 快照作证据（脚本可 shell out；测试内不 shell）。

### 6.3 基线 schema v2（`Fixtures/perf-baseline.json`——②只改读取代码，文件③才写）
- `schemaVersion: 2` + `methodologyVersion: 2`；entry 增 medianMS / spreadRatio / samples（保留 best/worst/mean 供趋势）。
- 顶层增 `recordedState`（录制时探测快照）+ `recordingProtocol`（净窗口要求、session 数）。
- 身份守卫扩展：methodologyVersion 漂移 → 「re-record」错误（沿用现有守卫模式：tolerance/model/computeUnits 同款）。
- v1 兼容：②两种版本都能读；门禁统计量跟随版本（C2）。

### 6.4 CI（`.github/workflows/ci.yml`）
- nightly-perf job 改调 `scripts/perf_gate.py`（warn-only 不变，A5）；判定 + 证据进 step summary。
- 阻塞套件不变（perf 类仍 skip；runner 硬件 ≠ owner 机器）。

## 7. 验证计划（②的出口判据）

- V1 单测（`Tests/Scripts/test_perf_gate.py`，快、无模型、CI 可跑）：判定表全覆盖 + **历史事故重放**（合成 878↔1913 振荡签名 → NOISY；1686 争用签名 → CONTAMINATED；whole-image 稳定超阈签名 → FAIL-REGRESSION）+ 重试循环 + 解析器。
- V2 测试内：本地跑 perf 类，`[perf:]` 行带状态标注 + median/spread。
- V3 争用复现：strata 忙时跑（现在就是常态）→ harness 判 WARN-CONTAMINATED 而非 FAIL。
- V4 净分类：whole-image vs v1 基线 → **预期 FAIL-REGRESSION**（证明门禁仍有牙齿 + 归因能与噪声区分——它正是那个已知漂移，③重录后消红）；per-tile 净窗口 → PASS。
- V5 裸跑回归：v1 门禁断言无漂移（verdict-hint 不触发时行为与今日一致）。
- V6 常规检查：localization 68 keys 不变、`python3 -m unittest discover -s Tests/Scripts` 全绿、scripts 31/31 不回归。

## 8. Owner 已决 vs 我的裁决

**Owner 已决**（对话记录）：
- 地基②方向 + C 混合方案（2026-12-15）
- idle perf 复测并入②（2026-12-15）
- ②→③顺序（Phase 2 设计文档先例）

**我的裁决**（owner 读文档时核可）：
- R1 判定表 precedence + FAIL 不重试（保门禁牙齿）
- R2 初值：净窗口判据（load1<2 ∧ cpuBusy<25% ∧ nominal ∧ memFree>15%）、spreadLimit 0.25、显著脏 =>1/3 迭代、重试 ≤2 次 + 30s 间隔、退出码 0/1/2/3
- R3 XCTest 断言保持现状（v1 mean-based），判定智能在 harness 层；verdict-hint 行引导
- R4 harness = Python stdlib；判定引擎纯函数 + 单测重放
- R5 v2 schema 字段 + methodologyVersion 守卫
- R6 阶段分解（N2）排除，记未来候选
- R7 CI nightly 接线（warn-only 不变）

## 9. 留给构建者的

- Mach API 具体选型（host_statistics vs host_processor_info）与探测实现细节
- 探测采样窗口实现（每迭代前后各一次即可，不做连续采样）
- ③的录制协议参数（session 数、净窗口持续时长）——harness 支持参数化，③定
- 重试退避细节（固定 30s 起步即可）

## 10. 规模与交接

- 规模：中小，预计 ~5 任务（①测试内探测+统计 ②schema v2 读取+版本感知门禁 ③harness+单测 ④CI 接线 ⑤文档同步+验证跑 V2-V6）。**零生产代码改动**。
- 交接：②出口 = V1-V6 全绿 + owner 核可判定语义 → ③在净窗口跑 `scripts/perf_gate.py --record` → v2 基线 → whole-image 红消。
## 11. 实施记录（2026-12-15）

### 任务完成表

| 任务 | 内容 | 提交 | 评审 |
|---|---|---|---|
| 1 | 测试内探测 + median/spread + verdict-hint（Swift） | `dcbdc79` + UInt64 下溢修复 `c77de06` | Approved |
| 2 | harness 纯核心（解析器 + 判定引擎 + 重试策略） | `a936546` | Approved |
| 3 | 基线 v2 读取 + methodologyVersion 守卫 | Swift `825c165` / Py `a5d4c32` + Critical 修复 `1c82727` | 双 Approved（修复经 R7 抽查） |
| 4 | 编排（子进程/有界重试/record 模式/证据报告） | `bdc15b7` + review 修复 `69d7218` | Needs fixes → R7 抽查验收通过 |
| 5 | CI 接线 + 文档同步 + V3-V6 验证 | 本提交 | — |

合并：轨 A fast-forward `1dcb475..825c165`，轨 B merge commit `5484f87`。安全证据：两轨文件集不相交；merge-tree 干跑无冲突；纯核心 AST 级两次核查 IDENTICAL（冻结区零字节变动）；`Fixtures/perf-baseline.json` 零改动（C2/A3 守住）；合并后 `xcodegen generate` + build-for-testing SUCCEEDED。

### V3-V6 实测结果

- **V1**（判定表 + 三事故重放 + 重试 + 解析单测）：97 绿（`python3 -m unittest discover -s Tests/Scripts`）。
- **V2**（测试内标注行）：live-run 日志 10 条契约行齐全——`[perf:<label>]` 主线（含 medianMS/spreadRatio/dirtyFrac/hint）、`[perf-sample:<label>]` 逐样本状态行、`[perf:verdict-hint]` 提示行，字段序与输出格式契约一致。
- **V3**（争用 → CONTAMINATED）：strata 忙时实跑 → **WARN-CONTAMINATED exit 2**（dirtyFrac=1.00），有界重试 2 次（30s）后 retry-exhausted 如实保留判定（A1 不造假绿），ps 快照钉死 strata 引擎 87.4% CPU——归因证据链完整，**无 FAIL 假红**。`--replay` 重放同一日志 → 判定逐字一致、exit 2（seam 验证通过）。
- **V4**（净分类）：本轮无净窗口（全部样本 dirty）→ 按计划 **deferred to ③**（合成重放已覆盖判定逻辑，不制造假绿）。备注：wholeImage512x4 median 13770.5ms vs gate 10249.9ms——净窗口下预期 FAIL-REGRESSION（已知漂移，门禁有牙齿的证明留待 ③）。
- **V5**（裸跑断言零漂移）：合并范围 diff 中 XCTAssert 行零变动（断言文案逐字一致，R3 自证）；hint 行仅脏/噪时附加（实测 hint=contaminated）。
- **V6**（常规检查）：localization 68 keys OK · unittest 97 绿 · `xcodebuild build-for-testing`（合并态 + xcodegen 后）TEST BUILD SUCCEEDED · Fixtures 零改动。

### 偏差记录

1. **CI 调用加 `--log`**：计划片段为裸 `python3 scripts/perf_gate.py | tee`；实施加 `--log "$RUNNER_TEMP/xcodebuild.log"`——harness stdout 不含 `[perf` 契约行（在捕获的日志内），Surface step 改从固定日志 grep 契约行 + 追加 harness 报告入 step summary。warn-only 语义不变（continue-on-error + 退出码 0/1/2/3 全部降级）。
2. **V4 deferred to ③**：无净窗口，计划明示允许；判定逻辑由 V1 合成重放覆盖。
3. 其余：无。递延复核项（SDD 台账在案，③ 处理）：memFree 互斥分母复核 / probedMS.isEmpty 回退分支 / Task 2 五 Minor / Task 3-Swift v2 分支 e2e 覆盖。Task 3-Py「非 dict entry 旁路」Minor 已实测关闭：`gate_stat_ms` 对坏 entry 抛 TypeError/KeyError（判定期响亮失败 → harness error，fail-safe）。

## 12. ③ 实施记录（2026-12-15，基线重录）

- **校准**（`6b4d691`）：样本级 load1 净窗门限 2.0→2.5（owner 批准）。依据：② R2 初值对长测试自身足迹系统性误拒——wholeImage512x4 持续负载（~11.5s×3+warmup）把 1 分钟负载均值推至 2.07-2.13，而实测争用带样本 ≥3.19（2026-12-14/15 事故）；2.5 在净窗（≤2.13）与争用带（≥3.19）之间分离，两侧余量有据。Python 预探测保持 2.0（点式门不受测试足迹影响）。新增 `PerfMachineProbeTests` 6 个边界钉死（2.49/2.51/2.13 放行/3.19 仍拒/cpuBusy 与 memFree 边界不松动）。
- **录制**（净窗：load1=1.79 / memFree=62.5% / thermal nominal，swift+py 双探测）：session-0 全样本 clean——perTile median **880.8ms**（spread 0.002）/ wholeImage median **11239.5ms**（spread 0.008）。vs v1：perTile −17.9%（v1 系争用下录制，今日值 ≈ v1 best 878——事故#1「振荡固化进基线」实锤）；wholeImage +37.1%（与已知带混合漂移一致）。
- **V4 达成**（② 递延项闭环）：V4a 净窗日志 vs v1 旧基线 → perTile PASS + wholeImage **FAIL-REGRESSION**（exit 1——门禁有牙齿）；V4b vs v2 候选 → **双 PASS**（exit 0——新基线不误红）。
- **基线替换**（`b9cf1e3`，C2 解锁，owner 批准）：`Fixtures/perf-baseline.json` → v2（schemaVersion 2 / methodologyVersion 2 / tolerance 1.25；溯源字段齐全：Mac14,5 / macOS 15.8.3 / x4plus / cpuAndGPU / 512×512 合成 fixture / recordedState / recordingProtocol）。
- **live 确认**（同窗口裸跑）：pre-probe 净 → 双 **PASS**（exit 0）——perTile 880.7（与录制值差 0.01%）/ wholeImage 11459.3（差 +2.0%），clean×3，attempt 1 即过无重试。
- **递延复核全闭环**：① memFree 互斥分母——vm_stat/top 独立复算吻合（公式健全，active/wired 不计入可用）；② probedMS.isEmpty 回退——不可达（recordProbed 双列表追加）且 harness 对缺失证据拒录，无法伪造绿；③ Task 2 五 Minor——#1 argparse→64（Task 4 F4）/ #2 报告格式（Task 4 自持）/ #3 CLI-replay 单测（`test_replay_exit_code_matrix_via_main`）/ #4 stderr 诊断（Task 3-Py）/ #5 证据完整性守护（**`0545b9c` 新增**：样本数≠主行 iterations → UNATTRIBUTED，防坏行缩小 dirtyFrac 分母致假 PASS；103 绿；老格式日志向后兼容）；④ Task 3-Swift v2 分支 e2e——live 跑解码真实 v2 基线（XCTest 断言绿 = v2 解码路径运行时覆盖）。
- **methodology 文案评审**：v2 候选文本准确自述（净窗判据/迭代口径/门禁来源/R3 断言口径均如实；阈值钉在代码+注释+单测），不改动。
- 偏差：无。下一步：④ A 级 PowerToys 模块。
