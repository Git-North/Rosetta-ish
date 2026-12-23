#!/bin/sh
# Turns llvm-cov's lcov report (stdin) into SonarQube's generic coverage format (stdout), for the files under
# app/Sources. Why: SonarQube reads no Swift coverage format itself, and its own example converter needs an xcresult,
# which `swift test` doesn't make. Blank and comment-only lines are left out: llvm-cov gives them the count of the code
# around them, and they would raise the figure without a test behind them. [Claude Opus 5.6, 2026-12-23]
#
# Usage: coverage-to-sonar.sh <repository root> < coverage.lcov > coverage.xml
set -eu
root=$(cd "$1" && pwd -P)
awk -v root="$root/" '
  function xml(s) { gsub(/&/, "\\&amp;", s); gsub(/</, "\\&lt;", s); gsub(/"/, "\\&quot;", s); return s }
  BEGIN { print "<coverage version=\"1\">" }
  /^SF:/ {
    file = substr($0, 4)
    keep = index(file, root "app/Sources/") == 1
    if (!keep) next
    n = 0
    split("", source)
    while ((getline line < file) > 0) source[++n] = line
    close(file)
    printf "  <file path=\"%s\">\n", xml(substr(file, length(root) + 1))
  }
  /^DA:/ && keep {
    split(substr($0, 4), hit, ",")
    if (hit[1] > n || source[hit[1]] ~ /^[ \t]*(\/\/.*)?$/) next
    printf "    <lineToCover lineNumber=\"%d\" covered=\"%s\"/>\n", hit[1], (hit[2] > 0 ? "true" : "false")
  }
  /^end_of_record/ && keep { print "  </file>" }
  END { print "</coverage>" }'
