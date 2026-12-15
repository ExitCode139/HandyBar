#!/usr/bin/env python3
"""Unit tests for scripts/perf_gate.py — perf 归因 harness 纯核心 + 编排层。

地基② Task 2：解析器（[perf:<label>] 主行 + [perf-sample:<label>] 样本行，
输出格式契约与 Swift 测试侧共享）、判定引擎（判定表 §5，严格 > 比较）、
重试策略（R1：FAIL 永不重试）、median/spread/dirtyFrac 重算。
Task 3-Py：基线 schema v2 读取（load_baseline）+ 版本感知门禁来源
（gate_stat_ms：v1→averageMS，v2→medianMS）。
Task 4：编排层——实跑（预探测/子进程 runner/有界重试/ps 快照/证据报告）、
record 模式（严格拒录 + v2 候选组装）、退出码矩阵（集成注记 #1/#3）、
FakeRunner 注入驱动（无真实子进程；集成注记 #4：record 行按 JSON 数值
解析，不做浮点格式字符串匹配）。

纯 stdlib unittest，无模型、无子进程，CI 可跑。
Run with: python3 -m unittest discover -s Tests/Scripts
"""
import contextlib
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"
sys.path.insert(0, str(SCRIPTS))

import perf_gate  # noqa: E402

# 输出格式契约样例行（与 Task 1 Swift 侧逐字一致，不得漂移）
MAIN_LINE = ("[perf:perTilePrediction512] iterations=3 averageMS=1072.4 "
             "bestMS=1050.1 worstMS=1098.2 medianMS=1072.4 "
             "spreadRatio=0.045 dirtyFrac=0.00 hint=none")
SAMPLE_LINE = ("[perf-sample:perTilePrediction512] i=0 t=1765790400.5 "
               "ms=1072.4 state=clean load1=0.85 cpuBusy=3.2 "
               "thermal=nominal memFree=42.1")


def make_run(label, sample_specs, expected=None):
    """sample_specs: list of (ms, state) → PerfRun with staged samples."""
    return perf_gate.PerfRun(
        label=label, average_ms=0.0, best_ms=0.0, worst_ms=0.0,
        samples=[perf_gate.Sample(index=i, ms=ms, state=state)
                 for i, (ms, state) in enumerate(sample_specs)],
        expected_samples=expected)


class ParseTests(unittest.TestCase):

    def test_parse_main_line_full(self):
        runs = perf_gate.parse_perf_log(MAIN_LINE)
        self.assertEqual(len(runs), 1)
        run = runs[0]
        self.assertEqual(run.label, "perTilePrediction512")
        self.assertAlmostEqual(run.average_ms, 1072.4)
        self.assertAlmostEqual(run.best_ms, 1050.1)
        self.assertAlmostEqual(run.worst_ms, 1098.2)
        self.assertEqual(run.samples, [])  # 无样本行 → 空列表（老格式）

    def test_parse_sample_lines(self):
        text = "\n".join([
            MAIN_LINE,
            "[perf-sample:perTilePrediction512] i=0 t=1765790400.5 ms=1050.1 "
            "state=clean load1=0.8 cpuBusy=3.0 thermal=nominal memFree=40.0",
            "[perf-sample:perTilePrediction512] i=1 t=1765790401.6 ms=1072.4 "
            "state=clean load1=0.9 cpuBusy=4.0 thermal=nominal memFree=40.0",
            "[perf-sample:perTilePrediction512] i=2 t=1765790402.7 ms=1098.2 "
            "state=dirty load1=2.5 cpuBusy=30.0 thermal=fair memFree=10.0",
        ])
        runs = perf_gate.parse_perf_log(text)
        self.assertEqual(len(runs), 1)
        run = runs[0]
        self.assertEqual([s.index for s in run.samples], [0, 1, 2])
        self.assertEqual([s.ms for s in run.samples], [1050.1, 1072.4, 1098.2])
        self.assertEqual([s.state for s in run.samples],
                         ["clean", "clean", "dirty"])
        self.assertAlmostEqual(run.samples[0].t, 1765790400.5)
        # 样本行为权威：重算统计量，不受主行展示字段影响
        self.assertAlmostEqual(run.dirty_frac(), 1.0 / 3.0)
        self.assertAlmostEqual(run.spread_ratio(),
                               (1098.2 - 1050.1) / 1072.4)
        self.assertAlmostEqual(run.median_ms(), 1072.4)

    def test_parse_ignores_trend_record_hint_lines(self):
        text = "\n".join([
            SAMPLE_LINE,  # 孤儿样本行（此前无主行）→ 忽略
            MAIN_LINE,
            "[perf-trend:perTilePrediction512] delta=+2.1% window=7d",
            '[perf:record] "perTilePrediction512": { "iterations": 3, '
            '"averageMS": 1072.42 }',
            "[perf:verdict-hint] perTilePrediction512: dirtyFrac=0.00 "
            "spreadRatio=0.045 hint=none — 裸跑判定仅供参考，"
            "请运行 scripts/perf_gate.py 归因",
            "random build noise line",
        ])
        runs = perf_gate.parse_perf_log(text)
        self.assertEqual(len(runs), 1)
        self.assertEqual(runs[0].label, "perTilePrediction512")
        self.assertEqual(runs[0].samples, [])

    def test_parse_unparseable_main_line_skipped(self):
        # 主行缺 averageMS/bestMS/worstMS → 不可解析（跳过），其余行照常
        text = "\n".join([
            "[perf:brokenLabel] iterations=3 hint=none",
            MAIN_LINE,
            SAMPLE_LINE,
        ])
        runs = perf_gate.parse_perf_log(text)
        self.assertEqual(len(runs), 1)
        self.assertEqual(runs[0].label, "perTilePrediction512")
        self.assertEqual(len(runs[0].samples), 1)

    def test_parse_multiple_runs_same_label(self):
        # 同一 label 两次测量（重试场景）：样本行各自跟随其主行
        text = "\n".join([
            MAIN_LINE,
            "[perf-sample:perTilePrediction512] i=0 t=1.0 ms=1000.0 state=clean",
            "[perf-sample:perTilePrediction512] i=1 t=2.0 ms=1001.0 state=clean",
            MAIN_LINE,
            "[perf-sample:perTilePrediction512] i=0 t=3.0 ms=2000.0 state=dirty",
            "[perf-sample:perTilePrediction512] i=1 t=4.0 ms=2002.0 state=dirty",
        ])
        runs = perf_gate.parse_perf_log(text)
        self.assertEqual(len(runs), 2)
        self.assertEqual([len(r.samples) for r in runs], [2, 2])
        self.assertEqual([s.ms for s in runs[0].samples], [1000.0, 1001.0])
        self.assertEqual([s.ms for s in runs[1].samples], [2000.0, 2002.0])


