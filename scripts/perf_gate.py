#!/usr/bin/env python3
"""HandyBar perf 归因 harness（地基②：Task 2 纯核心 + Task 4 编排层）。

纯核心（Task 2，冻结）：解析 [perf:<label>] 主行与 [perf-sample:<label>]
样本行（输出格式契约与 Swift 测试侧共享，两侧不得漂移），实现判定表
（设计 §5）、重试策略（R1：FAIL 永不重试）与 --replay 入口。基线读取
（Task 3-Py）：schema v1/v2 版本感知门禁来源。

编排层（Task 4）：实跑编排（xcodebuild 子进程 → 解析 → 每 run 判定 →
有界重试 → 证据报告）、record 模式（净窗口 required、严格拒录、组装 v2
候选）、退出码语义（R2：0=PASS、1=FAIL、2=WARN、3=harness 错误；
argparse 用法错误重映射 64——集成注记 #1）。

判定 precedence（自上而下；比较一律严格 >，等于门限 = PASS，与 XCTest
XCTAssertLessThan 语义一致）：

  1. dirtyFrac > 1/3       → WARN-CONTAMINATED（可重试）
  2. spread > 0.25         → WARN-NOISY（可重试）
  3. median > gateLimit    → FAIL-REGRESSION（永不重试 — R1）
  4. 其余                  → PASS
  无 [perf-sample:] 样本证据 → WARN-UNATTRIBUTED

median/spread/dirtyFrac 由样本行**重算**（权威）；主行 medianMS/spreadRatio/
dirtyFrac/hint 字段仅作展示。R6：判定运行统计量恒为 harness 重算的样本
median（verdict_for_run 读 run.median_ms()），不随 schema 版本变化。
gateLimit = gate_stat_ms(entry, schema_version) × toleranceMultiplier，
门禁限值来源版本感知（Task 3-Py）：schema v1→averageMS，v2→medianMS（C2）
——版本感知只约束门禁限值来源，不改变判定统计量。

Python 3 仅 stdlib（C4）；无头可跑（C3）。
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

Verdict = str  # "PASS" | "FAIL-REGRESSION" | "WARN-CONTAMINATED" | "WARN-NOISY" | "WARN-UNATTRIBUTED"

EXIT_CODES = {"PASS": 0, "FAIL-REGRESSION": 1,
              "WARN-CONTAMINATED": 2, "WARN-NOISY": 2, "WARN-UNATTRIBUTED": 2}

_MAIN_RE = re.compile(r"^\[perf:(?P<label>[^\]\s]+)\]\s*(?P<body>.*)$")
_SAMPLE_RE = re.compile(r"^\[perf-sample:(?P<label>[^\]\s]+)\]\s*(?P<body>.*)$")
_KV_RE = re.compile(r"([A-Za-z_]\w*)=(\S+)")
# [perf:record] / [perf:verdict-hint] 是保留前缀，永不作为主行解析
_RESERVED_MAIN_LABELS = frozenset({"record", "verdict-hint"})
_RETRYABLE = frozenset({"WARN-CONTAMINATED", "WARN-NOISY"})
# 多 run 取最差的严重度排序（FAIL > WARN > PASS）；退出码映射见 replay()
_SEVERITY = {"PASS": 0, "WARN-CONTAMINATED": 1, "WARN-NOISY": 1,
             "WARN-UNATTRIBUTED": 1, "FAIL-REGRESSION": 2}


@dataclass(frozen=True)
class Sample:
    index: int
    ms: float
    state: str
    t: float = 0.0


@dataclass(frozen=True)
class PerfRun:
    label: str
    average_ms: float
    best_ms: float
    worst_ms: float
    samples: list[Sample]  # 可为空（老格式日志 → UNATTRIBUTED）
    # ③ Minor#5 加固：主行 iterations 字段 → 期望样本数。解析出的样本数
    # 与之不符 = 证据不完整（坏样本行被静默跳过会缩小 dirtyFrac 分母，
    # 可能把 WARN 翻成假 PASS——A1 禁止）→ verdict 走 UNATTRIBUTED。
    # 老格式日志无此字段 → None → 不启用该守护（向后兼容）。
    expected_samples: int | None = None

    def median_ms(self) -> float:
        """样本 ms 的中位数；偶数样本取中间两数平均。空样本 → 0.0。"""
        if not self.samples:
            return 0.0
        vals = sorted(s.ms for s in self.samples)
        n = len(vals)
        mid = n // 2
        if n % 2:
            return vals[mid]
        return (vals[mid - 1] + vals[mid]) / 2.0

    def spread_ratio(self) -> float:
        """(worst − best) / median，全部取自样本行。空样本 → 0.0。"""
        if not self.samples:
            return 0.0
        med = self.median_ms()
        if med <= 0.0:
            return 0.0
        lo = min(s.ms for s in self.samples)
        hi = max(s.ms for s in self.samples)
        return (hi - lo) / med

    def dirty_frac(self) -> float:
        """state==dirty 的样本占比。空样本 → 0.0。"""
        if not self.samples:
            return 0.0
        return sum(1 for s in self.samples if s.state == "dirty") / len(self.samples)


def _parse_kv(body: str) -> dict:
    return dict(_KV_RE.findall(body))


def parse_perf_log(text: str) -> list[PerfRun]:
    """解析 [perf:<label>] 主行 + [perf-sample:<label>] 样本行。

    忽略 [perf-trend:…]、[perf:record]、[perf:verdict-hint] 及其余一切行。
    主行缺 averageMS/bestMS/worstMS → 该行不可解析（跳过）。样本行按契约
    紧跟同 label 主行之后；孤儿样本行（无对应主行）忽略。
    """
    runs: list[PerfRun] = []
    staged: list[Sample] = []
    pending: tuple | None = None  # (label, average_ms, best_ms, worst_ms, expected_samples)

    def flush() -> None:
        nonlocal staged, pending
        if pending is not None:
            runs.append(PerfRun(label=pending[0], average_ms=pending[1],
                                best_ms=pending[2], worst_ms=pending[3],
                                samples=staged,
                                expected_samples=pending[4]))
            staged = []
            pending = None

    for raw in text.splitlines():
        line = raw.strip()
        m = _SAMPLE_RE.match(line)
        if m:
            if pending is not None and m.group("label") == pending[0]:
                kv = _parse_kv(m.group("body"))
                try:
                    ms = float(kv["ms"])
                    state = kv["state"]
                except (KeyError, ValueError):
                    continue
                try:
                    index = int(kv["i"])
                except (KeyError, ValueError):
                    index = len(staged)
                try:
                    t = float(kv.get("t", "0"))
                except ValueError:
                    t = 0.0
                staged.append(Sample(index=index, ms=ms, state=state, t=t))
            continue
        m = _MAIN_RE.match(line)
        if not m:
            continue
        label = m.group("label")
        if label in _RESERVED_MAIN_LABELS:
            continue
        kv = _parse_kv(m.group("body"))
        expected: int | None = None
        try:
            expected = int(kv["iterations"])
        except (KeyError, ValueError):
            pass  # 老格式日志无 iterations → 不启用证据完整性守护
        try:
            fields = (label, float(kv["averageMS"]),
                      float(kv["bestMS"]), float(kv["worstMS"]), expected)
        except (KeyError, ValueError):
            flush()  # 不可解析主行：收束前一个 run，本行跳过
            continue
        flush()
        pending = fields
    flush()
    return runs


def verdict_for_run(run: PerfRun, gate_limit_ms: float, *,
                    spread_limit: float = 0.25,
                    dirty_frac_limit: float = 1.0 / 3.0) -> Verdict:
    """判定表（设计 §5），precedence 自上而下；比较一律严格 >。"""
    if not run.samples:
        return "WARN-UNATTRIBUTED"
    if (run.expected_samples is not None
            and len(run.samples) != run.expected_samples):
        # ③ Minor#5 加固：样本数与主行 iterations 不符 = 证据不完整
        # （坏行被静默跳过会缩小 dirtyFrac 分母，可能把 WARN 翻成假
        # PASS——A1 禁止）。残缺证据 → 诚实的 UNATTRIBUTED，不凑数。
        return "WARN-UNATTRIBUTED"
    if run.dirty_frac() > dirty_frac_limit:
        return "WARN-CONTAMINATED"
    if run.spread_ratio() > spread_limit:
        return "WARN-NOISY"
    if run.median_ms() > gate_limit_ms:
        return "FAIL-REGRESSION"
    return "PASS"


def should_retry(verdict: Verdict, retries_used: int,
                 max_retries: int = 2) -> bool:
    """仅 CONTAMINATED/NOISY 且未达上限 → True。R1：FAIL 永不重试。"""
    if verdict not in _RETRYABLE:
        return False
    return retries_used < max_retries


# ---------------------------------------------------------------------------
# 基线读取（Task 3-Py）：schema 版本感知门禁来源
# ---------------------------------------------------------------------------

class BaselineError(Exception):
    """基线文件缺失/不可读、JSON 坏、schemaVersion 不支持、v2 缺必需字段。"""


_SUPPORTED_SCHEMA_VERSIONS = (1, 2)


def load_baseline(path: str | Path) -> dict:
    """读取 perf 基线文件并返回其 dict；任何不可用情形抛 BaselineError。

    抛错情形：文件缺失/不可读、JSON 坏、顶层非对象、schemaVersion 无法
    int() 强转（"1"/1.0/True 可接受，浮点截断）或不在受支持范围（1..2；
    基线比代码新 → re-record）、v2 但某 perf entry 缺 medianMS（v2 门禁
    统计量是 medianMS，缺它门禁无法计算 → re-record）。medianMS 检查只
    针对 perf entry——带 averageMS 的 dict（v1/v2 perf entry 恒有，record
    行契约）；recordedState/recordingProtocol 等元数据 dict（Task 4
    --record 输出，设计 §6.3）无 averageMS，不参与检查。schemaVersion
    缺失 → 视为 1（C2：旧版本文件不算漂移，否则 v1 门禁当场失效）。
    toleranceMultiplier 等其余字段原样保留，由调用方取用。
    """
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except OSError as exc:
        raise BaselineError(f"cannot read baseline {path}: {exc}") from exc
    except ValueError as exc:  # json.JSONDecodeError ⊂ ValueError
        raise BaselineError(f"baseline {path} is not valid JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise BaselineError(f"baseline {path} must be a JSON object")
    raw_version = data.get("schemaVersion", 1)
    try:
        schema_version = int(raw_version)
    except (TypeError, ValueError):
        raise BaselineError(
            f"baseline {path}: schemaVersion {raw_version!r} is not an "
            f"integer") from None
    if schema_version not in _SUPPORTED_SCHEMA_VERSIONS:
        raise BaselineError(
            f"baseline {path}: schemaVersion {schema_version} unsupported "
            f"(supported: {_SUPPORTED_SCHEMA_VERSIONS}) — re-record the "
            f"baseline (Fixtures/perf-record.flag)")
    if schema_version == 2:
        for key, value in data.items():
            # 只查 perf entry：v1/v2 的 perf entry 恒带 averageMS（record 行
            # 契约）；recordedState/recordingProtocol 等元数据 dict（Task 4
            # --record 输出，设计 §6.3）无 averageMS → 天然跳过。标签无关，
            # 无需已知标签白名单。
            if (isinstance(value, dict) and "averageMS" in value
                    and "medianMS" not in value):
                raise BaselineError(
                    f"baseline {path}: schemaVersion 2 perf entry {key!r} is "
                    f"missing medianMS — re-record the baseline "
                    f"(Fixtures/perf-record.flag)")
    return data


def gate_stat_ms(entry: dict, schema_version: int) -> float:
    """门禁限值统计量（C2）：schema v1 → averageMS；v2 → medianMS。

    R6 辨析：本函数只选**门禁限值来源**；判定用的运行统计量恒为 harness
    从样本行重算的 median（verdict_for_run 读 run.median_ms()），不随版本
    变化。对 v1 基线，比较是「样本 median vs averageMS×tolerance」——有意
    的过渡期混合统计量，由 FAIL-REGRESSION 的净窗口 + spread≤0.25 前提
    保证公平（净且低 spread 时 median≈mean）。
    entry 缺所需统计量 → KeyError；不支持的版本 → ValueError。
    """
    if schema_version == 1:
        return float(entry["averageMS"])
    if schema_version == 2:
        return float(entry["medianMS"])
    raise ValueError(f"unsupported schema version {schema_version} "
                     f"(gate stat defined for v1/v2 only)")


# ---------------------------------------------------------------------------
# --replay CLI（报告格式 Task 4 编排复用；零可解析主行 → exit 3，R3 裁决）
# ---------------------------------------------------------------------------

def _gate_limit_ms(baseline, label: str, schema_version: int):
    """gateLimit = gate_stat_ms(entry, schema_version) × toleranceMultiplier。

    toleranceMultiplier 直接取基线文件的声明值——harness 不承载 Swift 侧
    常量（1.25），也不重复其守卫；若两者漂移由 Swift 门禁暴露。基线缺失/
    该 entry 不可解析/缺版本所需统计量 → None（调用方判 WARN-UNATTRIBUTED）。"""
    if baseline is None:
        return None
    entry = baseline.get(label)
    if not isinstance(entry, dict):
        return None
    try:
        stat = gate_stat_ms(entry, schema_version)
    except (KeyError, TypeError, ValueError):
        return None
    try:
        mult = float(baseline.get("toleranceMultiplier", 1.25))
    except (TypeError, ValueError):
        mult = 1.25
    return stat * mult


def _samples_summary(run: PerfRun) -> str:
    counts = {"clean": 0, "dirty": 0}
    for s in run.samples:
        if s.state in counts:
            counts[s.state] += 1
    parts = [f"{state}×{counts[state]}" for state in ("clean", "dirty")
             if counts[state]]
    return " ".join(parts) if parts else "none"


def replay(log_path: Path, baseline_path: Path | None = None) -> int:
    """解析日志 → 对每个 run 用基线算 gateLimit → 打判定报告 → 返回最差
    退出码（严重度 FAIL > WARN > PASS：含 FAIL → 1，含 WARN → 2，全 PASS → 0）。
    零条可解析主行（模型 XCTSkip / 构建失败）→ exit 3 + 明确消息，与
    「跑了但无法归因」区分（R3 裁决）。"""
    try:
        text = log_path.read_text(encoding="utf-8", errors="replace")
    except OSError as exc:
        print(f"harness error: cannot read {log_path}: {exc}", file=sys.stderr)
        return 3
    runs = parse_perf_log(text)
    if not runs:
        print(f"harness error: no parseable [perf:<label>] main lines in "
              f"{log_path} — perf tests never ran (model XCTSkip / build "
              f"failure)", file=sys.stderr)
        return 3
    if baseline_path is None:
        baseline_path = (Path(__file__).resolve().parents[1]
                         / "Fixtures" / "perf-baseline.json")
    baseline = None
    schema_version = 1
    try:
        baseline = load_baseline(baseline_path)
        schema_version = int(baseline.get("schemaVersion", 1))
    except BaselineError as exc:
        # 基线缺失/不可解析 → 各 run 判 WARN-UNATTRIBUTED（输出格式契约）
        print(f"harness warning: baseline unusable ({exc}) — runs will be "
              f"judged WARN-UNATTRIBUTED", file=sys.stderr)

    verdicts: list[Verdict] = []
    width = max(len(r.label) for r in runs) + 1  # label + ':' 对齐
    print("== HandyBar perf gate (replay) ==")
    for run in runs:
        gate = _gate_limit_ms(baseline, run.label, schema_version)
        if gate is None:
            verdict = "WARN-UNATTRIBUTED"  # 基线缺失/不可解析
            gate_str = "n/a"
        else:
            verdict = verdict_for_run(run, gate)
            gate_str = f"{gate:.1f}ms"
        verdicts.append(verdict)
        if run.samples:
            stats = (f"median={run.median_ms():.1f}ms gate={gate_str} "
                     f"spread={run.spread_ratio():.3f} "
                     f"dirtyFrac={run.dirty_frac():.2f}")
        else:
            stats = (f"average={run.average_ms:.1f}ms gate={gate_str} "
                     f"spread=n/a dirtyFrac=n/a")
        print(f"{run.label + ':':<{width}} {verdict:<17} {stats} "
              f"samples={_samples_summary(run)}")
    worst_severity = max(_SEVERITY[v] for v in verdicts)
    return {0: 0, 1: 2, 2: 1}[worst_severity]


# ---------------------------------------------------------------------------
# 编排层（Task 4）：实跑 / 有界重试 / record 模式 / 证据报告
#
# 设计要点（plan Task 4 / 设计 §6.2 / 集成注记 #1-#6）：
# - 预探测（load1 / memFree% / thermal）只记录进报告、不阻塞（权威净/脏
#   归因来自样本行）——例外：record 模式预探测不净 → 拒录 exit 3（省墙钟，
#   A1）。memFree% 与 Swift 侧同式：(free+inactive)/total，total 取互斥
#   分解 free+active+inactive+wire+compressor（Task 1 PerfMachineProbe）。
# - 重试有界（默认 ≤2 次、间隔默认 30s；仅 CONTAMINATED/NOISY 重试——
#   R1：FAIL 永不重试）；每次重试整跑重放；耗尽 → 保留最后判定 +
#   retry-exhausted 注记（A1：方法学不许说谎凑绿）。
# - runner 无法启动（xcodebuild 缺失 / OSError / 超时；TimeoutExpired ⊂
#   SubprocessError）→ exit 3（R2 harness 错误；review F1——未捕获异常会
#   以 exit 1 收场，那是 FAIL-REGRESSION 的退出码，harness 错误不得伪装
#   成性能回归）。xcodebuild 单跑带宽限超时（_XCODEBUILD_TIMEOUT_S，
#   review F2：宁宽勿紧，误超时本身即假红机制）。
# - ps top-CPU 快照 = 脏判定 best-effort 归因证据（失败不致命）。
# - 多 run 取最差（FAIL > WARN > PASS；UNATTRIBUTED 视 WARN）。
# - 退出码（R2）：0=PASS、1=FAIL-REGRESSION、2=WARN-*、3=harness 错误；
#   argparse 用法错误重映射 64（EX_USAGE）——集成注记 #1：「verdict WARN」
#   （2）与「harness 没被正确调用」（64）必须可区分。
# - 依赖（runner/probe/sleep/ps/sysinfo）全部可注入——单测用 FakeRunner
#   预置日志驱动，无真实子进程（Step 3）。
# ---------------------------------------------------------------------------

XCODEBUILD_CMD = ["xcodebuild", "test",
                  "-project", "HandyBar.xcodeproj",
                  "-scheme", "HandyBar",
                  "-only-testing:HandyBarKitTests/CoreMLPerfTests",
                  "CODE_SIGNING_ALLOWED=NO"]

# xcodebuild 单跑超时（Task 4 review F2）：宽限值——最坏 3 attempt ≈ 90 min
# < GitHub 360-min 默认 job timeout，且 ≥10× 典型 M2 Max build+test 余量。
# 误超时本身即假红机制（地基②要消除的东西），宁宽勿紧。TimeoutExpired ⊂
# SubprocessError → runner 调用点的 except 子句 → exit 3（review F1）。
_XCODEBUILD_TIMEOUT_S = 1800.0

# record 模式要求齐全的两个 gated label（缺任一 → 拒录，宁严勿松 #6）。
RECORD_LABELS = ("perTilePrediction512", "wholeImage512x4")

# argparse 用法错误重映射目标（sysexits.h EX_USAGE）——集成注记 #1。
USAGE_ERROR_EXIT = 64

# 净窗口初值（R2，③校准时复核）：load1 < 2.0 ∧ memFree% > 15 ∧ thermal
# == nominal。cpuBusy 是 Swift 侧逐样本窗口差分（样本行 state 已覆盖），
# 预探测无此量。
_CLEAN_LOAD1_LIMIT = 2.0
_CLEAN_MEMFREE_LIMIT = 15.0

# v2 候选的模型身份字段（与 v1 基线一致；v1 在位时以 v1 继承值为准）。
DEFAULT_MODEL_FILE_NAME = "RealESRGAN_x4plus.mlmodelc"
DEFAULT_FIXTURE = ("512×512 in-code synthetic image (deterministic sine "
                   "pattern, RGBA8; license-clean — no third-party assets)")

_VM_PAGE_SIZE_RE = re.compile(r"page size of (\d+) bytes")
_VM_PAGE_RE = re.compile(
    r"^Pages (free|active|inactive|wired down|stored in compressor):\s*([\d.]+)\.$")
_THERMAL_LEVEL_RE = re.compile(r"Thermal Pressure level:\s*(\w+)",
                               re.IGNORECASE)
_THERMAL_BANDS = ("nominal", "fair", "serious", "critical")

# [perf:record] "<label>": { ...JSON... } —— 按 JSON 解析（集成注记 #4：
# 不得对 0.0 等浮点格式做字符串匹配；dirtyFrac 是 %.2f）。
_RECORD_LINE_RE = re.compile(r'^\[perf:record\]\s+"(?P<label>[^"]+)":\s+(?P<obj>\{.*\})\s*$')


def worst_verdict(verdicts: list[Verdict]) -> Verdict:
    """多 run 取最差（FAIL > WARN > PASS，_SEVERITY）；UNATTRIBUTED 视
    WARN（退出码矩阵，集成注记 #3）。空列表 → ValueError（调用方保证非空：
    零条可解析主行已先行 exit 3）。"""
    if not verdicts:
        raise ValueError("worst_verdict needs at least one verdict")
    return max(verdicts, key=lambda v: _SEVERITY[v])


def is_clean_probe(state: dict) -> bool:
    """预探测是否满足净窗口（R2 初值）：load1 < 2.0 ∧ memFree% > 15 ∧
    thermal == nominal。探测缺项 / thermal unknown → 不净（record 拒录
    宁严勿松，#6）。record 模式的跑中净判定另由样本行 state 覆盖（权威）。"""
    load1 = state.get("load1")
    mem = state.get("memFreePercent")
    return (isinstance(load1, (int, float)) and load1 < _CLEAN_LOAD1_LIMIT
            and isinstance(mem, (int, float)) and mem > _CLEAN_MEMFREE_LIMIT
            and state.get("thermal") == "nominal")


