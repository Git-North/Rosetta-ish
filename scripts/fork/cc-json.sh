#!/bin/sh
# Compiler wrapper for the SonarQube workflow: runs clang and has it write a
# compile_commands.json entry (-MJ) for every compile into $CC_JSON_DIR.
# Why: the Makefile calls $(CC) directly and has no compilation database
# option; a wrapper passed as CC= records it without touching the Makefile.
# Bear was the other option, but it is one more install and intercepts the
# whole make run. [Claude Opus 5.5, 2026-12-13]
set -eu
: "${CC_JSON_DIR:?set CC_JSON_DIR to the folder for the entries}"
mkdir -p "$CC_JSON_DIR"
entry=$(mktemp "$CC_JSON_DIR/cc.XXXXXXXX")
# Link-only calls write nothing to the file; merge-cc-json.py skips empty ones.
exec clang -MJ "$entry" "$@"