class VerdictTests(unittest.TestCase):

    def test_verdict_contaminated_beats_low_spread(self):
        # 1686 争用事故签名：2/3 脏 ∧ spread≈0.012 → CONTAMINATED（precedence
        # 压过 FAIL——中位数 1686 虽超 gate 1340.5，但脏样本判争用，不判回归）
        run = make_run("perTilePrediction512",
                       [(1676.0, "dirty"), (1686.0, "clean"), (1696.2, "dirty")])
        self.assertAlmostEqual(run.spread_ratio(), 20.2 / 1686.0, places=3)
        self.assertEqual(perf_gate.verdict_for_run(run, 1340.5),
                         "WARN-CONTAMINATED")

    def test_verdict_noisy_clean_high_spread(self):
        # 878↔1913 振荡事故签名：全净 ∧ spread≈0.84 → NOISY
        run = make_run("perTilePrediction512",
                       [(878.0, "clean"), (1913.0, "clean"), (1236.0, "clean")])
        self.assertAlmostEqual(run.spread_ratio(), 1035.0 / 1236.0, places=3)
        self.assertEqual(perf_gate.verdict_for_run(run, 1340.5), "WARN-NOISY")

    def test_verdict_fail_regression_clean_low_spread_over_gate(self):
        # whole-image 稳定 +45% 真漂移签名：[11850,11860,11840] 全净 ∧
        # 低 spread ∧ gateLimit=10249.9（8199.89×1.25）→ FAIL-REGRESSION
        run = make_run("wholeImage512x4",
                       [(11850.0, "clean"), (11860.0, "clean"), (11840.0, "clean")])
        self.assertEqual(perf_gate.verdict_for_run(run, 10249.9),
                         "FAIL-REGRESSION")

    def test_verdict_pass(self):
        run = make_run("perTilePrediction512",
                       [(1050.1, "clean"), (1072.4, "clean"), (1098.2, "clean")])
        self.assertEqual(perf_gate.verdict_for_run(run, 1340.5), "PASS")

    def test_verdict_boundaries(self):
        # dirtyFrac 恰 = 1/3 → 不判脏（严格 >）
        run = make_run("perTilePrediction512",
                       [(1000.0, "clean"), (1000.0, "clean"), (1000.0, "dirty")])
        self.assertAlmostEqual(run.dirty_frac(), 1.0 / 3.0)
        self.assertEqual(perf_gate.verdict_for_run(run, 2000.0), "PASS")
        # spread 恰 = 0.25 → 不判噪（严格 >）
        run = make_run("perTilePrediction512",
                       [(900.0, "clean"), (1000.0, "clean"), (1150.0, "clean")])
        self.assertAlmostEqual(run.spread_ratio(), 0.25)
        self.assertEqual(perf_gate.verdict_for_run(run, 2000.0), "PASS")
        # 统计量恰 = gateLimit → PASS（严格 >，与 XCTest XCTAssertLessThan 一致）
        run = make_run("perTilePrediction512",
                       [(1000.0, "clean"), (1000.0, "clean"), (1000.0, "clean")])
        self.assertEqual(perf_gate.verdict_for_run(run, 1000.0), "PASS")

    def test_verdict_unattributed_no_samples(self):
        # 老格式日志：主行可解析、零样本行 → WARN-UNATTRIBUTED
        run = perf_gate.parse_perf_log(MAIN_LINE)[0]
        self.assertEqual(perf_gate.verdict_for_run(run, 1340.5),
                         "WARN-UNATTRIBUTED")

    def test_verdict_evidence_incomplete_unattributed(self):
        # ③ Minor#5 加固：期望 3 样本（主行 iterations=3）但只解析出 2 条
        # （坏行被静默跳过）→ dirtyFrac 分母缩小可能把 WARN 翻成假 PASS
        # → 证据不完整，诚实 UNATTRIBUTED（A1：不拿残缺证据凑绿）
        run = make_run("perTilePrediction512",
                       [(1000.0, "clean"), (1000.0, "clean")], expected=3)
        self.assertEqual(perf_gate.verdict_for_run(run, 2000.0),
                         "WARN-UNATTRIBUTED")

    def test_verdict_evidence_incomplete_beats_contaminated(self):
        # 部分证据 + 已解析样本含脏 → 仍 UNATTRIBUTED（守护先于 dirty_frac：
        # 残缺证据下脏比例本身不可信，不做半截归因）
        run = make_run("perTilePrediction512",
                       [(1000.0, "dirty"), (1000.0, "clean")], expected=3)
        self.assertEqual(perf_gate.verdict_for_run(run, 2000.0),
                         "WARN-UNATTRIBUTED")

    def test_verdict_evidence_complete_normal(self):
        # expected 3 = 解析 3 → 守护不触发，常规判定（PASS）
        run = make_run("perTilePrediction512",
                       [(1000.0, "clean"), (1000.0, "clean"), (1000.0, "clean")],
                       expected=3)
        self.assertEqual(perf_gate.verdict_for_run(run, 2000.0), "PASS")

    def test_verdict_legacy_no_expected_field(self):
        # 老日志（无 iterations 字段 → expected=None）→ 守护不启用，旧行为
        run = make_run("perTilePrediction512",
                       [(1000.0, "clean"), (1000.0, "clean")])
        self.assertEqual(perf_gate.verdict_for_run(run, 2000.0), "PASS")

    def test_parse_extracts_expected_samples(self):
        # ③ Minor#5 加固：主行 iterations=3 → expected_samples=3
        run = perf_gate.parse_perf_log(MAIN_LINE)[0]
        self.assertEqual(run.expected_samples, 3)

    def test_parse_old_format_no_iterations(self):
        # 老格式主行（无 iterations 字段）→ expected_samples=None →
        # 证据完整性守护不启用（向后兼容 --replay 老日志）
        old = ("[perf:perTilePrediction512] averageMS=1072.4 "
               "bestMS=1050.1 worstMS=1098.2")
        run = perf_gate.parse_perf_log(old)[0]
        self.assertIsNone(run.expected_samples)


class RetryPolicyTests(unittest.TestCase):

    def test_retry_policy(self):
        # CONTAMINATED/NOISY 可重试，未达上限 → True
        self.assertTrue(perf_gate.should_retry("WARN-CONTAMINATED", 0))
        self.assertTrue(perf_gate.should_retry("WARN-CONTAMINATED", 1))
        self.assertTrue(perf_gate.should_retry("WARN-NOISY", 1))
        # 达上限 → stop
        self.assertFalse(perf_gate.should_retry("WARN-CONTAMINATED", 2))
        self.assertFalse(perf_gate.should_retry("WARN-NOISY", 2))
        # R1：FAIL 永不重试
        self.assertFalse(perf_gate.should_retry("FAIL-REGRESSION", 0))
        self.assertFalse(perf_gate.should_retry("FAIL-REGRESSION", 1))
        # PASS / UNATTRIBUTED 不重试
        self.assertFalse(perf_gate.should_retry("PASS", 0))
        self.assertFalse(perf_gate.should_retry("WARN-UNATTRIBUTED", 0))
        # 自定义上限
        self.assertFalse(perf_gate.should_retry("WARN-NOISY", 0, max_retries=0))
        self.assertTrue(perf_gate.should_retry("WARN-NOISY", 0, max_retries=1))


class MathTests(unittest.TestCase):

    def test_spread_and_median_computation(self):
        # 奇数样本 → 中位取中间值；spread = (worst-best)/median
        run = make_run("x", [(300.0, "clean"), (100.0, "clean"), (200.0, "clean")])
        self.assertAlmostEqual(run.median_ms(), 200.0)
        self.assertAlmostEqual(run.spread_ratio(), (300.0 - 100.0) / 200.0)
        # 偶数样本 → 中间两数平均
        run = make_run("x", [(100.0, "clean"), (200.0, "clean"),
                             (300.0, "clean"), (400.0, "clean")])
        self.assertAlmostEqual(run.median_ms(), 250.0)
        self.assertAlmostEqual(run.spread_ratio(), (400.0 - 100.0) / 250.0)
        self.assertAlmostEqual(run.dirty_frac(), 0.0)
        # dirty_frac = 脏样本数 / 总数
        run = make_run("x", [(100.0, "dirty"), (200.0, "clean")])
        self.assertAlmostEqual(run.dirty_frac(), 0.5)
        # 空样本 → 安全零值（判定走 UNATTRIBUTED 分支）
        run = make_run("x", [])
        self.assertAlmostEqual(run.median_ms(), 0.0)
        self.assertAlmostEqual(run.spread_ratio(), 0.0)
        self.assertAlmostEqual(run.dirty_frac(), 0.0)