def _format_probe(state: dict) -> str:
    def fmt(value, suffix=""):
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            return f"{value:.1f}{suffix}"
        return "n/a"
    return (f"load1={fmt(state.get('load1'))} "
            f"memFree={fmt(state.get('memFreePercent'), '%')} "
            f"thermal={state.get('thermal', 'unknown')}")


def _parse_mem_free_percent(text: str) -> float | None:
    """vm_stat → memFree% = 100 × (free + inactive) / total——与 Swift 侧
    （Task 1 PerfMachineProbe）同式：total 取互斥分解
    free + active + inactive + wire + compressor；**不**把全部页数字段求和
    （purgeable/speculative 与前三者重叠，全量求和 ≈ 物理内存 153%，会
    压低 memFree 造成假 dirty）。页大小取首行（比率中相消；缺失视为输出
    不可信 → None）。任一字段缺失 / total ≤ 0 → None（best-effort）。"""
    lines = text.splitlines()
    if not lines or not _VM_PAGE_SIZE_RE.search(lines[0]):
        return None
    pages: dict[str, float] = {}
    for line in lines:
        m = _VM_PAGE_RE.match(line.strip())
        if m:
            pages[m.group(1)] = float(m.group(2))
    try:
        total = (pages["free"] + pages["active"] + pages["inactive"]
                 + pages["wired down"] + pages["stored in compressor"])
    except KeyError:
        return None
    if total <= 0:
        return None
    return 100.0 * (pages["free"] + pages["inactive"]) / total


