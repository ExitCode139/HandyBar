#!/usr/bin/env python3
"""Check that every key in a String Catalog has both required localizations.

Usage: python3 scripts/check_localization.py <path-to-Localizable.xcstrings>

Exits 0 when every key carries both `en` and `zh-Hans`; otherwise prints the
missing translations and exits 1.
"""
import json
import sys

REQUIRED_LANGUAGES = ("en", "zh-Hans")


def check(path: str) -> int:
    with open(path, encoding="utf-8") as f:
        catalog = json.load(f)

    strings = catalog.get("strings", {})
    missing = []
    for key, entry in strings.items():
        localizations = entry.get("localizations", {})
        for lang in REQUIRED_LANGUAGES:
            if lang not in localizations:
                missing.append((key, lang))

    if missing:
        for key, lang in missing:
            print(f"missing {lang} localization for key: {key}", file=sys.stderr)
        return 1

    print(f"OK: {len(strings)} key(s), all have {', '.join(REQUIRED_LANGUAGES)}")
    return 0


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <xcstrings-path>", file=sys.stderr)
        return 2
    return check(sys.argv[1])


if __name__ == "__main__":
    sys.exit(main())
