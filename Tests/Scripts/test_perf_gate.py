#!/usr/bin/env python3
"""Unit tests for scripts/perf_gate.py — perf 归因 harness 纯核心。

地基② Task 2：解析器（[perf:<label>] 主行 + [perf-sample:<label>] 样本行，
输出格式契约与 Swift 测试侧共享）、判定引擎（判定表 §5，严格 > 比较）、
重试策略（R1：FAIL 永不重试）、median/spread/dirtyFrac 重算。
Task 3-Py：基线 schema v2 读取（load_baseline）+ 版本感知门禁来源
（gate_stat_ms：v1→averageMS，v2→medianMS）。

纯 stdlib unittest，无模型、无子进程，CI 可跑。
Run with: python3 -m unittest discover -s Tests/Scripts
"""
import json
import sys
import tempfile
import unittest
from pathlib import Path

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


def make_run(label, sample_specs):
    """sample_specs: list of (ms, state) → PerfRun with staged samples."""
    return perf_gate.PerfRun(
        label=label, average_ms=0.0, best_ms=0.0, worst_ms=0.0,
        samples=[perf_gate.Sample(index=i, ms=ms, state=state)
                 for i, (ms, state) in enumerate(sample_specs)])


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


if __name__ == "__main__":
    unittest.main()