def _parse_thermal_pmset(text: str) -> str:
    """pmset -g therm best-effort → thermal band。"Thermal Pressure level:
    X" → X 小写（限 _THERMAL_BANDS）；"No thermal warning level has been
    recorded"（本机实测形态：无热警告记录 = nominal）→ nominal；其余 /
    命令失败 → unknown（不阻塞，由调用方决定是否拒录）。"""
    m = _THERMAL_LEVEL_RE.search(text)
    if m:
        level = m.group(1).lower()
        return level if level in _THERMAL_BANDS else "unknown"
    if "no thermal warning level" in text.lower():
        return "nominal"
    return "unknown"


def _default_cmd_runner(argv: list[str]) -> str:
    """轻量探测命令执行器（vm_stat / pmset）：stdout 文本；失败抛
    OSError/SubprocessError（由 probe_machine_state 吞掉 → unknown/None）。"""
    proc = subprocess.run(argv, capture_output=True, text=True, timeout=10,
                          check=False)
    if proc.returncode != 0:
        raise OSError(f"command {argv} exited {proc.returncode}")
    return proc.stdout


def probe_machine_state(loadavg_fn=None, cmd_runner=None) -> dict:
    """预探测（轻量，Python 侧）：load1 / memFree% / thermal。

    best-effort、永不抛错（探测失败 → None/"unknown"，不阻塞实跑；
    record 模式预探测不净 → 拒录 exit 3，A1 省墙钟）：
    - load1：os.getloadavg()[0]（可注入）；
    - memFree%：vm_stat 解析，与 Swift 同式（见 _parse_mem_free_percent）；
    - thermal：pmset -g therm best-effort（失败 → unknown，不阻塞）。
    """
    loadavg_fn = loadavg_fn or os.getloadavg
    cmd_runner = cmd_runner or _default_cmd_runner
    state: dict = {"load1": None, "memFreePercent": None, "thermal": "unknown"}
    try:
        state["load1"] = float(loadavg_fn()[0])
    except Exception:  # best-effort：探测失败永不阻塞（缺项 = None = 不净）
        pass
    try:
        state["memFreePercent"] = _parse_mem_free_percent(cmd_runner(["vm_stat"]))
    except Exception:  # noqa: BLE001 — best-effort 探测（vm_stat 失败不阻塞）
        pass
    try:
        state["thermal"] = _parse_thermal_pmset(cmd_runner(["pmset", "-g", "therm"]))
    except Exception:  # noqa: BLE001 — best-effort 探测（pmset 失败不阻塞）
        pass
    return state


