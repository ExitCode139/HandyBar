#!/usr/bin/env python3
"""Fetch bundled models from GitHub Releases into a build destination.

Usage: python3 Scripts/fetch_models.py --manifest <path> --dest <dir>
                                       [--state <dir>] [--tag <tag>]

For every `kind=bundled` manifest entry: skip ONLY when the state marker
`<state>/<fileName>.zip` is present with a matching SHA-256 AND the artifact
`<dest>/<fileName>` already exists. If the state marker is valid but the dest
artifact is missing (cleaned bundle), re-extract from the state zip offline.
Otherwise download
`https://github.com/ExitCode139/HandyBar/releases/download/<tag>/<fileName>.zip`,
verify its SHA-256 against the manifest, extract it into `<dest>` (clearing any
stale artifact from an older release first), and move the verified zip into
`<state>` as the marker for later skip runs.

`<dest>` is copied into the app bundle and must stay bundle-pristine: it
receives ONLY extracted artifacts — never zips or state files. The skip
state therefore lives outside dest; default `<repo-root>/.model-state`
(gitignored), overridable with --state (CI may point it at a cached path).

`kind=download` entries are the app's on-demand models; this script skips them.

Exit codes:
  0 — every bundled model is present and verified.
  1 — download or verification failure (hash mismatch, HTTP error, bad zip).
  2 — usage or I/O problem (bad arguments, missing/malformed manifest).
"""
import argparse
import hashlib
import json
import os
import shutil
import sys
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

RELEASE_BASE = "https://github.com/ExitCode139/HandyBar/releases/download"
DEFAULT_TAG = "models-v1"
CHUNK_SIZE = 1024 * 1024


def asset_url(tag, file_name):
    """Release asset URL for a manifest `file_name` (the `.zip` is appended)."""
    return "{}/{}/{}.zip".format(RELEASE_BASE, tag, file_name)


def sha256_of(path):
    """Lowercase hex SHA-256 of the file at `path` (streamed, chunk by chunk)."""
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(CHUNK_SIZE), b""):
            digest.update(chunk)
    return digest.hexdigest()


def needs_fetch(dest_path, expected_sha):
    """True if `dest_path` is missing or its SHA-256 differs from `expected_sha`."""
    if not Path(dest_path).is_file():
        return True
    return sha256_of(dest_path) != expected_sha.lower()


def download_to(url, dest_path):
    """Stream `url` into `dest_path` (urllib; also works for file:// URLs)."""
    with urllib.request.urlopen(url) as response, open(dest_path, "wb") as out:
        shutil.copyfileobj(response, out)


def _remove_quietly(path):
    try:
        os.remove(path)
    except OSError:
        pass


def _load_manifest(path):
    with open(path, encoding="utf-8") as f:
        manifest = json.load(f)
    if not isinstance(manifest, dict) or not isinstance(manifest.get("models"), list):
        raise ValueError("manifest must be a JSON object with a 'models' list")
    return manifest


def default_state_dir():
    """Default skip-state location: `<repo-root>/.model-state` (outside any
    bundle destination). Pure path computation; the directory is not created."""
    return Path(__file__).resolve().parents[1] / ".model-state"


def fetch_all(manifest_path, dest, tag, state_dir):
    """Fetch, verify and extract every bundled entry; returns an exit code."""
    try:
        manifest = _load_manifest(manifest_path)
    except (OSError, ValueError) as e:  # json.JSONDecodeError ⊂ ValueError
        print("error: cannot read manifest {}: {}".format(manifest_path, e),
              file=sys.stderr)
        return 2

    try:
        dest.mkdir(parents=True, exist_ok=True)
        state_dir.mkdir(parents=True, exist_ok=True)
    except OSError as e:
        print("error: cannot create destination/state directory: {}".format(e),
              file=sys.stderr)
        return 2

    for entry in manifest["models"]:
        if not isinstance(entry, dict):
            print("error: manifest entry is not a JSON object: {!r}".format(entry),
                  file=sys.stderr)
            return 2
        if entry.get("kind") != "bundled":
            print("skip (kind={}): {}".format(entry.get("kind"), entry.get("id", "?")))
            continue

        file_name = entry.get("fileName")
        expected = str(entry.get("sha256", "")).lower()
        if not file_name or not expected:
            print("error: manifest entry is missing fileName/sha256: {}".format(
                entry.get("id", "?")), file=sys.stderr)
            return 2

        state_zip = state_dir / (file_name + ".zip")
        dest_entry = dest / file_name

        if not needs_fetch(state_zip, expected):
            # State marker is valid. Skip ONLY if the bundle dest also has the
            # artifact (brief contract: "dest 已存在且 zip 哈希匹配").
            if dest_entry.exists():
                print("skip (verified): {}".format(file_name))
                continue
            # dest was cleaned but state is valid → re-extract from the state
            # zip offline (no network), clearing any stale entry first.
            print("re-extracting (state verified): {}".format(file_name))
            try:
                shutil.rmtree(dest_entry, ignore_errors=True)
                with zipfile.ZipFile(state_zip) as zf:
                    zf.extractall(dest)
            except (zipfile.BadZipFile, OSError) as e:
                print("error: cannot re-extract {} from state: {}".format(file_name, e),
                      file=sys.stderr)
                return 1
            print("ok: {}".format(file_name))
            continue

        # State marker missing/stale → download fresh.
        url = asset_url(tag, file_name)
        tmp_path = state_dir / (file_name + ".zip.download")
        print("fetching {} ...".format(url))
        try:
            download_to(url, tmp_path)
        except (urllib.error.URLError, OSError) as e:
            print("error: download failed for {}: {}".format(url, e),
                  file=sys.stderr)
            _remove_quietly(tmp_path)
            return 1

        actual = sha256_of(tmp_path)
        if actual != expected:
            print("error: SHA-256 mismatch for {}: expected {} got {}".format(
                file_name, expected, actual), file=sys.stderr)
            _remove_quietly(tmp_path)
            return 1

        try:
            # Clear any stale per-model dest entry (an older release) before
            # extracting fresh, so extractall does not overlay onto old files.
            shutil.rmtree(dest_entry, ignore_errors=True)
            with zipfile.ZipFile(tmp_path) as zf:
                zf.extractall(dest)
        except (zipfile.BadZipFile, OSError) as e:
            print("error: {} is not a usable zip: {}".format(file_name, e),
                  file=sys.stderr)
            _remove_quietly(tmp_path)
            return 1

        # Move the verified zip into the state dir (outside the bundle dest);
        # it becomes the skip marker for future runs.
        os.replace(tmp_path, state_zip)
        print("ok: {}".format(file_name))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="fetch_models.py",
        description="Fetch bundled models from GitHub Releases with SHA-256 verification.")
    parser.add_argument("--manifest", required=True,
                        help="path to ModelManifest.json")
    parser.add_argument("--dest", required=True,
                        help="destination directory for extracted artifacts "
                             "(bundle-pristine; created if missing)")
    parser.add_argument("--state", default=None,
                        help="skip-state directory for verified zips, OUTSIDE "
                             "the bundle dest (default: {})".format(default_state_dir()))
    parser.add_argument("--tag", default=DEFAULT_TAG,
                        help="release tag (default: {})".format(DEFAULT_TAG))
    args = parser.parse_args(argv[1:] if argv is not None else None)
    state_dir = Path(args.state) if args.state else default_state_dir()
    try:
        return fetch_all(args.manifest, Path(args.dest), args.tag, state_dir)
    except OSError as e:
        print("error: {}".format(e), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())