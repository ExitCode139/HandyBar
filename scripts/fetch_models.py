#!/usr/bin/env python3
"""Fetch bundled models from GitHub Releases into a build destination.

Usage: python3 Scripts/fetch_models.py --manifest <path> --dest <dir> [--tag <tag>]

For every `kind=bundled` manifest entry: if `<dest>/<fileName>.zip` is already
present and its SHA-256 matches the manifest, skip it; otherwise download
`https://github.com/ExitCode139/HandyBar/releases/download/<tag>/<fileName>.zip`,
verify its SHA-256 against the manifest, extract it into `<dest>`, and keep the
verified zip in `<dest>` as the cache marker for later skip runs.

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


def fetch_all(manifest_path, dest, tag):
    """Fetch, verify and extract every bundled entry; returns an exit code."""
    try:
        manifest = _load_manifest(manifest_path)
    except (OSError, ValueError) as e:  # json.JSONDecodeError ⊂ ValueError
        print("error: cannot read manifest {}: {}".format(manifest_path, e),
              file=sys.stderr)
        return 2

    try:
        dest.mkdir(parents=True, exist_ok=True)
    except OSError as e:
        print("error: cannot create destination {}: {}".format(dest, e),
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

        zip_path = dest / (file_name + ".zip")
        if not needs_fetch(zip_path, expected):
            print("skip (verified): {}".format(file_name))
            continue

        url = asset_url(tag, file_name)
        tmp_path = dest / (file_name + ".zip.download")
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
            with zipfile.ZipFile(tmp_path) as zf:
                zf.extractall(dest)
        except (zipfile.BadZipFile, OSError) as e:
            print("error: {} is not a usable zip: {}".format(file_name, e),
                  file=sys.stderr)
            _remove_quietly(tmp_path)
            return 1

        # Keep the verified zip as the skip marker for future runs.
        os.replace(tmp_path, zip_path)
        print("ok: {}".format(file_name))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="fetch_models.py",
        description="Fetch bundled models from GitHub Releases with SHA-256 verification.")
    parser.add_argument("--manifest", required=True,
                        help="path to ModelManifest.json")
    parser.add_argument("--dest", required=True,
                        help="destination directory (created if missing)")
    parser.add_argument("--tag", default=DEFAULT_TAG,
                        help="release tag (default: {})".format(DEFAULT_TAG))
    args = parser.parse_args(argv[1:] if argv is not None else None)
    try:
        return fetch_all(args.manifest, Path(args.dest), args.tag)
    except OSError as e:
        print("error: {}".format(e), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())