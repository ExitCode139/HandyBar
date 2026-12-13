#!/usr/bin/env python3
"""Unit tests for scripts/fetch_models.py.

No test here touches the network: downloads are redirected to local
file:// URLs by patching `asset_url`. Skip-state (the verified zips) lives
OUTSIDE the bundle destination — tests pass an explicit --state dir (and
one pure test pins the default location).

Run with: python3 -m unittest discover -s Tests/Scripts
"""
import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"
REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(SCRIPTS))
import fetch_models  # noqa: E402

SCRIPT = SCRIPTS / "fetch_models.py"


def write_zip(zip_path, inner_name, content):
    """Create a zip at `zip_path` holding one file `inner_name`."""
    with zipfile.ZipFile(zip_path, "w") as zf:
        zf.writestr(inner_name, content)
    return zip_path


def write_manifest(manifest_path, entries):
    manifest_path.write_text(json.dumps({"version": 1, "models": entries}))
    return manifest_path


def bundled_entry(file_name="RealESRGAN_x4plus.mlmodelc", sha="0" * 64):
    return {
        "id": "x4plus",
        "fileName": file_name,
        "kind": "bundled",
        "precision": "fp16",
        "sha256": sha,
        "sizeBytes": 123,
        "sourceURL": "https://example.com/RealESRGAN_x4plus.pth",
        "license": "BSD-3",
    }


