#!/usr/bin/env python3
"""Unit tests for Scripts/parity_check.py.

Requires numpy + pillow (pip install numpy pillow); every test skips
cleanly when they are missing. No test touches the network.

Run with: python3 -m unittest discover -s Tests/Scripts
"""
import math
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

try:
    import numpy as np
    from PIL import Image
    HAS_DEPS = True
except ImportError:
    HAS_DEPS = False

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"
sys.path.insert(0, str(SCRIPTS))
if HAS_DEPS:
    import parity_check  # noqa: E402

SCRIPT = SCRIPTS / "parity_check.py"
SKIP_REASON = "parity_check requires numpy + pillow"


def pattern_image(width, height, channels=3):
    """Deterministic non-degenerate RGB image (gradients + structure)."""
    yy, xx = np.mgrid[0:height, 0:width].astype(np.float64)
    base = (xx * 3 + yy * 5) % 256
    if channels == 1:
        return base[..., None]
    r = (base + yy) % 256
    g = (base * 2 + xx) % 256
    b = (base + xx + yy) % 256
    return np.stack([r, g, b], axis=-1)


def write_png(path, array):
    Image.fromarray(np.clip(array, 0, 255).astype(np.uint8), "RGB").save(path)


def run_cli(*args):
    return subprocess.run([sys.executable, str(SCRIPT), *args],
                          capture_output=True, text=True)


@unittest.skipUnless(HAS_DEPS, SKIP_REASON)
class ParityPureFunctionTests(unittest.TestCase):

    def test_psnr_identical_images_is_infinite(self):
        a = pattern_image(32, 24)
        self.assertEqual(parity_check.psnr(a, a), float("inf"))

    def test_psnr_unit_offset_matches_formula(self):
        # Pixel values 0..254 so a+1 never clips; MSE is exactly 1.
        a = np.arange(255, dtype=np.float64).reshape(15, 17)
        b = a + 1.0
        expected = 10.0 * math.log10(255.0 ** 2 / 1.0)
        self.assertAlmostEqual(parity_check.psnr(a, b), expected, places=9)

    def test_psnr_shape_mismatch_raises(self):
        a = pattern_image(16, 16)
        with self.assertRaises(ValueError):
            parity_check.psnr(a, a[:, :-1])

    def test_ssim_identical_images_is_one(self):
        gray = pattern_image(32, 24, channels=1)
        self.assertAlmostEqual(parity_check.ssim(gray, gray), 1.0, places=9)
        rgb = pattern_image(32, 24)
        self.assertAlmostEqual(parity_check.ssim(rgb, rgb), 1.0, places=9)

    def test_ssim_degrades_with_perturbation(self):
        rgb = pattern_image(32, 24)
        rng = np.random.default_rng(42)
        noisy = np.clip(rgb + rng.integers(-40, 40, size=rgb.shape), 0, 255)
        score = parity_check.ssim(rgb, noisy)
        self.assertLess(score, 1.0)
        self.assertGreater(score, 0.0)
        # SSIM is symmetric.
        self.assertAlmostEqual(score, parity_check.ssim(noisy, rgb), places=12)

    def test_ssim_shape_mismatch_raises(self):
        rgb = pattern_image(16, 16)
        with self.assertRaises(ValueError):
            parity_check.ssim(rgb, rgb[:-1])


@unittest.skipUnless(HAS_DEPS, SKIP_REASON)
class ParityCliTests(unittest.TestCase):

    def test_identical_images_exit_zero_and_print_metrics(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            coreml_dir = tmp / "coreml"
            ref_dir = tmp / "reference"
            coreml_dir.mkdir()
            ref_dir.mkdir()
            img = pattern_image(40, 30)
            for d in (coreml_dir, ref_dir):
                write_png(d / "golden_64.png", img)
            proc = run_cli(str(coreml_dir), str(ref_dir))
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            self.assertIn("PSNR", proc.stdout)
            self.assertIn("SSIM", proc.stdout)

    def test_degraded_output_exits_one_with_per_image_metrics(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            coreml_dir = tmp / "coreml"
            ref_dir = tmp / "reference"
            coreml_dir.mkdir()
            ref_dir.mkdir()
            img = pattern_image(40, 30)
            rng = np.random.default_rng(7)
            noisy = np.clip(img + rng.integers(-90, 90, size=img.shape), 0, 255)
            write_png(ref_dir / "golden_64.png", img)
            write_png(coreml_dir / "golden_64.png", noisy)
            proc = run_cli(str(coreml_dir), str(ref_dir))
            self.assertEqual(proc.returncode, 1, msg=proc.stdout + proc.stderr)
            self.assertIn("golden_64.png", proc.stdout)
            self.assertIn("PSNR", proc.stdout)
            self.assertIn("SSIM", proc.stdout)

    def test_custom_thresholds_can_force_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            coreml_dir = tmp / "coreml"
            ref_dir = tmp / "reference"
            coreml_dir.mkdir()
            ref_dir.mkdir()
            img = pattern_image(40, 30)
            for d in (coreml_dir, ref_dir):
                write_png(d / "a.png", img)
            # Identical images (SSIM 1.0) still fail an impossible SSIM bar.
            proc = run_cli(str(coreml_dir), str(ref_dir), "--min-ssim", "1.5")
            self.assertEqual(proc.returncode, 1)
            proc = run_cli(str(coreml_dir), str(ref_dir), "--min-psnr", "0",
                           "--min-ssim", "0.5")
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)

    def test_single_file_inputs_work(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            img = pattern_image(24, 24)
            a = tmp / "a.png"
            b = tmp / "b.png"
            write_png(a, img)
            write_png(b, img)
            proc = run_cli(str(a), str(b))
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)

    def test_unpaired_name_exits_two(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            coreml_dir = tmp / "coreml"
            ref_dir = tmp / "reference"
            coreml_dir.mkdir()
            ref_dir.mkdir()
            img = pattern_image(24, 24)
            write_png(coreml_dir / "only_in_coreml.png", img)
            write_png(ref_dir / "only_in_reference.png", img)
            proc = run_cli(str(coreml_dir), str(ref_dir))
            self.assertEqual(proc.returncode, 2)
            self.assertNotIn("Traceback", proc.stderr)

    def test_missing_path_exits_two(self):
        proc = run_cli("/nonexistent/coreml", "/nonexistent/reference")
        self.assertEqual(proc.returncode, 2)
        self.assertNotIn("Traceback", proc.stderr)

    def test_wrong_argument_count_is_usage_error(self):
        proc = run_cli(str(SCRIPTS))
        self.assertEqual(proc.returncode, 2)
        self.assertIn("usage:", proc.stderr)


if __name__ == "__main__":
    unittest.main()