#!/usr/bin/env python3
"""Merges the -MJ entries written by cc-json.sh into one compile_commands.json.

Why: clang -MJ writes one JSON object per compile, each ending in ",", not a
valid file on its own. The SonarQube C/C++ analyzer needs a single array.
A later compile of the same file replaces the earlier entry, so each source
has one entry. [Claude Opus 5.5, 2026-12-13]

Usage: merge-cc-json.py <entries dir> <output file>
"""
import json
import os
import sys


def main() -> int:
    entries_dir, out_path = sys.argv[1], sys.argv[2]
    by_file = {}
    for name in sorted(os.listdir(entries_dir)):
        with open(os.path.join(entries_dir, name), encoding="utf-8") as f:
            text = f.read().strip().rstrip(",")
        if not text:
            continue  # a link-only call
        for line in text.splitlines():
            line = line.strip().rstrip(",")
            if line:
                entry = json.loads(line)
                key = os.path.normpath(os.path.join(entry["directory"], entry["file"]))
                by_file[key] = entry
    if not by_file:
        print("no compile commands were recorded", file=sys.stderr)
        return 1
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(list(by_file.values()), f, indent=1)
    print(f"{len(by_file)} compile commands in {out_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