def ps_snapshot() -> str | None:
    """best-effort ps top-CPU 快照（脏判定 CONTAMINATED/NOISY 的归因证据）。
    `ps -A -o pid,pcpu,comm -r | head -8`；失败 → None（不致命）。"""
    try:
        proc = subprocess.run("ps -A -o pid,pcpu,comm -r | head -8",
                              shell=True, capture_output=True, text=True,
                              timeout=10)
        if proc.returncode != 0:
            return None
        return proc.stdout.strip() or None
    except (OSError, subprocess.SubprocessError):
        return None


def make_default_runner(log_path: Path, project_dir: Path):
    """默认实跑 runner：subprocess.run xcodebuild（stdout+stderr → 日志
    文件），返回日志文本。xcodebuild 退出码被忽略——日志行才是唯一真源
    （零条可解析主行 → exit 3，消息指明模型缺失/构建失败可能）。
    单测注入 FakeRunner（无真实子进程）。"""
    def runner() -> str:
        with open(log_path, "w", encoding="utf-8", errors="replace") as fh:
            subprocess.run(XCODEBUILD_CMD, stdout=fh, stderr=subprocess.STDOUT,
                           cwd=str(project_dir), check=False,
                           timeout=_XCODEBUILD_TIMEOUT_S)
        return log_path.read_text(encoding="utf-8", errors="replace")
    return runner