class BaselineReaderTests(unittest.TestCase):
    """Task 3-Py：基线 schema v2 读取 + 版本感知 gate_stat_ms。

    v2 基线一律在测试内合成（临时目录），真实 v1 文件
    Fixtures/perf-baseline.json 只读、永不修改。R6：版本感知只约束
    门禁限值来源（gate_stat_ms）；判定运行统计量恒为 harness 重算的
    样本 median（verdict_for_run），不随版本变化。
    """

    def _write_baseline(self, data: dict) -> Path:
        """把 dict 写入临时目录的 perf-baseline.json，返回路径。"""
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        path = Path(tmp.name) / "perf-baseline.json"
        path.write_text(json.dumps(data), encoding="utf-8")
        return path

    def test_load_baseline_v1_ok(self):
        # v1：mean 统计量；schemaVersion 缺失也视为 1（C2：旧文件不算漂移）
        v1 = {
            "schemaVersion": 1,
            "toleranceMultiplier": 1.25,
            "perTilePrediction512": {
                "iterations": 3, "averageMS": 1072.38,
                "bestMS": 878.08, "worstMS": 1235.78},
        }
        baseline = perf_gate.load_baseline(self._write_baseline(v1))
        self.assertEqual(baseline["schemaVersion"], 1)
        entry = baseline["perTilePrediction512"]
        self.assertAlmostEqual(perf_gate.gate_stat_ms(entry, 1), 1072.38)
        # 无 schemaVersion 键 → 读取不报错（调用方 .get(..., 1) 视为 v1）
        no_version = {k: v for k, v in v1.items() if k != "schemaVersion"}
        baseline2 = perf_gate.load_baseline(self._write_baseline(no_version))
        self.assertNotIn("schemaVersion", baseline2)
        self.assertAlmostEqual(
            perf_gate.gate_stat_ms(baseline2["perTilePrediction512"], 1),
            1072.38)

    def test_load_baseline_v2_ok(self):
        # v2：median 统计量（entry 同时保留 averageMS 供趋势/展示）
        v2 = {
            "schemaVersion": 2,
            "toleranceMultiplier": 1.25,
            "perTilePrediction512": {
                "iterations": 3, "averageMS": 1072.38,
                "bestMS": 878.08, "worstMS": 1235.78,
                "medianMS": 1072.42, "spreadRatio": 0.045},
        }
        baseline = perf_gate.load_baseline(self._write_baseline(v2))
        self.assertEqual(baseline["schemaVersion"], 2)
        entry = baseline["perTilePrediction512"]
        self.assertAlmostEqual(perf_gate.gate_stat_ms(entry, 2), 1072.42)

    def test_load_baseline_v2_metadata_dicts_accepted(self):
        # CASE A（review 修复回归）：Task 4 --record 产出的 v2 基线带顶层
        # 元数据 dict recordedState/recordingProtocol（设计 §6.3），它们无
        # medianMS 也不是 perf entry——不得被误拒。检查只落在带 averageMS
        # 的 perf entry 上；同文件里真缺 medianMS 的 entry 仍须被拒
        # （见 test_load_baseline_v2_missing_median_rejected）。
        v2 = {
            "schemaVersion": 2,
            "methodologyVersion": 2,
            "toleranceMultiplier": 1.25,
            "recordedState": {"load1": 0.85, "memFreePercent": 42.1,
                              "thermal": "nominal", "probes": "swift+py"},
            "recordingProtocol": {"sessions": 1, "measureIterations": 2,
                                  "warmup": 1, "cleanWindowRequired": True},
            "perTilePrediction512": {
                "iterations": 3, "averageMS": 1072.38,
                "bestMS": 878.08, "worstMS": 1235.78,
                "medianMS": 1072.42, "spreadRatio": 0.045},
            "wholeImage512x4": {
                "iterations": 3, "averageMS": 8199.89,
                "bestMS": 8192.70, "worstMS": 8211.14,
                "medianMS": 8199.90, "spreadRatio": 0.012},
        }
        baseline = perf_gate.load_baseline(self._write_baseline(v2))
        self.assertEqual(baseline["schemaVersion"], 2)
        # 元数据 dict 原样保留（调用方身份守卫取用），不被校验剔除
        self.assertEqual(baseline["recordedState"]["thermal"], "nominal")
        self.assertTrue(baseline["recordingProtocol"]["cleanWindowRequired"])
        # 门禁统计量照常从 perf entry 取 medianMS
        self.assertAlmostEqual(
            perf_gate.gate_stat_ms(baseline["perTilePrediction512"], 2),
            1072.42)
        self.assertAlmostEqual(
            perf_gate.gate_stat_ms(baseline["wholeImage512x4"], 2), 8199.90)

    def test_load_baseline_v3_rejected(self):
        # 版本不支持（>2）→ BaselineError（基线比代码新 → re-record）
        path = self._write_baseline({
            "schemaVersion": 3,
            "perTilePrediction512": {
                "iterations": 3, "averageMS": 1072.38,
                "bestMS": 878.08, "worstMS": 1235.78,
                "medianMS": 1072.42},
        })
        with self.assertRaises(perf_gate.BaselineError):
            perf_gate.load_baseline(path)

    def test_load_baseline_v2_missing_median_rejected(self):
        # v2 但 entry 缺 medianMS → BaselineError（门禁无法计算）
        path = self._write_baseline({
            "schemaVersion": 2,
            "perTilePrediction512": {
                "iterations": 3, "averageMS": 1072.38,
                "bestMS": 878.08, "worstMS": 1235.78},  # 无 medianMS
        })
        with self.assertRaises(perf_gate.BaselineError):
            perf_gate.load_baseline(path)

    def test_load_baseline_missing_file_raises(self):
        # 文件缺失 / JSON 坏 / 顶层非对象 → BaselineError
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        with self.assertRaises(perf_gate.BaselineError):
            perf_gate.load_baseline(Path(tmp.name) / "no-such-file.json")
        bad_json = Path(tmp.name) / "bad.json"
        bad_json.write_text("{ not valid json", encoding="utf-8")
        with self.assertRaises(perf_gate.BaselineError):
            perf_gate.load_baseline(bad_json)
        not_object = Path(tmp.name) / "list.json"
        not_object.write_text("[1, 2, 3]", encoding="utf-8")
        with self.assertRaises(perf_gate.BaselineError):
            perf_gate.load_baseline(not_object)

    def test_gate_stat_version_aware(self):
        # 同一 entry：v1 取 averageMS，v2 取 medianMS（C2）
        entry = {"iterations": 3, "averageMS": 1072.38,
                 "bestMS": 878.08, "worstMS": 1235.78,
                 "medianMS": 1075.0}
        self.assertAlmostEqual(perf_gate.gate_stat_ms(entry, 1), 1072.38)
        self.assertAlmostEqual(perf_gate.gate_stat_ms(entry, 2), 1075.0)
        # 不支持的版本 → ValueError；v2 entry 缺 medianMS → KeyError
        with self.assertRaises(ValueError):
            perf_gate.gate_stat_ms(entry, 3)
        with self.assertRaises(KeyError):
            perf_gate.gate_stat_ms({"averageMS": 1072.38}, 2)


# ---------------------------------------------------------------------------
# Task 4 编排层：FakeRunner 注入驱动（无真实子进程）
# ---------------------------------------------------------------------------

CLEAN_STATE = {"load1": 0.85, "memFreePercent": 42.1, "thermal": "nominal"}
DIRTY_STATE = {"load1": 9.0, "memFreePercent": 42.1, "thermal": "nominal"}

# 事故签名样本（与 VerdictTests 同源）：净/争用/振荡/真漂移
PASS_SPECS = [(1050.1, "clean"), (1072.4, "clean"), (1098.2, "clean")]
CONTAMINATED_SPECS = [(1676.0, "dirty"), (1686.0, "clean"), (1696.2, "dirty")]
NOISY_SPECS = [(878.0, "clean"), (1913.0, "clean"), (1236.0, "clean")]
FAIL_SPECS = [(11850.0, "clean"), (11860.0, "clean"), (11840.0, "clean")]
GARBAGE_LOG = "xcodebuild noise: ** BUILD FAILED **\nno perf lines here\n"

# v1 基线（测试内合成；真实 Fixtures/perf-baseline.json 只读、永不修改）。
# gate：perTile 1072.38×1.25=1340.5ms；wholeImage 8199.89×1.25=10249.9ms。
V1_BASELINE = {
    "schemaVersion": 1,
    "toleranceMultiplier": 1.25,
    "modelFileName": "RealESRGAN_x4plus.mlmodelc",
    "fixture": ("512×512 in-code synthetic image (deterministic sine "
                "pattern, RGBA8; license-clean — no third-party assets)"),
    "perTilePrediction512": {"iterations": 3, "averageMS": 1072.38,
                             "bestMS": 878.08, "worstMS": 1235.78},
    "wholeImage512x4": {"iterations": 3, "averageMS": 8199.89,
                        "bestMS": 8192.70, "worstMS": 8211.14},
}


