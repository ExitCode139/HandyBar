#!/usr/bin/env python3
"""HandyBar perf 归因 harness — 纯核心（地基② Task 2）。

解析 [perf:<label>] 主行与 [perf-sample:<label>] 样本行（输出格式契约与
Swift 测试侧共享，两侧不得漂移），实现判定表（设计 §5）、重试策略（R1：
FAIL 永不重试）与 --replay CLI。编排跑批（重试循环、xcresult 捕获、flag
处理）归 Task 4，本模块只含纯函数 + 重放入口。

判定 precedence（自上而下；比较一律严格 >，等于门限 = PASS，与 XCTest
XCTAssertLessThan 语义一致）：

  1. dirtyFrac > 1/3       → WARN-CONTAMINATED（可重试）
  2. spread > 0.25         → WARN-NOISY（可重试）
  3. median > gateLimit    → FAIL-REGRESSION（永不重试 — R1）
  4. 其余                  → PASS
  无 [perf-sample:] 样本证据 → WARN-UNATTRIBUTED

median/spread/dirtyFrac 由样本行**重算**（权威）；主行 medianMS/spreadRatio/
dirtyFrac/hint 字段仅作展示。gateLimit = gate_stat_ms(entry, schema_version)
× toleranceMultiplier，门禁来源版本感知（Task 3-Py）：schema v1→averageMS，
v2→medianMS（C2）。R6：判定运行统计量恒为 harness 重算的样本 median
（verdict_for_run），不随 schema 版本变化——版本感知只约束门禁限值来源。

Python 3 仅 stdlib（C4）；无头可跑（C3）。
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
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
    pending: tuple | None = None  # (label, average_ms, best_ms, worst_ms)

    def flush() -> None:
        nonlocal staged, pending
        if pending is not None:
            runs.append(PerfRun(label=pending[0], average_ms=pending[1],
                                best_ms=pending[2], worst_ms=pending[3],
                                samples=staged))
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
        try:
            fields = (label, float(kv["averageMS"]),
                      float(kv["bestMS"]), float(kv["worstMS"]))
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


def main(argv: list | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="HandyBar perf 归因 harness（纯核心；编排跑批归 Task 4）。")
    parser.add_argument("--replay", metavar="LOGFILE", required=True,
                        help="重放存盘的 perf 日志并给出归因判定报告")
    args = parser.parse_args(argv)
    return replay(Path(args.replay))


if __name__ == "__main__":
    sys.exit(main())