def _load_baseline_or_warn(baseline_path: Path, err):
    """基线读取（与 replay 同语义）：缺失/不可解析 → (None, 1) + stderr
    警告（各 run 判 WARN-UNATTRIBUTED——输出格式契约）。"""
    try:
        baseline = load_baseline(baseline_path)
        return baseline, int(baseline.get("schemaVersion", 1))
    except BaselineError as exc:
        print(f"harness warning: baseline unusable ({exc}) — runs will be "
              f"judged WARN-UNATTRIBUTED", file=err)
        return None, 1


def live_gate(runner, *, baseline_path: Path | None = None,
              spread_limit: float = 0.25, max_retries: int = 2,
              retry_delay: float = 30.0, probe=None, sleep=None, ps=None,
              out=None, err=None) -> int:
    """实跑编排（Task 4 Step 1）。

    预探测（只记录进报告，不阻塞——权威净/脏归因来自样本行）→ runner
    （xcodebuild 子进程或注入的 FakeRunner）→ 解析 → 每 run 判定 →
    should_retry 有界重试（仅 CONTAMINATED/NOISY；每次重试整跑重放；
    R1：FAIL 永不重试）→ 证据报告（判定 + 每 run 证据表 median/gate/
    spread/dirtyFrac/样本状态 + 机器状态 + 重试注记含 retry-exhausted +
    ps 快照）。多 run 取最差（FAIL > WARN > PASS）。

    退出码（R2）：0=PASS、1=FAIL-REGRESSION、2=WARN-*（含 UNATTRIBUTED）、
    3=harness 错误（零条可解析主行：模型 XCTSkip / 构建失败；runner 无法
    启动：xcodebuild 缺失/OSError/超时——review F1，绝不允许未捕获异常以
    exit 1 伪装成性能回归）。

    依赖注入（Step 3 单测无真实子进程）：runner: callable() -> str；
    probe: callable() -> state dict；sleep: callable(float)；
    ps: callable() -> str|None；out/err: 文本流。
    """
    out = out if out is not None else sys.stdout
    err = err if err is not None else sys.stderr
    probe = probe or probe_machine_state
    sleep = sleep or time.sleep
    ps = ps or ps_snapshot
    if baseline_path is None:
        baseline_path = (Path(__file__).resolve().parents[1]
                         / "Fixtures" / "perf-baseline.json")

    # 预探测：只记录进报告，不阻塞（plan Step 1.1）
    try:
        pre_state = probe()
    except Exception as exc:  # noqa: BLE001 — best-effort 探测
        pre_state = {"load1": None, "memFreePercent": None, "thermal": "unknown"}
        print(f"[live] warning: pre-probe failed ({exc}) — reported as unknown",
              file=err)
    if not is_clean_probe(pre_state):
        print("[live] note: pre-probe not clean — run proceeds; authoritative "
              "attribution comes from per-sample state (sample lines)",
              file=err)

    baseline, schema_version = _load_baseline_or_warn(baseline_path, err)

    print("== HandyBar perf gate (live run) ==", file=out)
    print(f"pre-probe: {_format_probe(pre_state)}", file=out)

    retries_used = 0
    retry_notes: list[str] = []
    worst: Verdict = "PASS"
    runs: list[PerfRun] = []
    verdicts: list[Verdict] = []
    while True:
        try:
            text = runner()
        except (OSError, subprocess.SubprocessError) as exc:
            # review F1：runner 无法启动（xcodebuild 缺失/不可启动/超时；
            # TimeoutExpired ⊂ SubprocessError）→ harness 错误 exit 3（R2）。
            # 未捕获异常会经 sys.exit(main()) 以 exit 1 收场——那是
            # FAIL-REGRESSION 的退出码，harness 错误绝不允许伪装成性能回归。
            print(f"harness error: xcodebuild could not be launched — "
                  f"{exc}", file=err)
            return 3
        runs = parse_perf_log(text)
        if not runs:
            print("harness error: no parseable [perf:<label>] main lines in "
                  "the xcodebuild log — perf tests never ran (model XCTSkip / "
                  "build failure possible); see the log file", file=err)
            return 3
        verdicts = []
        for run in runs:
            gate = _gate_limit_ms(baseline, run.label, schema_version)
            if gate is None:
                verdicts.append("WARN-UNATTRIBUTED")  # 基线缺失/不可解析
            else:
                verdicts.append(verdict_for_run(run, gate,
                                                spread_limit=spread_limit))
        worst = worst_verdict(verdicts)
        print(f"[live] attempt {retries_used + 1}: {len(runs)} runs, "
              f"worst={worst}", file=err)
        if should_retry(worst, retries_used, max_retries):
            retry_notes.append(
                f"attempt {retries_used + 1}: {worst} → retry "
                f"{retries_used + 1}/{max_retries} (delay {retry_delay:g}s)")
            sleep(retry_delay)
            retries_used += 1
            continue
        break
    if retries_used >= max_retries and worst in _RETRYABLE:
        retry_notes.append(
            f"retry-exhausted: {max_retries} retries used — keeping last "
            f"verdict {worst} (A1: honest presentation, never lie to force "
            f"green)")

    # 每 run 证据表（最终 attempt；集成注记 #2：格式 Task 4 自持，判定表
    # 与退出码语义不变）
    width = max(len(r.label) for r in runs) + 1
    for run, verdict in zip(runs, verdicts):
        gate = _gate_limit_ms(baseline, run.label, schema_version)
        gate_str = "n/a" if gate is None else f"{gate:.1f}ms"
        if run.samples:
            stats = (f"median={run.median_ms():.1f}ms gate={gate_str} "
                     f"spread={run.spread_ratio():.3f} "
                     f"dirtyFrac={run.dirty_frac():.2f}")
        else:
            stats = (f"average={run.average_ms:.1f}ms gate={gate_str} "
                     f"spread=n/a dirtyFrac=n/a")
        print(f"{run.label + ':':<{width}} {verdict:<17} {stats} "
              f"samples={_samples_summary(run)}", file=out)
    print(f"verdict: {worst} (exit {EXIT_CODES[worst]})", file=out)
    if retry_notes:
        print("retry notes:", file=out)
        for note in retry_notes:
            print(f"  {note}", file=out)
    if worst in _RETRYABLE:
        # 脏判定 → best-effort ps 快照（失败不致命）
        try:
            snapshot = ps()
        except Exception:  # noqa: BLE001 — ps 失败不致命
            snapshot = None
        if snapshot:
            print("ps snapshot (top CPU — dirty verdict):", file=out)
            print(snapshot, file=out)
        else:
            print("ps snapshot: unavailable (best-effort)", file=out)
    return EXIT_CODES[worst]


