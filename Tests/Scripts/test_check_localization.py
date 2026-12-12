#!/usr/bin/env python3
"""Unit tests for scripts/check_localization.py.

Run with: python3 -m unittest discover -s Tests/Scripts
"""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "check_localization.py"


def run_check_on_catalog(catalog):
    """Serialize `catalog` (dict) to a temp .xcstrings, run the script on it.

    Returns (returncode, stdout, stderr).
    """
    return run_check_on_text(json.dumps(catalog))


def run_check_on_text(text):
    """Write `text` verbatim to a temp .xcstrings, run the script on it.

    Returns (returncode, stdout, stderr).
    """
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "Localizable.xcstrings"
        path.write_text(text, encoding="utf-8")
        proc = subprocess.run(
            [sys.executable, str(SCRIPT), str(path)],
            capture_output=True,
            text=True,
        )
        return proc.returncode, proc.stdout, proc.stderr


def entry(*langs):
    """Build a catalog entry whose localizations cover exactly `langs`."""
    return {
        "localizations": {
            lang: {"stringUnit": {"state": "translated", "value": lang}}
            for lang in langs
        }
    }


class CheckLocalizationTests(unittest.TestCase):

    def test_valid_catalog_exits_zero(self):
        catalog = {
            "sourceLanguage": "en",
            "strings": {"app.name": entry("en", "zh-Hans")},
        }
        rc, out, err = run_check_on_catalog(catalog)
        self.assertEqual(rc, 0, msg=err)
        self.assertIn("OK", out)

    def test_missing_language_pair_exits_one(self):
        catalog = {"strings": {"app.name": entry("en")}}
        rc, out, err = run_check_on_catalog(catalog)
        self.assertEqual(rc, 1)
        self.assertIn("missing zh-Hans localization for key: app.name", err)

    def test_missing_strings_block_exits_nonzero(self):
        rc, out, err = run_check_on_catalog({"sourceLanguage": "en", "version": "1.0"})
        self.assertNotEqual(rc, 0)
        self.assertIn("no 'strings' block", err)

    def test_empty_strings_block_exits_nonzero(self):
        rc, out, err = run_check_on_catalog({"strings": {}})
        self.assertNotEqual(rc, 0)
        self.assertIn("empty", err)

    def test_malformed_json_exits_nonzero_with_clean_message(self):
        rc, out, err = run_check_on_text('{"strings": {, broken')
        self.assertEqual(rc, 2)
        self.assertNotIn("Traceback", err)
        self.assertIn("not valid JSON", err)

    def test_non_utf8_catalog_exits_two_with_clean_message(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Localizable.xcstrings"
            path.write_bytes(b'{"strings": {"app.name": "\xff\xfe broken')
            proc = subprocess.run(
                [sys.executable, str(SCRIPT), str(path)],
                capture_output=True,
                text=True,
            )
        self.assertEqual(proc.returncode, 2)
        self.assertNotIn("Traceback", proc.stderr)
        self.assertIn("not valid UTF-8", proc.stderr)

    def test_missing_file_exits_nonzero_with_clean_message(self):
        proc = subprocess.run(
            [sys.executable, str(SCRIPT), "/nonexistent/Localizable.xcstrings"],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc.returncode, 2)
        self.assertNotIn("Traceback", proc.stderr)
        self.assertIn("not found", proc.stderr)

    def test_wrong_argument_count_is_usage_error(self):
        proc = subprocess.run([sys.executable, str(SCRIPT)], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 2)
        self.assertIn("usage:", proc.stderr)


if __name__ == "__main__":
    unittest.main()