class FetchModelsPureFunctionTests(unittest.TestCase):

    def test_asset_url_points_at_release_asset(self):
        url = fetch_models.asset_url("models-v1", "RealESRGAN_x4plus.mlmodelc")
        self.assertEqual(
            url,
            "https://github.com/ExitCode139/HandyBar/releases/download/"
            "models-v1/RealESRGAN_x4plus.mlmodelc.zip",
        )

    def test_sha256_of_matches_known_vectors(self):
        with tempfile.TemporaryDirectory() as tmp:
            empty = Path(tmp) / "empty.bin"
            empty.write_bytes(b"")
            self.assertEqual(
                fetch_models.sha256_of(empty),
                "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            )
            abc = Path(tmp) / "abc.bin"
            abc.write_bytes(b"abc")
            self.assertEqual(
                fetch_models.sha256_of(abc),
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            )

    def test_needs_fetch_three_states(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / "model.mlmodelc.zip"
            expected = hashlib.sha256(b"good").hexdigest()
            # State 1: missing → fetch.
            self.assertTrue(fetch_models.needs_fetch(target, expected))
            # State 2: present but stale → fetch.
            target.write_bytes(b"stale")
            self.assertTrue(fetch_models.needs_fetch(target, expected))
            # State 3: present and valid → skip.
            target.write_bytes(b"good")
            self.assertFalse(fetch_models.needs_fetch(target, expected))

    def test_default_state_dir_is_repo_root_model_state(self):
        # Pure path computation; the directory itself is not created here.
        self.assertEqual(fetch_models.default_state_dir(),
                         REPO_ROOT / ".model-state")


class FetchModelsIntegrationTests(unittest.TestCase):

    def test_fetch_downloads_verifies_extracts_then_skips_on_rerun(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            dest = tmp / "Models"
            state = tmp / "state"
            file_name = "RealESRGAN_x4plus.mlmodelc"
            inner = file_name + "/weights.bin"
            zip_path = write_zip(tmp / (file_name + ".zip"), inner, b"model-bytes")
            sha = hashlib.sha256(zip_path.read_bytes()).hexdigest()
            manifest_path = write_manifest(
                tmp / "ModelManifest.json", [bundled_entry(file_name=file_name, sha=sha)])

            calls = []

            def fake_asset_url(tag, name):
                calls.append((tag, name))
                return zip_path.as_uri()

            with mock.patch.object(fetch_models, "asset_url", fake_asset_url):
                rc = fetch_models.main([
                    "fetch_models.py",
                    "--manifest", str(manifest_path),
                    "--dest", str(dest),
                    "--state", str(state),
                    "--tag", "models-v1",
                ])
            self.assertEqual(rc, 0)
            self.assertEqual(calls, [("models-v1", file_name)])
            # dest is bundle-pristine: ONLY the extracted artifact, no zips.
            self.assertEqual([p.name for p in dest.iterdir()], [file_name])
            self.assertTrue((dest / inner).is_file())
            self.assertEqual((dest / inner).read_bytes(), b"model-bytes")
            # The verified zip lives in the state dir (outside the bundle).
            self.assertEqual([p.name for p in state.iterdir()], [file_name + ".zip"])

            # Rerun: state marker present + hash matches → skip, no download.
            with mock.patch.object(fetch_models, "asset_url", fake_asset_url):
                rc = fetch_models.main([
                    "fetch_models.py",
                    "--manifest", str(manifest_path),
                    "--dest", str(dest),
                    "--state", str(state),
                ])
            self.assertEqual(rc, 0)
            self.assertEqual(len(calls), 1)  # no second download

    def test_fetch_hash_mismatch_exits_one_and_writes_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            dest = tmp / "Models"
            state = tmp / "state"
            file_name = "RealESRGAN_x4plus.mlmodelc"
            zip_path = write_zip(tmp / (file_name + ".zip"),
                                 file_name + "/weights.bin", b"model-bytes")
            # Manifest expects a different hash than the served zip has.
            manifest_path = write_manifest(
                tmp / "ModelManifest.json",
                [bundled_entry(file_name=file_name,
                               sha=hashlib.sha256(b"wrong-bytes").hexdigest())])

            with mock.patch.object(fetch_models, "asset_url",
                                   lambda tag, name: zip_path.as_uri()):
                rc = fetch_models.main([
                    "fetch_models.py",
                    "--manifest", str(manifest_path),
                    "--dest", str(dest),
                    "--state", str(state),
                ])
            self.assertEqual(rc, 1)
            # Nothing extracted into dest, no state marker, no tmp debris.
            self.assertEqual(list(dest.iterdir()), [])
            self.assertEqual(list(state.iterdir()), [])

    def test_download_kind_entries_are_skipped(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            dest = tmp / "Models"
            state = tmp / "state"
            entry = dict(bundled_entry(file_name="RealESRGAN_general_x4v3.mlmodelc"),
                         id="general-x4v3", kind="download")
            manifest_path = write_manifest(tmp / "ModelManifest.json", [entry])

            def forbidden(tag, name):
                raise AssertionError("download-kind entry must not be fetched")

            with mock.patch.object(fetch_models, "asset_url", forbidden):
                rc = fetch_models.main([
                    "fetch_models.py",
                    "--manifest", str(manifest_path),
                    "--dest", str(dest),
                    "--state", str(state),
                ])
            self.assertEqual(rc, 0)
            self.assertEqual(list(dest.iterdir()), [])

    def test_valid_state_with_empty_dest_reextracts_without_network(self):
        # Finding 2: the skip contract is "dest exists AND zip hash matches".
        # A valid state marker but a cleaned/empty dest must re-extract from the
        # state zip OFFLINE (no network) — not skip with an empty bundle dest.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            dest = tmp / "Models"
            state = tmp / "state"
            file_name = "RealESRGAN_x4plus.mlmodelc"
            inner = file_name + "/weights.bin"
            zip_path = write_zip(tmp / (file_name + ".zip"), inner, b"model-bytes")
            sha = hashlib.sha256(zip_path.read_bytes()).hexdigest()
            manifest_path = write_manifest(
                tmp / "ModelManifest.json", [bundled_entry(file_name=file_name, sha=sha)])
            # Pre-place a valid state marker; dest exists but is EMPTY.
            state.mkdir(parents=True)
            zip_path.rename(state / (file_name + ".zip"))
            dest.mkdir(parents=True)

            def forbidden(tag, name):
                raise AssertionError("must not download when the state marker is valid")

            with mock.patch.object(fetch_models, "asset_url", forbidden):
                rc = fetch_models.main([
                    "fetch_models.py",
                    "--manifest", str(manifest_path),
                    "--dest", str(dest),
                    "--state", str(state),
                ])
            self.assertEqual(rc, 0)
            # dest was re-populated from the state zip, offline.
            self.assertEqual([p.name for p in dest.iterdir()], [file_name])
            self.assertTrue((dest / inner).is_file())
            self.assertEqual((dest / inner).read_bytes(), b"model-bytes")


class FetchModelsCliTests(unittest.TestCase):

    def test_missing_required_args_is_usage_error(self):
        proc = subprocess.run([sys.executable, str(SCRIPT)],
                              capture_output=True, text=True)
        self.assertEqual(proc.returncode, 2)
        self.assertIn("usage:", proc.stderr)

    def test_missing_manifest_is_io_error(self):
        proc = subprocess.run(
            [sys.executable, str(SCRIPT),
             "--manifest", "/nonexistent/ModelManifest.json",
             "--dest", "/nonexistent-dest-dir"],
            capture_output=True, text=True)
        self.assertEqual(proc.returncode, 2)
        self.assertNotIn("Traceback", proc.stderr)


if __name__ == "__main__":
    unittest.main()