def parse_record_lines(text: str) -> dict[str, dict]:
    """解析 [perf:record] 行（输出格式契约 #4）→ {label: JSON dict}。

    按 JSON 数值/字段名解析——**不**对 0.0 等浮点格式做字符串匹配
    （dirtyFrac 是 %.2f = 0.00；集成注记 #4）。[perf:verdict-hint] 行
    （含 em-dash + 中文）不匹配本正则，天然忽略。JSON 坏行跳过。"""
    records: dict[str, dict] = {}
    for raw in text.splitlines():
        m = _RECORD_LINE_RE.match(raw.strip())
        if not m:
            continue
        try:
            obj = json.loads(m.group("obj"))
        except ValueError:
            continue
        if isinstance(obj, dict):
            records[m.group(1)] = obj
    return records


def _record_entry(record_obj: dict | None, run: PerfRun) -> dict:
    """组装单个 v2 entry（调用方保证 run 样本行齐全且全 clean——严格拒录）。

    原始标量（iterations/averageMS/bestMS/worstMS）优先取 [perf:record]
    行（转录源，%.2f），缺字段回退样本行重算；medianMS/spreadRatio/
    samples/sampleStates 一律由 harness 从样本行重算（权威——与
    verdict_for_run 同一 median 定义，R6；record 行同名展示字段不采信）。"""
    samples = [s.ms for s in run.samples]  # i 升序（解析器保证）
    states = [s.state for s in run.samples]
    record_obj = record_obj or {}

    def num(key: str, fallback: float) -> float:
        try:
            return float(record_obj[key])
        except (KeyError, TypeError, ValueError):
            return fallback

    average = num("averageMS", sum(samples) / len(samples))
    best = num("bestMS", min(samples))
    worst = num("worstMS", max(samples))
    return {
        "iterations": int(num("iterations", len(samples))),
        "averageMS": round(average, 2),
        "bestMS": round(best, 2),
        "worstMS": round(worst, 2),
        "medianMS": round(run.median_ms(), 2),
        "spreadRatio": round(run.spread_ratio(), 3),
        "samples": samples,
        "sampleStates": states,
    }


def _v2_methodology_text(sessions: int) -> str:
    """v2 基线 methodology 文本（如实描述录制方法学——A1：不许说谎）。"""
    return (
        f"Recorded on the owner machine in record mode "
        f"(Fixtures/perf-record.flag) under perf methodology v2, {sessions} "
        f"independent session(s). Clean-window requirement (R1/A1 — never "
        f"lie to force green): the Python pre-probe (load1 < 2.0, memFree% "
        f"> 15, thermal == nominal) plus per-sample Swift-side state probes "
        f"(load1/cpuBusy/thermal/memFree per measurement window, "
        f"state=clean) must ALL be clean; a dirty pre-probe or any dirty "
        f"gated sample rejects the recording (harness exit 3 — re-run on an "
        f"idle machine). XCTest measure with XCTMeasureOptions."
        f"iterationCount=2 — the measured block is invoked iterationCount + "
        f"1 times, recording 3 samples per gated label (matches the v1 "
        f"baseline's iterations: 3 and the CoreMLPerfTests source comment); "
        f"one unmeasured warmup run precedes measurement, so every recorded "
        f"sample is steady-state. medianMS/spreadRatio/samples/sampleStates are "
        f"recomputed by scripts/perf_gate.py from the per-sample lines "
        f"(authoritative — identical definition to the verdict engine, R6); "
        f"averageMS/bestMS/worstMS kept for trends. Gate: the harness judges "
        f"a run's recomputed sample median against medianMS × "
        f"toleranceMultiplier (v2 median-based gate; v1 baselines gate on "
        f"averageMS — C2; the XCTest in-test assertion stays average-based, "
        f"R3). Sessions are independent candidates for the owner to "
        f"pick/merge during transcription. The baseline is bound to this "
        f"hardware; CI runs the perf class warn-only (runner hardware "
        f"differs)."
    )