class FakeRunner:
    """注入 runner（Step 3）：返回预置日志文本，无真实子进程。
    日志用尽后重复最后一条（便于断言重试计数）。flag_path 非 None 时
    记录每次调用时 record flag 是否存在（验证 touch/rm 生命周期）。"""

    def __init__(self, *logs, flag_path=None):
        self.logs = list(logs)
        self.flag_path = flag_path
        self.calls = 0
        self.flag_seen: list[bool] = []

    def __call__(self) -> str:
        self.calls += 1
        if self.flag_path is not None:
            self.flag_seen.append(self.flag_path.exists())
        return self.logs[min(self.calls - 1, len(self.logs) - 1)]


class FakeProbe:
    """注入预探测：预置 state 序列（单元素则重复）。接受 FakeProbe(state)
    或 FakeProbe([state1, state2, ...]) 两种调用形态。"""

    def __init__(self, *states):
        if len(states) == 1 and isinstance(states[0], (list, tuple)):
            states = tuple(states[0])
        self.states = [dict(s) for s in states]
        self.calls = 0

    def __call__(self) -> dict:
        self.calls += 1
        if len(self.states) == 1:
            return dict(self.states[0])
        return dict(self.states[min(self.calls - 1, len(self.states) - 1)])


class FakeSleep:
    """注入 sleep：只记录间隔参数，不真等。"""

    def __init__(self):
        self.delays: list[float] = []

    def __call__(self, delay: float) -> None:
        self.delays.append(delay)


class FakePs:
    """注入 ps 快照：预置输出（或 None 模拟失败），记录调用次数。"""

    def __init__(self, result="  PID  %CPU COMM\n    123  95.0 xcodebuild"):
        self.result = result
        self.calls = 0

    def __call__(self):
        self.calls += 1
        return self.result


