#!/usr/bin/env python3
"""Gives the fork its own visible name, Rosetta-ish, and can take it back off.

Why a script rather than edited sources: upstream keeps changing lines that say "Proton-ish". With the
rename undone before each upstream merge and redone after it (scripts/fork/sync-upstream.sh), those
lines never conflict. Modelled on upstream's scripts/rebrand_strings.py. [Claude Opus 5.5, 2026-12-11]

Usage: rename.py           apply the name
       rename.py --undo    put upstream's name back (exact inverse)
       rename.py --check   exit 1 if anything still needs renaming

Renamed: text in code (not comment lines), the string catalog's keys and values, the app's bundle name,
the bundle id (io.github.git-north.rosetta-ish, since 2026-12-13), the built .app and .zip names, the
update feed. Kept, because they are identifiers an installed copy depends on or credits to upstream: the
support folder, dylib and Steam tool ids (all "protonish"), the "Proton-ish Local Signing" keychain
certificate, the icon file names, and links (a "/" before the name). README, NOTICE, CHANGELOG and docs
are written by hand.
"""
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
OLD, NEW = "Proton-ish", "Rosetta-ish"
CATALOG = "app/Sources/NotProtonApp/Resources/Localization/Localizable.xcstrings"
CODE_DIRS = ("app/Sources", "app/Tests", "dylib")
CODE_EXT = (".swift", ".c", ".h", ".m", ".sh", ".js")
SKIP = {"dylib/tests/brandcheck.sh"}
# Whole-file literal swaps for build and release files: only the bundle and zip names change there
LITERAL = {
    "Makefile": [("Proton-ish.app", "Rosetta-ish.app"), ("Proton-ish.zip", "Rosetta-ish.zip")],
    ".github/workflows/app.yml": [("Proton-ish.app", "Rosetta-ish.app"), ("Proton-ish.zip", "Rosetta-ish.zip")],
    ".github/workflows/release.yml": [("Proton-ish.app", "Rosetta-ish.app"), ("Proton-ish.zip", "Rosetta-ish.zip")],
    "app/Info.plist": [
        ("<key>CFBundleName</key>\n\t<string>Proton-ish</string>", "<key>CFBundleName</key>\n\t<string>Rosetta-ish</string>"),
        # Why: the upstream feed would offer Proton-ish's releases and replace the fork
        ("github.com/MagnusPladsen/Proton-ish/releases", "github.com/Git-North/Rosetta-ish/releases"),
        # Why: a shared id made macOS treat Rosetta-ish and an installed Proton-ish as one app (settings,
        # privacy permissions, which one opens). Fork/OwnBundleID.swift copies the old settings once.
        # [Claude Opus 5.5, 2026-12-13]
        ("<string>com.magnuspladsen.protonish</string>", "<string>io.github.git-north.rosetta-ish</string>"),
    ],
}
LITERAL["Makefile"].append(
    ("defaults read com.magnuspladsen.protonish ", "defaults read io.github.git-north.rosetta-ish "))
# Comment lines per language. Why per language: "#" starts Swift's #expect and C's #define, which hold
# real strings; only shell treats it as a comment. [Claude Opus 5.5, 2026-12-11]
COMMENT = re.compile(r"^\s*(//|/\*|\*/|\*\s|\*$)")
SHELL_COMMENT = re.compile(r"^\s*#")


# The name as code text: not part of a path or link, a longer word, the icon file or the certificate.
# Lineage sentences ("X is a fork of Y", "a fork of Proton-ish") are left alone in both directions, so
# credits stay true. [Claude Opus 5.5, 2026-12-11]
def pattern(name):
    return re.compile(rf"(?<![/\w-])(?<!fork of ){re.escape(name)}(?![\w-]|\.icns|\.icon| Local Signing| is a fork of)")


def swap_code(text, frm, to, shell=False):
    pat = pattern(frm)
    comment = SHELL_COMMENT if shell else COMMENT
    return "".join(line if comment.match(line) else pat.sub(to, line) for line in text.splitlines(keepends=True))


# Catalog keys and values together, so keys keep matching the source strings; written in the format
# l10ncheck expects (same as upstream's rebrand_strings.py). [Claude Opus 5.5, 2026-12-11]
def swap_catalog(text, frm, to):
    pat = pattern(frm)
    data = json.loads(text)
    strings = {}
    for key, entry in data["strings"].items():
        # A lineage sentence's translations ("è un fork di", "的分支") are kept whole, like its English key
        if " is a fork of" in key:
            strings[key] = entry
            continue
        new_key = pat.sub(to, key)
        if new_key in strings:
            sys.exit(f"rename: two catalog keys become {new_key!r}")
        strings[new_key] = json.loads(pat.sub(to, json.dumps(entry, ensure_ascii=False)))
    data["strings"] = strings
    out = json.dumps(data, ensure_ascii=False, indent=2, separators=(",", " : "), sort_keys=True)
    return re.sub(r"^( *)(.*) : \{\}", lambda m: f"{m[1]}{m[2]} : {{\n\n{m[1]}}}", out, flags=re.M)


def tracked(*paths):
    out = subprocess.run(["git", "-C", str(ROOT), "ls-files", "--", *paths], capture_output=True, text=True, check=True)
    return out.stdout.split()


# Returns {path: new text} for every file the swap would change. [Claude Opus 5.5, 2026-12-11]
def plan(undo):
    frm, to = (NEW, OLD) if undo else (OLD, NEW)
    changes = {}
    for rel in tracked(*CODE_DIRS):
        if rel in SKIP or not rel.endswith(CODE_EXT):
            continue
        text = (ROOT / rel).read_text()
        new = swap_code(text, frm, to, shell=rel.endswith(".sh"))
        if new != text:
            changes[rel] = new
    text = (ROOT / CATALOG).read_text()
    new = swap_catalog(text, frm, to)
    if new != text:
        changes[CATALOG] = new
    for rel, pairs in LITERAL.items():
        text = new = (ROOT / rel).read_text()
        for a, b in pairs:
            new = new.replace(b, a) if undo else new.replace(a, b)
        if new != text:
            changes[rel] = new
    return changes


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode not in ("", "--undo", "--check"):
        sys.exit(__doc__)
    changes = plan(undo=mode == "--undo")
    if mode == "--check":
        for rel in sorted(changes):
            print(f"rename: {rel} still says {OLD}")
        sys.exit(1 if changes else 0)
    for rel, text in changes.items():
        (ROOT / rel).write_text(text)
    print(f"rename: {'undid' if mode else 'applied'} {NEW} in {len(changes)} files")


if __name__ == "__main__":
    main()