def assemble_v2_candidate(records: dict[str, dict], runs: list[PerfRun],
                          probe_state: dict, *, sessions: int, machine: str,
                          macos: str, v1_baseline: dict) -> dict:
    """组装 v2 基线候选（plan Task 4 Step 2 / 设计 §6.3）。

    调用方保证 RECORD_LABELS 每个 label 都有样本行且全 clean（严格拒录，
    #6）。toleranceMultiplier/modelFileName/fixture 从 v1 基线继承（plan：
    「从 v1 基线继承」）；recordedState.probes="swift+py"：净/脏由 Swift
    侧样本探测与 Python 侧预探测共同判定。entry 统计量来源见
    _record_entry（median/spread 由 harness 从样本行重算，权威）。"""
    run_by_label = {r.label: r for r in runs}  # 每 run 每 label 一次测量
    candidate: dict = {
        "schemaVersion": 2,
        "methodologyVersion": 2,
        "recordedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "machine": machine,
        "macOS": macos,
        "computeUnits": "cpuAndGPU",
        "modelID": "x4plus",
        "modelFileName": str(v1_baseline.get("modelFileName",
                                             DEFAULT_MODEL_FILE_NAME)),
        "fixture": str(v1_baseline.get("fixture", DEFAULT_FIXTURE)),
        "toleranceMultiplier": v1_baseline.get("toleranceMultiplier", 1.25),
        "recordedState": {
            "load1": probe_state.get("load1"),
            "memFreePercent": probe_state.get("memFreePercent"),
            "thermal": probe_state.get("thermal", "unknown"),
            "probes": "swift+py",
        },
        "recordingProtocol": {
            "sessions": sessions,
            "measureIterations": 2,
            "warmup": 1,
            "cleanWindowRequired": True,
        },
        "methodology": _v2_methodology_text(sessions),
    }
    for label in RECORD_LABELS:
        candidate[label] = _record_entry(records.get(label), run_by_label[label])
    return candidate


def _default_sysinfo():
    """(machine, macOS)：sysctl -n hw.model / sw_vers -productVersion。
    best-effort：失败 → "unknown"（候选仍结构完整，③转录前人工复核）。"""
    def run(argv: list[str]) -> str:
        try:
            proc = subprocess.run(argv, capture_output=True, text=True,
                                  timeout=10, check=False)
            return proc.stdout.strip() if proc.returncode == 0 else "unknown"
        except (OSError, subprocess.SubprocessError):
            return "unknown"
    return run(["sysctl", "-n", "hw.model"]) or "unknown", \
        run(["sw_vers", "-productVersion"]) or "unknown"


def record_mode(runner, *, baseline_path: Path, sessions: int = 1,
                record_out: Path | None = None, repo_root: Path | None = None,
                flag_path: Path | None = None, probe=None, sysinfo=None,
                out=None, err=None) -> int:
    """record 模式（Task 4 Step 2；R1/A1——③是一次性动作，宁严勿松 #6）。

    流程：逐 session 预探测净（不净 → 跑前拒录 exit 3，省墙钟）→ touch
    Fixtures/perf-record.flag → runner 实跑 → 解析 [perf:record] 行 +
    样本行 → 全部 gated 样本 state=clean（中途变脏 → 拒录 exit 3，建议
    重跑）→ 组装 v2 候选。候选 JSON 只打 stdout（进度全走 stderr——
    重定向即得纯 JSON）；record_out=DIR → N 个 session-<i>.json。收尾
    rm -f record flag（finally——拒录/异常路径也必删，否则后续 gated 跑
    会误入 record 模式）。record 模式无重试：脏 → 拒，不凑数（A1）。

    退出码：0=录制成功；3=harness 拒录/错误（预探测不净 / 样本脏或证据
    缺失 / 零条可解析主行 / 基线不可用 / runner 无法启动——review F1）；
    64=用法错误（sessions < 1；sessions > 1 缺 --record-out——review F4：
    N 个候选串联进 stdout 不再是单一可解析文档）。
    """
    out = out if out is not None else sys.stdout
    err = err if err is not None else sys.stderr
    probe = probe or probe_machine_state
    sysinfo = sysinfo or _default_sysinfo
    if sessions < 1:
        print(f"[record] usage error: sessions must be ≥ 1 (got {sessions})",
              file=err)
        return USAGE_ERROR_EXIT
    if sessions > 1 and record_out is None:
        # review F4：N>1 无 --record-out 会把 N 个候选 JSON 串联打到 stdout
        # ——不再是单一可解析文档，「重定向即得纯 JSON」静默失效 → 用法
        # 错误 64（集成注记 #1 的用法错误类）。
        print(f"[record] usage error: --sessions {sessions} (>1) requires "
              f"--record-out DIR — N candidates would concatenate into an "
              f"unparseable single stdout document", file=err)
        return USAGE_ERROR_EXIT
    if repo_root is None:
        repo_root = Path(__file__).resolve().parents[1]
    if flag_path is None:
        flag_path = repo_root / "Fixtures" / "perf-record.flag"

    # v1 基线继承（toleranceMultiplier/modelFileName/fixture）——不可用 → 拒录
    try:
        v1_baseline = load_baseline(baseline_path)
    except BaselineError as exc:
        print(f"[record] rejected: baseline unusable ({exc}) — record mode "
              f"inherits toleranceMultiplier/modelFileName/fixture from the "
              f"v1 baseline", file=err)
        return 3

    machine, macos = sysinfo()

    try:
        for i in range(sessions):
            # 每 session 独立预探测 + 独立净门禁（#6）：任一 session 预探测
            # 不净 → 该 session 跑前拒录 exit 3（省墙钟）；不存在「整场一次
            # 门禁」——session i 的 recordedState 就是它自己的预探测快照
            try:
                pre_state = probe()
            except Exception as exc:  # noqa: BLE001 — best-effort 探测
                pre_state = {"load1": None, "memFreePercent": None,
                             "thermal": "unknown"}
                print(f"[record] warning: pre-probe failed ({exc})", file=err)
            if not is_clean_probe(pre_state):
                print(f"[record] rejected (session {i}): pre-probe not clean "
                      f"({_format_probe(pre_state)}) — refusing to run "
                      f"(A1, saves wall-clock); re-run when the machine is "
                      f"idle", file=err)
                return 3
            print(f"[record] session {i}/{sessions}: pre-probe clean "
                  f"({_format_probe(pre_state)})", file=err)
            flag_path.parent.mkdir(parents=True, exist_ok=True)
            flag_path.touch()
            try:
                text = runner()
            except (OSError, subprocess.SubprocessError) as exc:
                # review F1：同 live_gate——runner 无法启动 → exit 3。此 wrap
                # 在外层 try/finally 内：return 3 仍触发 finally 删 flag
                # （否则残留 flag 会让后续 gated 跑误入 record 模式）。
                print(f"harness error: xcodebuild could not be launched — "
                      f"{exc}", file=err)
                return 3
            runs = parse_perf_log(text)
            records = parse_record_lines(text)
            if not runs:
                print("[record] rejected: no parseable [perf:<label>] main "
                      "lines — perf tests never ran (model XCTSkip / build "
                      "failure possible)", file=err)
                return 3
            # 严格净判定：每个 gated label 样本行齐全且全 clean（#6 中途脏拒录）
            run_by_label = {r.label: r for r in runs}
            problems: list[str] = []
            for label in RECORD_LABELS:
                run = run_by_label.get(label)
                if run is None or not run.samples:
                    problems.append(f"{label}: sample evidence missing")
                elif any(s.state != "clean" for s in run.samples):
                    n_dirty = sum(1 for s in run.samples if s.state == "dirty")
                    problems.append(
                        f"{label}: {n_dirty}/{len(run.samples)} samples dirty")
            if problems:
                print(f"[record] rejected (session {i}): {'; '.join(problems)}"
                      f" — mid-run contamination or missing evidence; re-run "
                      f"the recording on a clean window (A1: err strict)",
                      file=err)
                return 3
            candidate = assemble_v2_candidate(
                records, runs, pre_state, sessions=sessions, machine=machine,
                macos=macos, v1_baseline=v1_baseline)
            payload = json.dumps(candidate, indent=2, ensure_ascii=False)
            if record_out is not None:
                record_out.mkdir(parents=True, exist_ok=True)
                dest = record_out / f"session-{i}.json"
                dest.write_text(payload + "\n", encoding="utf-8")
                print(f"[record] session {i}: candidate written → {dest}",
                      file=err)
            else:
                print(payload, file=out)
            print(f"[record] session {i}: done ({len(runs)} runs, all gated "
                  f"samples clean)", file=err)
        return 0
    finally:
        # rm -f 语义：一切退出路径（成功/拒录/异常）都删 flag
        try:
            flag_path.unlink(missing_ok=True)
        except OSError:
            pass