def _sample_stats(ms: list[float]) -> tuple[float, float]:
    """(median, spreadRatio)——与 harness PerfRun 同一公式（测试侧独立实现，
    防止两侧同时漂移而互证）。"""
    vals = sorted(ms)
    n = len(vals)
    med = vals[n // 2] if n % 2 else (vals[n // 2 - 1] + vals[n // 2]) / 2.0
    spread = (max(ms) - min(ms)) / med if med > 0 else 0.0
    return med, spread


def synthetic_log(label: str, sample_specs: list) -> str:
    """按输出格式契约合成主行 + 样本行（(ms, state) 列表，i 升序）。"""
    ms = [m for m, _ in sample_specs]
    states = [s for _, s in sample_specs]
    n = len(ms)
    med, spread = _sample_stats(ms)
    dirty = sum(1 for s in states if s == "dirty") / n
    lines = [
        f"[perf:{label}] iterations={n} averageMS={sum(ms) / n:.1f} "
        f"bestMS={min(ms):.1f} worstMS={max(ms):.1f} medianMS={med:.1f} "
        f"spreadRatio={spread:.3f} dirtyFrac={dirty:.2f} hint=none",
    ]
    for i, (m, st) in enumerate(sample_specs):
        lines.append(
            f"[perf-sample:{label}] i={i} t={1765790400.0 + i:.1f} "
            f"ms={m:.1f} state={st} load1=0.8 cpuBusy=3.0 "
            f"thermal=nominal memFree=40.0")
    return "\n".join(lines)


def synthetic_record_line(label: str, sample_specs: list) -> str:
    """按输出格式契约 #4 合成 [perf:record] 行——浮点格式逐字对齐 Swift
    侧（averageMS/bestMS/worstMS/medianMS %.2f、spreadRatio %.3f、
    dirtyFrac %.2f = 0.00 而非 0.0）。"""
    ms = [m for m, _ in sample_specs]
    states = [s for _, s in sample_specs]
    n = len(ms)
    med, spread = _sample_stats(ms)
    dirty = sum(1 for s in states if s == "dirty") / n
    samples_json = ", ".join(f"{m:.2f}" for m in ms)
    states_json = ", ".join(f'"{s}"' for s in states)
    return (f'[perf:record] "{label}": {{ "iterations": {n}, '
            f'"averageMS": {sum(ms) / n:.2f}, "bestMS": {min(ms):.2f}, '
            f'"worstMS": {max(ms):.2f}, "medianMS": {med:.2f}, '
            f'"spreadRatio": {spread:.3f}, "dirtyFrac": {dirty:.2f}, '
            f'"samples": [{samples_json}], "sampleStates": [{states_json}] }}')


def clean_record_log() -> str:
    """record 模式成功路径日志：两个 gated label 全净 + record 行。"""
    return "\n".join([
        synthetic_log("perTilePrediction512", PASS_SPECS),
        synthetic_record_line("perTilePrediction512", PASS_SPECS),
        synthetic_log("wholeImage512x4", PASS_SPECS),
        synthetic_record_line("wholeImage512x4", PASS_SPECS),
    ])


class OrchestrationTestCase(unittest.TestCase):
    """编排层用例公共 setup：临时目录 + 合成 v1 基线 + 输出缓冲。"""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.baseline = self.tmp / "perf-baseline.json"
        self.baseline.write_text(json.dumps(V1_BASELINE), encoding="utf-8")
        self.flag_path = self.tmp / "Fixtures" / "perf-record.flag"
        self.out = io.StringIO()
        self.err = io.StringIO()


class ProbeTests(OrchestrationTestCase):

    VM_STAT_TEXT = (
        "Mach Virtual Memory Statistics: (page size of 16384 bytes)\n"
        "Pages free:     1000.\n"
        "Pages active:     2000.\n"
        "Pages inactive:     3000.\n"
        "Pages speculative:      500.\n"
        "Pages wired down:     4000.\n"
        "Pages purgeable:      600.\n"
        '"Translation faults":      123.\n'
        "Pages copy-on-write:      456.\n"
        "Pages stored in compressor:      500.\n"
        "Pages occupied by compressor:      700.\n")

    def _probe(self, vm_text=None, pmset_text=""):
        def cmd_runner(argv):
            if argv[:2] == ["vm_stat"]:
                return self.VM_STAT_TEXT if vm_text is None else vm_text
            return pmset_text
        return perf_gate.probe_machine_state(
            loadavg_fn=lambda: (0.5, 0.0, 0.0), cmd_runner=cmd_runner)

    def test_mem_free_percent_same_formula_as_swift(self):
        # 与 Swift 侧（Task 1 PerfMachineProbe）同式：
        # (free+inactive)/total，total = free+active+inactive+wire+compressor
        # （互斥分解）。speculative/purgeable/occupied-by-compressor 与前三者
        # 重叠——不得计入 total（否则 memFree 被压低造成假 dirty）。
        state = self._probe()
        expected = 100.0 * (1000 + 3000) / (1000 + 2000 + 3000 + 4000 + 500)
        self.assertAlmostEqual(state["memFreePercent"], expected, places=6)
        self.assertAlmostEqual(state["load1"], 0.5)

    def test_thermal_pmset_parsing(self):
        # "Thermal Pressure level: X" → X 小写
        state = self._probe(pmset_text="Thermal Pressure level: Fair\n")
        self.assertEqual(state["thermal"], "fair")
        # 本机实测形态：无热警告记录 = nominal
        state = self._probe(
            pmset_text="Note: No thermal warning level has been recorded\n")
        self.assertEqual(state["thermal"], "nominal")
        # 无法判定 → unknown（不阻塞；record 门禁按不净处理）
        state = self._probe(pmset_text="garbage output\n")
        self.assertEqual(state["thermal"], "unknown")

    def test_probe_best_effort_never_raises(self):
        # 探测命令失败 → 缺项 None/unknown，不抛错（实跑不阻塞）
        def failing(argv):
            raise OSError("command not found")
        state = perf_gate.probe_machine_state(
            loadavg_fn=lambda: (1.0, 0.0, 0.0), cmd_runner=failing)
        self.assertEqual(state["memFreePercent"], None)
        self.assertEqual(state["thermal"], "unknown")
        self.assertAlmostEqual(state["load1"], 1.0)

    def test_is_clean_probe_boundaries(self):
        # R2 初值：load1<2.0 ∧ memFree>15 ∧ thermal==nominal（严格不等）
        self.assertTrue(perf_gate.is_clean_probe(dict(CLEAN_STATE)))
        self.assertFalse(perf_gate.is_clean_probe(
            {"load1": 2.0, "memFreePercent": 42.1, "thermal": "nominal"}))
        self.assertFalse(perf_gate.is_clean_probe(
            {"load1": 0.1, "memFreePercent": 15.0, "thermal": "nominal"}))
        self.assertFalse(perf_gate.is_clean_probe(
            {"load1": 0.1, "memFreePercent": 42.1, "thermal": "fair"}))
        self.assertFalse(perf_gate.is_clean_probe(
            {"load1": 0.1, "memFreePercent": 42.1, "thermal": "unknown"}))
        self.assertFalse(perf_gate.is_clean_probe({}))  # 缺项 → 不净（宁严）


class DefaultRunnerTests(OrchestrationTestCase):
    """review F2：默认 runner 的 xcodebuild 子进程带宽限超时——挂死的
    xcodebuild 不得无限挂住 harness/CI；TimeoutExpired → exit 3（F1）。"""

    def test_default_runner_passes_generous_timeout(self):
        captured = {}

        def fake_run(cmd, **kwargs):
            captured["cmd"] = list(cmd)
            captured.update(kwargs)
            return mock.Mock(returncode=0)

        log_path = self.tmp / "xcodebuild.log"
        runner = perf_gate.make_default_runner(log_path, self.tmp)
        with mock.patch.object(perf_gate.subprocess, "run", fake_run):
            text = runner()  # 假 run 不写日志文件 → 空文本
        self.assertEqual(text, "")
        self.assertEqual(captured["cmd"], perf_gate.XCODEBUILD_CMD)
        self.assertEqual(captured["check"], False)  # 退出码忽略——日志行才是真源
        # timeout 已传入且宽限（1800s：最坏 3 attempt ≈ 90 min < GitHub
        # 360-min 默认 job timeout；≥10× 典型 M2 Max build+test 余量）
        self.assertEqual(captured["timeout"], perf_gate._XCODEBUILD_TIMEOUT_S)
        self.assertGreaterEqual(perf_gate._XCODEBUILD_TIMEOUT_S, 1800.0)


class WorstVerdictTests(unittest.TestCase):

    def test_worst_verdict_ordering(self):
        # FAIL > WARN > PASS；UNATTRIBUTED 视 WARN（集成注记 #3）
        self.assertEqual(
            perf_gate.worst_verdict(["PASS", "WARN-NOISY", "FAIL-REGRESSION"]),
            "FAIL-REGRESSION")
        self.assertEqual(
            perf_gate.worst_verdict(["PASS", "WARN-CONTAMINATED"]),
            "WARN-CONTAMINATED")
        self.assertEqual(
            perf_gate.worst_verdict(["PASS", "WARN-UNATTRIBUTED"]),
            "WARN-UNATTRIBUTED")
        self.assertEqual(perf_gate.worst_verdict(["PASS", "PASS"]), "PASS")
        self.assertEqual(
            perf_gate.worst_verdict(["FAIL-REGRESSION", "WARN-NOISY"]),
            "FAIL-REGRESSION")
        with self.assertRaises(ValueError):
            perf_gate.worst_verdict([])


class LiveGateOrchestrationTests(OrchestrationTestCase):

    def _live(self, runner, *, sleep=None, ps=None, probe=None, **kwargs):
        sleep = sleep if sleep is not None else FakeSleep()
        ps = ps if ps is not None else FakePs()
        probe = probe if probe is not None else FakeProbe([CLEAN_STATE])
        kwargs.setdefault("baseline_path", self.baseline)
        rc = perf_gate.live_gate(runner, probe=probe, sleep=sleep, ps=ps,
                                 out=self.out, err=self.err, **kwargs)
        return rc, sleep, ps

    def test_live_pass_exit_0_evidence_table(self):
        runner = FakeRunner(synthetic_log("perTilePrediction512", PASS_SPECS))
        rc, _, ps = self._live(runner)
        self.assertEqual(rc, 0)  # R2：PASS → 0
        self.assertEqual(runner.calls, 1)
        self.assertEqual(ps.calls, 0)  # ps 快照仅脏判定触发
        out = self.out.getvalue()
        self.assertIn("verdict: PASS (exit 0)", out)
        self.assertIn("pre-probe:", out)  # 机器状态入报告
        self.assertIn("median=1072.4ms", out)
        self.assertIn("gate=1340.5ms", out)  # 1072.38×1.25（v1 → averageMS）
        self.assertIn("spread=0.045", out)
        self.assertIn("dirtyFrac=0.00", out)
        self.assertIn("samples=clean×3", out)

    def test_live_fail_regression_exit_1_never_retried(self):
        # R1：FAIL 永不重试
        runner = FakeRunner(synthetic_log("wholeImage512x4", FAIL_SPECS))
        rc, sleep, _ = self._live(runner)
        self.assertEqual(rc, 1)
        self.assertEqual(runner.calls, 1)
        self.assertEqual(sleep.delays, [])

    def test_live_contaminated_exit_2_with_ps_snapshot(self):
        runner = FakeRunner(
            synthetic_log("perTilePrediction512", CONTAMINATED_SPECS))
        rc, _, ps = self._live(runner, max_retries=0)
        self.assertEqual(rc, 2)  # WARN → 2
        self.assertEqual(ps.calls, 1)  # 脏判定 → ps 快照
        self.assertIn("95.0 xcodebuild", self.out.getvalue())

    def test_live_noisy_exit_2(self):
        runner = FakeRunner(synthetic_log("perTilePrediction512", NOISY_SPECS))
        rc, _, ps = self._live(runner, max_retries=0)
        self.assertEqual(rc, 2)
        self.assertEqual(ps.calls, 1)  # NOISY 也是脏判定（可归因争用/噪声）

    def test_live_unattributed_exit_2_treated_as_warn(self):
        # 老格式日志（主行可解析、零样本行）→ UNATTRIBUTED，视 WARN（#3）
        runner = FakeRunner(
            "[perf:perTilePrediction512] iterations=3 averageMS=1072.4 "
            "bestMS=1050.1 worstMS=1098.2")
        rc, _, ps = self._live(runner)
        self.assertEqual(rc, 2)
        self.assertEqual(runner.calls, 1)  # 不重试
        self.assertEqual(ps.calls, 0)  # 非脏判定 → 无 ps 快照
        self.assertIn("WARN-UNATTRIBUTED", self.out.getvalue())

    def test_live_zero_parseable_lines_exit_3(self):
        runner = FakeRunner(GARBAGE_LOG)
        rc, _, _ = self._live(runner)
        self.assertEqual(rc, 3)  # harness 错误：模型缺失 XCTSkip / 构建失败
        self.assertIn("model XCTSkip / build failure", self.err.getvalue())

    def test_live_retry_then_pass(self):
        # 第 1 跑争用 → 重试 → 第 2 跑净 PASS：整跑重放，退出码按最终判定
        runner = FakeRunner(
            synthetic_log("perTilePrediction512", CONTAMINATED_SPECS),
            synthetic_log("perTilePrediction512", PASS_SPECS))
        rc, sleep, _ = self._live(runner)
        self.assertEqual(rc, 0)
        self.assertEqual(runner.calls, 2)
        self.assertEqual(sleep.delays, [30.0])  # 默认间隔 30s（R2）
        self.assertIn("retry 1/2", self.out.getvalue())

    def test_live_retry_delay_parameter_passed_through(self):
        runner = FakeRunner(
            synthetic_log("perTilePrediction512", CONTAMINATED_SPECS),
            synthetic_log("perTilePrediction512", PASS_SPECS))
        rc, sleep, _ = self._live(runner, retry_delay=7.5)
        self.assertEqual(rc, 0)
        self.assertEqual(sleep.delays, [7.5])  # --retry-delay 透传

    def test_live_retry_exhausted_note(self):
        # 一直争用 → 上限 2 次重试耗尽：保留最后判定 + retry-exhausted 注记
        runner = FakeRunner(
            synthetic_log("perTilePrediction512", CONTAMINATED_SPECS))
        rc, sleep, _ = self._live(runner, max_retries=2)
        self.assertEqual(rc, 2)
        self.assertEqual(runner.calls, 3)  # 1 跑 + 2 重试
        self.assertEqual(sleep.delays, [30.0, 30.0])
        self.assertIn("retry-exhausted", self.out.getvalue())
        self.assertIn("WARN-CONTAMINATED", self.out.getvalue())

    def test_live_max_retries_zero_still_notes_exhaustion(self):
        runner = FakeRunner(
            synthetic_log("perTilePrediction512", CONTAMINATED_SPECS))
        rc, sleep, _ = self._live(runner, max_retries=0)
        self.assertEqual(rc, 2)
        self.assertEqual(runner.calls, 1)
        self.assertEqual(sleep.delays, [])
        self.assertIn("retry-exhausted", self.out.getvalue())

    def test_live_multi_run_worst_fail_beats_contaminated(self):
        # 多 run 取最差：FAIL（wholeImage 真漂移）+ CONTAMINATED（perTile
        # 争用）→ 最差 FAIL → exit 1，且不重试（R1 由最差判定驱动）
        log = "\n".join([
            synthetic_log("wholeImage512x4", FAIL_SPECS),
            synthetic_log("perTilePrediction512", CONTAMINATED_SPECS),
        ])
        runner = FakeRunner(log)
        rc, sleep, _ = self._live(runner)
        self.assertEqual(rc, 1)
        self.assertEqual(runner.calls, 1)
        self.assertEqual(sleep.delays, [])

    def test_live_multi_run_warn_beats_pass(self):
        log = "\n".join([
            synthetic_log("perTilePrediction512", NOISY_SPECS),
            synthetic_log("wholeImage512x4", PASS_SPECS),
        ])
        runner = FakeRunner(log)
        rc, _, _ = self._live(runner, max_retries=0)
        self.assertEqual(rc, 2)

    def test_live_preprobe_dirty_does_not_block_live_run(self):
        # 预探测不净只记录进报告（实跑不阻塞）；权威归因来自样本行
        runner = FakeRunner(synthetic_log("perTilePrediction512", PASS_SPECS))
        rc, _, _ = self._live(runner, probe=FakeProbe([DIRTY_STATE]))
        self.assertEqual(rc, 0)
        self.assertEqual(runner.calls, 1)
        self.assertIn("pre-probe: load1=9.0", self.out.getvalue())
        self.assertIn("pre-probe not clean", self.err.getvalue())

    def test_live_baseline_unusable_all_unattributed(self):
        runner = FakeRunner(synthetic_log("perTilePrediction512", PASS_SPECS))
        rc, _, _ = self._live(runner,
                              baseline_path=self.tmp / "no-such-baseline.json")
        self.assertEqual(rc, 2)  # WARN-UNATTRIBUTED（基线缺失）
        self.assertIn("baseline unusable", self.err.getvalue())
        self.assertIn("WARN-UNATTRIBUTED", self.out.getvalue())

    def test_live_spread_limit_parameter_passed_through(self):
        # --spread-limit 收紧到 0.01：原 PASS 样本（spread 0.045）判 NOISY
        runner = FakeRunner(synthetic_log("perTilePrediction512", PASS_SPECS))
        rc, _, _ = self._live(runner, max_retries=0, spread_limit=0.01)
        self.assertEqual(rc, 2)

    def test_live_runner_oserror_exit_3_not_1(self):
        # review F1：runner 无法启动（xcodebuild 缺失/OSError）→ harness
        # 错误 exit 3；未捕获异常会以 exit 1 收场 = FAIL-REGRESSION 退出码，
        # harness 错误绝不允许伪装成性能回归（R2）
        def crashing():
            raise OSError("xcodebuild not found")
        rc, _, _ = self._live(crashing)
        self.assertEqual(rc, 3)
        self.assertIn("could not be launched", self.err.getvalue())

    def test_live_runner_timeout_exit_3(self):
        # review F1/F2：TimeoutExpired ⊂ SubprocessError → 同一守护子句 → 3
        def timing_out():
            raise subprocess.TimeoutExpired(cmd="xcodebuild",
                                            timeout=perf_gate._XCODEBUILD_TIMEOUT_S)
        rc, _, _ = self._live(timing_out)
        self.assertEqual(rc, 3)
        self.assertIn("could not be launched", self.err.getvalue())

    def test_live_ps_failure_unavailable_message_no_crash(self):
        # review F3：ps 快照失败（FakePs(None)）→ 判定/退出码不变（2），
        # 报告注明 unavailable，不崩溃（best-effort 语义钉死）
        runner = FakeRunner(
            synthetic_log("perTilePrediction512", CONTAMINATED_SPECS))
        rc, _, ps = self._live(runner, max_retries=0, ps=FakePs(None))
        self.assertEqual(rc, 2)
        self.assertEqual(ps.calls, 1)  # 脏判定仍尝试快照
        self.assertIn("ps snapshot: unavailable", self.out.getvalue())


class RecordLineParsingTests(unittest.TestCase):
    """集成注记 #4：record 行按 JSON 数值/字段名解析，不得对 0.0 / em-dash
    /中文做整串匹配（dirtyFrac 是 %.2f = 0.00）。"""

    def test_record_lines_parsed_as_json_not_string_match(self):
        text = "\n".join([
            '[perf:record] "perTilePrediction512": { "iterations": 3, '
            '"averageMS": 1072.42, "bestMS": 1050.12, "worstMS": 1098.20, '
            '"medianMS": 1072.42, "spreadRatio": 0.045, "dirtyFrac": 0.00, '
            '"samples": [1072.42, 1050.12, 1098.20], '
            '"sampleStates": ["clean", "clean", "clean"] }',
            # verdict-hint 行含 em-dash + 中文——不得误入 record 解析
            "[perf:verdict-hint] perTilePrediction512: dirtyFrac=1.00 "
            "spreadRatio=0.012 hint=contaminated — 裸跑判定仅供参考，"
            "请运行 scripts/perf_gate.py 归因",
            '[perf:record] broken { not valid json',  # 坏行 → 跳过
            "random build noise",
        ])
        records = perf_gate.parse_record_lines(text)
        self.assertEqual(list(records), ["perTilePrediction512"])
        entry = records["perTilePrediction512"]
        # 数值解析：dirtyFrac "0.00" → float 0.0（不是字符串匹配 0.0 的产物）
        self.assertIsInstance(entry["dirtyFrac"], float)
        self.assertAlmostEqual(entry["dirtyFrac"], 0.0)
        self.assertEqual(entry["samples"], [1072.42, 1050.12, 1098.20])
        self.assertEqual(entry["sampleStates"], ["clean", "clean", "clean"])
        self.assertAlmostEqual(entry["averageMS"], 1072.42)
        self.assertEqual(entry["iterations"], 3)

    def test_record_line_dirty_frac_two_decimals_variants(self):
        # %.2f 形态（0.00 / 1.00）都按 JSON 数值解析
        for frac, expected in (("0.00", 0.0), ("1.00", 1.0), ("0.67", 0.67)):
            line = (f'[perf:record] "x": {{ "iterations": 3, "averageMS": '
                    f'100.0, "bestMS": 90.0, "worstMS": 110.0, "dirtyFrac": '
                    f'{frac} }}')
            records = perf_gate.parse_record_lines(line)
            self.assertAlmostEqual(records["x"]["dirtyFrac"], expected)


class RecordModeTests(OrchestrationTestCase):

    def _record(self, runner, *, sessions=1, record_out=None, probe=None,
                baseline_path=None, sysinfo=None):
        probe = probe if probe is not None else FakeProbe([CLEAN_STATE])
        sysinfo = sysinfo if sysinfo is not None else lambda: ("Mac14,5",
                                                               "15.8.3")
        rc = perf_gate.record_mode(
            runner,
            baseline_path=(self.baseline if baseline_path is None
                           else baseline_path),
            sessions=sessions, record_out=record_out, repo_root=self.tmp,
            flag_path=self.flag_path, probe=probe, sysinfo=sysinfo,
            out=self.out, err=self.err)
        return rc, probe

    def test_record_success_stdout_pure_json_structure(self):
        runner = FakeRunner(clean_record_log(), flag_path=self.flag_path)
        rc, _ = self._record(runner)
        self.assertEqual(rc, 0)
        self.assertEqual(runner.calls, 1)
        # 候选 JSON 只打 stdout（进度全走 stderr）→ 重定向即得纯 JSON
        candidate = json.loads(self.out.getvalue())
        self.assertIn("[record]", self.err.getvalue())
        # v2 schema 字段清单（结构完整性断言）
        self.assertEqual(set(candidate), {
            "schemaVersion", "methodologyVersion", "recordedAt", "machine",
            "macOS", "computeUnits", "modelID", "modelFileName", "fixture",
            "toleranceMultiplier", "recordedState", "recordingProtocol",
            "methodology", "perTilePrediction512", "wholeImage512x4"})
        self.assertEqual(candidate["schemaVersion"], 2)
        self.assertEqual(candidate["methodologyVersion"], 2)
        self.assertEqual(candidate["computeUnits"], "cpuAndGPU")
        self.assertEqual(candidate["modelID"], "x4plus")
        self.assertEqual(candidate["machine"], "Mac14,5")  # sysctl hw.model
        self.assertEqual(candidate["macOS"], "15.8.3")  # sw_vers
        # 继承字段（plan：toleranceMultiplier 从 v1 基线继承）
        self.assertAlmostEqual(candidate["toleranceMultiplier"], 1.25)
        self.assertEqual(candidate["modelFileName"],
                         "RealESRGAN_x4plus.mlmodelc")
        self.assertEqual(candidate["fixture"], V1_BASELINE["fixture"])
        # recordedState / recordingProtocol（设计 §6.3）
        self.assertEqual(set(candidate["recordedState"]),
                         {"load1", "memFreePercent", "thermal", "probes"})
        self.assertEqual(candidate["recordedState"]["probes"], "swift+py")
        self.assertAlmostEqual(candidate["recordedState"]["load1"], 0.85)
        self.assertEqual(candidate["recordedState"]["thermal"], "nominal")
        self.assertEqual(set(candidate["recordingProtocol"]),
                         {"sessions", "measureIterations", "warmup",
                          "cleanWindowRequired"})
        self.assertEqual(candidate["recordingProtocol"]["sessions"], 1)
        self.assertEqual(candidate["recordingProtocol"]["measureIterations"], 2)
        self.assertEqual(candidate["recordingProtocol"]["warmup"], 1)
        self.assertTrue(candidate["recordingProtocol"]["cleanWindowRequired"])
        # 两 entry 结构：medianMS+spreadRatio+samples+sampleStates（+ 转录标量）
        for label in ("perTilePrediction512", "wholeImage512x4"):
            entry = candidate[label]
            self.assertEqual(set(entry), {
                "iterations", "averageMS", "bestMS", "worstMS", "medianMS",
                "spreadRatio", "samples", "sampleStates"})
        # 集成注记 #5：entry 带 averageMS+medianMS → load_baseline 可接受
        self.assertIsInstance(candidate["perTilePrediction512"]["medianMS"],
                              float)

    def test_record_entry_stats_recomputed_from_samples(self):
        # R6：median/spread/samples/states 由 harness 从样本行重算（权威）
        runner = FakeRunner(clean_record_log())
        rc, _ = self._record(runner)
        candidate = json.loads(self.out.getvalue())
        entry = candidate["perTilePrediction512"]
        ms = [m for m, _ in PASS_SPECS]
        med, spread = _sample_stats(ms)
        self.assertAlmostEqual(entry["medianMS"], round(med, 2))
        self.assertAlmostEqual(entry["spreadRatio"], round(spread, 3))
        self.assertEqual(entry["samples"], ms)  # i 升序
        self.assertEqual(entry["sampleStates"], ["clean", "clean", "clean"])

    def test_record_candidate_loads_via_load_baseline(self):
        # 集成注记 #5：--record 组装的 v2 JSON 必须被 FIXED load_baseline 接受
        # （perf entry 带 averageMS+medianMS；元数据 dict 无 medianMS 不查）
        runner = FakeRunner(clean_record_log())
        rc, _ = self._record(runner)
        self.assertEqual(rc, 0)
        candidate = json.loads(self.out.getvalue())
        path = self.tmp / "candidate.json"
        path.write_text(json.dumps(candidate), encoding="utf-8")
        baseline = perf_gate.load_baseline(path)  # 不抛 BaselineError
        self.assertEqual(baseline["schemaVersion"], 2)
        for label in ("perTilePrediction512", "wholeImage512x4"):
            entry = baseline[label]
            self.assertAlmostEqual(
                perf_gate.gate_stat_ms(entry, 2), entry["medianMS"])

    def test_record_flag_touched_during_run_and_removed_after(self):
        runner = FakeRunner(clean_record_log(), flag_path=self.flag_path)
        rc, _ = self._record(runner)
        self.assertEqual(rc, 0)
        self.assertEqual(runner.flag_seen, [True])  # 跑时 flag 在位
        self.assertFalse(self.flag_path.exists())  # 收尾 rm -f

    def test_record_predirty_reject_exit_3_before_running(self):
        # #6 预探测不净 → 跑前拒（省墙钟）：runner 零调用，flag 不创建
        runner = FakeRunner(clean_record_log(), flag_path=self.flag_path)
        rc, probe = self._record(runner, probe=FakeProbe([DIRTY_STATE]))
        self.assertEqual(rc, 3)
        self.assertEqual(runner.calls, 0)
        self.assertEqual(probe.calls, 1)
        self.assertFalse(self.flag_path.exists())
        self.assertIn("rejected", self.err.getvalue())
        self.assertIn("pre-probe not clean", self.err.getvalue())
        self.assertEqual(self.out.getvalue(), "")  # 拒录无 stdout 输出

    def test_record_middirty_sample_reject_exit_3(self):
        # #6 跑中样本变脏 → 拒（建议重跑）；flag 仍被 rm（finally）
        dirty_specs = [(1050.1, "clean"), (1072.4, "dirty"), (1098.2, "clean")]
        log = "\n".join([
            synthetic_log("perTilePrediction512", dirty_specs),
            synthetic_record_line("perTilePrediction512", dirty_specs),
            synthetic_log("wholeImage512x4", PASS_SPECS),
            synthetic_record_line("wholeImage512x4", PASS_SPECS),
        ])
        runner = FakeRunner(log, flag_path=self.flag_path)
        rc, _ = self._record(runner)
        self.assertEqual(rc, 3)
        self.assertEqual(runner.flag_seen, [True])
        self.assertFalse(self.flag_path.exists())
        err = self.err.getvalue()
        self.assertIn("rejected", err)
        self.assertIn("samples dirty", err)
        self.assertIn("re-run", err)
        self.assertEqual(self.out.getvalue(), "")

    def test_record_missing_sample_evidence_reject(self):
        # 主行可解析但零样本行 → 无法证明净 → 拒（宁严勿松 #6）
        log = ("[perf:perTilePrediction512] iterations=3 averageMS=1072.4 "
               "bestMS=1050.1 worstMS=1098.2\n"
               "[perf:wholeImage512x4] iterations=3 averageMS=8199.9 "
               "bestMS=8192.7 worstMS=8211.1")
        runner = FakeRunner(log)
        rc, _ = self._record(runner)
        self.assertEqual(rc, 3)
        self.assertIn("sample evidence missing", self.err.getvalue())

    def test_record_missing_gated_label_reject(self):
        # 只有一个 gated label 的 record 行/样本 → 候选不完整 → 拒
        log = "\n".join([
            synthetic_log("perTilePrediction512", PASS_SPECS),
            synthetic_record_line("perTilePrediction512", PASS_SPECS),
        ])
        runner = FakeRunner(log)
        rc, _ = self._record(runner)
        self.assertEqual(rc, 3)
        self.assertIn("wholeImage512x4", self.err.getvalue())

    def test_record_out_sessions_write_n_files(self):
        record_dir = self.tmp / "candidates"
        runner = FakeRunner(clean_record_log())
        rc, probe = self._record(runner, sessions=2, record_out=record_dir)
        self.assertEqual(rc, 0)
        self.assertEqual(runner.calls, 2)  # 每 session 整跑一次
        self.assertEqual(probe.calls, 2)  # 每 session 预探测
        self.assertEqual(self.out.getvalue(), "")  # 候选进文件，stdout 空
        for i in (0, 1):
            path = record_dir / f"session-{i}.json"
            self.assertTrue(path.exists())
            candidate = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(candidate["recordingProtocol"]["sessions"], 2)
            self.assertEqual(candidate["schemaVersion"], 2)

    def test_record_zero_parseable_lines_exit_3(self):
        runner = FakeRunner(GARBAGE_LOG, flag_path=self.flag_path)
        rc, _ = self._record(runner)
        self.assertEqual(rc, 3)
        self.assertFalse(self.flag_path.exists())  # 拒录也删 flag
        self.assertIn("never ran", self.err.getvalue())

    def test_record_baseline_unusable_reject(self):
        runner = FakeRunner(clean_record_log())
        rc, _ = self._record(runner,
                             baseline_path=self.tmp / "no-such-baseline.json")
        self.assertEqual(rc, 3)
        self.assertEqual(runner.calls, 0)
        self.assertFalse(self.flag_path.exists())
        self.assertIn("baseline unusable", self.err.getvalue())

    def test_record_sessions_zero_usage_error_64(self):
        runner = FakeRunner(clean_record_log())
        rc, _ = self._record(runner, sessions=0)
        self.assertEqual(rc, perf_gate.USAGE_ERROR_EXIT)  # 64 ≠ WARN 2
        self.assertEqual(runner.calls, 0)

    def test_record_runner_crash_exit_3_flag_removed(self):
        # review F1：record 路径 runner 无法启动 → exit 3，且 wrap 在外层
        # try/finally 内——flag 已 touch（跑前）但 finally 仍删（残留 flag
        # 会让后续 gated 跑误入 record 模式）
        flag_seen = []

        def crashing():
            flag_seen.append(self.flag_path.exists())
            raise OSError("xcodebuild not found")
        rc, _ = self._record(crashing)
        self.assertEqual(rc, 3)
        self.assertEqual(flag_seen, [True])  # crash 发生在 touch 之后
        self.assertFalse(self.flag_path.exists())  # finally 删 flag
        self.assertIn("could not be launched", self.err.getvalue())
        self.assertEqual(self.out.getvalue(), "")  # 崩溃路径无 stdout 输出

    def test_record_sessions_gt1_without_record_out_usage_error_64(self):
        # review F4：N>1 无 --record-out → N 个候选 JSON 串联进 stdout，
        # 不再是单一可解析文档（「重定向即得纯 JSON」静默失效）→ 用法错误 64
        runner = FakeRunner(clean_record_log())
        rc, _ = self._record(runner, sessions=2)  # 无 record_out
        self.assertEqual(rc, perf_gate.USAGE_ERROR_EXIT)
        self.assertEqual(runner.calls, 0)  # 跑前即拒
        self.assertIn("--record-out", self.err.getvalue())
        self.assertFalse(self.flag_path.exists())


class CliExitCodeMatrixTests(OrchestrationTestCase):
    """集成注记 #1（用法错误 ≠ WARN 2）+ #3（退出码矩阵钉死）。"""

    def _run_main(self, argv, **deps):
        """跑 main 并捕获 stdout/stderr（报告/进度不污染测试输出）。"""
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = perf_gate.main(argv, **deps)
        return rc, out.getvalue(), err.getvalue()

    def test_usage_errors_remap_to_64_not_2(self):
        # argparse 裸错/互斥/非法参数 → 64（EX_USAGE），绝不与 WARN 的 2 撞车
        rc, _, err = self._run_main(["--no-such-flag"])
        self.assertEqual(rc, 64)
        rc, _, _ = self._run_main(["--record", "--replay", "x.log"],
                                  runner=FakeRunner(""))  # 互斥
        self.assertEqual(rc, 64)
        rc, _, err = self._run_main(["--record-out", str(self.tmp)])  # 缺 --record
        self.assertEqual(rc, 64)
        self.assertIn("--record-out requires --record", err)
        rc, _, _ = self._run_main(["--record", "--sessions", "0"],
                                  runner=FakeRunner(""))
        self.assertEqual(rc, 64)
        # review F4：--sessions N>1 缺 --record-out → 64（N 个候选串联进
        # stdout 不再是单一可解析文档）
        rc, _, err = self._run_main(["--record", "--sessions", "2"],
                                    runner=FakeRunner(""))
        self.assertEqual(rc, 64)
        self.assertIn("--record-out", err)

    def test_help_exits_zero(self):
        with self.assertRaises(SystemExit) as cm:
            self._run_main(["--help"])
        self.assertEqual(cm.exception.code, 0)

    def test_live_exit_code_matrix_via_main(self):
        # 0=PASS / 1=FAIL / 2=WARN-*（含 UNATTRIBUTED）/ 3=harness 错误
        matrix = [
            (synthetic_log("perTilePrediction512", PASS_SPECS), 0),
            (synthetic_log("wholeImage512x4", FAIL_SPECS), 1),
            (synthetic_log("perTilePrediction512", CONTAMINATED_SPECS), 2),
            (synthetic_log("perTilePrediction512", NOISY_SPECS), 2),
            ("[perf:perTilePrediction512] iterations=3 averageMS=1.0 "
             "bestMS=1.0 worstMS=1.0", 2),  # UNATTRIBUTED 视 WARN
            (GARBAGE_LOG, 3),
        ]
        for log, expected in matrix:
            with self.subTest(expected=expected):
                rc, _, _ = self._run_main(
                    ["--baseline", str(self.baseline)],
                    runner=FakeRunner(log),
                    probe=FakeProbe([CLEAN_STATE]),
                    sleep=FakeSleep(),
                    ps=FakePs())
                self.assertEqual(rc, expected)

    def test_replay_exit_code_matrix_via_main(self):
        # --replay 路径同样钉死（replay() 语义不变；--baseline 透传）
        matrix = [
            (synthetic_log("perTilePrediction512", PASS_SPECS), 0),
            (synthetic_log("wholeImage512x4", FAIL_SPECS), 1),
            (synthetic_log("perTilePrediction512", NOISY_SPECS), 2),
            (GARBAGE_LOG, 3),
        ]
        for log, expected in matrix:
            with self.subTest(expected=expected):
                log_path = self.tmp / "replay.log"
                log_path.write_text(log, encoding="utf-8")
                rc, _, _ = self._run_main(["--replay", str(log_path),
                                           "--baseline", str(self.baseline)])
                self.assertEqual(rc, expected)

    def test_main_passes_retry_params_through(self):
        # CLI → 编排：--max-retries/--retry-delay 真的传到重试循环
        runner = FakeRunner(
            synthetic_log("perTilePrediction512", CONTAMINATED_SPECS),
            synthetic_log("perTilePrediction512", PASS_SPECS))
        sleep = FakeSleep()
        rc, _, _ = self._run_main(
            ["--baseline", str(self.baseline), "--max-retries", "1",
             "--retry-delay", "3"],
            runner=runner, probe=FakeProbe([CLEAN_STATE]), sleep=sleep,
            ps=FakePs())
        self.assertEqual(rc, 0)
        self.assertEqual(runner.calls, 2)
        self.assertEqual(sleep.delays, [3.0])

    def test_main_record_via_cli_stdout_pure_json(self):
        runner = FakeRunner(clean_record_log())
        rc, out, err = self._run_main(
            ["--record", "--baseline", str(self.baseline)],
            runner=runner, probe=FakeProbe([CLEAN_STATE]),
            sysinfo=lambda: ("Mac14,5", "15.8.3"))
        self.assertEqual(rc, 0)
        candidate = json.loads(out)  # 候选 JSON 只打 stdout → 重定向即得纯 JSON
        self.assertEqual(candidate["schemaVersion"], 2)
        self.assertIn("[record]", err)  # 进度全走 stderr


if __name__ == "__main__":
    unittest.main()
