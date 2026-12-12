#!/usr/bin/env python3
"""Check that every key in a String Catalog has both required localizations.

Usage: python3 scripts/check_localization.py <path-to-Localizable.xcstrings>

Exit codes:
  0 — every key carries both `en` and `zh-Hans`.
  1 — catalog content problem: missing/empty `strings` block, or a key is
      missing a required localization (the missing pairs are printed).
  2 — usage or I/O problem: bad arguments, unreadable file, or malformed JSON
      (a clean error message is printed, never a raw traceback).
"""
import json
import sys

REQUIRED_LANGUAGES = ("en", "zh-Hans")


def check(path):
    try:
        with open(path, encoding="utf-8") as f:
            catalog = json.load(f)
    except FileNotFoundError:
        print("error: catalog not found: {}".format(path), file=sys.stderr)
        return 2
    except json.JSONDecodeError as e:
        print("error: {} is not valid JSON: {}".format(path, e), file=sys.stderr)
        return 2
    except UnicodeDecodeError as e:
        print("error: {} is not valid UTF-8: {}".format(path, e), file=sys.stderr)
        return 2
    except OSError as e:
        print("error: cannot read {}: {}".format(path, e), file=sys.stderr)
        return 2

    if not isinstance(catalog, dict):
        print("error: {} must contain a JSON object".format(path), file=sys.stderr)
        return 2

    strings = catalog.get("strings")
    if strings is None:
        print("error: {} has no 'strings' block".format(path), file=sys.stderr)
        return 1
    if not isinstance(strings, dict) or not strings:
        print("error: {} has an empty or invalid 'strings' block".format(path), file=sys.stderr)
        return 1

    missing = []
    for key, entry in strings.items():
        localizations = entry.get("localizations", {}) if isinstance(entry, dict) else {}
        for lang in REQUIRED_LANGUAGES:
            if lang not in localizations:
                missing.append((key, lang))

    if missing:
        for key, lang in missing:
            print("missing {} localization for key: {}".format(lang, key), file=sys.stderr)
        return 1

    print("OK: {} key(s), all have {}".format(len(strings), ", ".join(REQUIRED_LANGUAGES)))
    return 0


def main(argv=None):
    argv = sys.argv if argv is None else argv
    if len(argv) != 2:
        print("usage: {} <xcstrings-path>".format(argv[0]), file=sys.stderr)
        return 2
    return check(argv[1])


if __name__ == "__main__":
    sys.exit(main())