def main(argv: list | None = None, *, runner=None, probe=None, sleep=None,
         ps=None, sysinfo=None) -> int:
    """CLI（Task 4 接口）：
    `[--replay LOG | 默认实跑] [--record] [--record-out DIR] [--sessions N]
    [--max-retries N] [--retry-delay S] [--spread-limit F] [--baseline PATH]
    [--log PATH]`。

    退出码（R2）：0=PASS、1=FAIL-REGRESSION、2=WARN-*、3=harness 错误。
    集成注记 #1：argparse 用法错误默认 exit 2 与 verdict WARN 撞车——此
    处捕获 SystemExit 把用法错误重映射 64（EX_USAGE），「verdict WARN」
    （2）与「harness 没被正确调用」（64）可区分。

    runner/probe/sleep/ps/sysinfo 为可注入依赖（单测注入 FakeRunner 等，
    无真实子进程）；CLI 常规调用一律 None（走真实实现）。"""
    parser = argparse.ArgumentParser(
        description="HandyBar perf 归因 harness：实跑 + 判定 + 有界重试 + "
                    "record 模式（默认实跑；--replay 重放存盘日志）。")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--replay", metavar="LOGFILE",
                      help="重放存盘的 perf 日志并给出归因判定报告")
    mode.add_argument("--record", action="store_true",
                      help="record 模式：组装 v2 基线候选（净窗口 required，"
                           "严格拒录；进度走 stderr，候选 JSON 走 stdout）")
    parser.add_argument("--record-out", metavar="DIR", default=None,
                        help="record 模式：N 个 session-<i>.json 候选写入 DIR"
                             "（缺省 = 候选 JSON 打 stdout）")
    parser.add_argument("--sessions", type=int, default=1,
                        help="record session 数（默认 1）")
    parser.add_argument("--max-retries", type=int, default=2,
                        help="实跑重试上限（默认 2；仅 CONTAMINATED/NOISY "
                             "重试，R1：FAIL 永不重试）")
    parser.add_argument("--retry-delay", type=float, default=30.0,
                        help="重试间隔秒数（默认 30）")
    parser.add_argument("--spread-limit", type=float, default=0.25,
                        help="spread 门限（默认 0.25，R2 初值）")
    parser.add_argument("--baseline", metavar="PATH", default=None,
                        help="基线文件（默认 Fixtures/perf-baseline.json）")
    parser.add_argument("--log", metavar="PATH", default=None,
                        help="实跑 xcodebuild 日志文件（默认 tempfile）")
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        if exc.code == 2:
            print("harness usage error — see --help (exit 64 ≠ verdict WARN "
                  "exit 2, 集成注记 #1)", file=sys.stderr)
            return USAGE_ERROR_EXIT
        raise  # --help（0）等原样传递
    repo_root = Path(__file__).resolve().parents[1]
    if args.record_out is not None and not args.record:
        print("harness usage error: --record-out requires --record",
              file=sys.stderr)
        return USAGE_ERROR_EXIT
    if args.record and args.sessions < 1:
        print(f"harness usage error: --sessions must be ≥ 1 (got "
              f"{args.sessions})", file=sys.stderr)
        return USAGE_ERROR_EXIT
    if args.record and args.sessions > 1 and args.record_out is None:
        # review F4：N 个候选串联进 stdout 不再是单一可解析文档 → 用法错误
        print(f"harness usage error: --sessions {args.sessions} (>1) "
              f"requires --record-out DIR", file=sys.stderr)
        return USAGE_ERROR_EXIT
    baseline_path = (Path(args.baseline) if args.baseline
                     else repo_root / "Fixtures" / "perf-baseline.json")
    if runner is None and (args.record or args.replay is None):
        # 实跑 / record：默认 runner = xcodebuild 子进程 → 日志文件（证据留存）
        if args.log:
            log_path = Path(args.log)
        else:
            fd, tmp = tempfile.mkstemp(prefix="perf_gate_", suffix=".log")
            os.close(fd)
            log_path = Path(tmp)
        mode_tag = "record" if args.record else "live"
        print(f"[{mode_tag}] xcodebuild log: {log_path}", file=sys.stderr)
        runner = make_default_runner(log_path, repo_root)
    if args.record:
        return record_mode(runner, baseline_path=baseline_path,
                           sessions=args.sessions,
                           record_out=(Path(args.record_out)
                                       if args.record_out else None),
                           repo_root=repo_root, probe=probe, sysinfo=sysinfo)
    if args.replay is not None:
        return replay(Path(args.replay),
                      baseline_path=(Path(args.baseline)
                                     if args.baseline else None))
    return live_gate(runner, baseline_path=baseline_path,
                     spread_limit=args.spread_limit,
                     max_retries=args.max_retries,
                     retry_delay=args.retry_delay,
                     probe=probe, sleep=sleep, ps=ps)


if __name__ == "__main__":
    sys.exit(main())
