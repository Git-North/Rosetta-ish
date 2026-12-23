#!/bin/sh
# Checks coverage-to-sonar.sh on a made-up report. If it fails, SonarQube gets wrong coverage: lines of other folders,
# comments counted as covered, or an uncovered line shown as covered. [Claude Opus 5.6, 2026-12-23]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
work=$(cd "$work" && pwd -P)
mkdir -p "$work/app/Sources/A" "$work/app/Tests"
printf 'func a() {\n    // a comment\n\n    b()\n    c() // with code\n}\n' > "$work/app/Sources/A/x&y.swift"
printf 'test\n' > "$work/app/Tests/t.swift"
cat > "$work/in" <<LCOV
SF:$work/app/Tests/t.swift
DA:1,5
end_of_record
SF:$work/app/Sources/A/x&y.swift
DA:1,2
DA:2,2
DA:3,2
DA:4,0
DA:5,12
DA:99,1
end_of_record
LCOV
cat > "$work/want" <<'XML'
<coverage version="1">
  <file path="app/Sources/A/x&amp;y.swift">
    <lineToCover lineNumber="1" covered="true"/>
    <lineToCover lineNumber="4" covered="false"/>
    <lineToCover lineNumber="5" covered="true"/>
  </file>
</coverage>
XML
sh "$here/coverage-to-sonar.sh" "$work" < "$work/in" > "$work/got"
diff "$work/want" "$work/got" || { echo "FAIL: coverage-to-sonar.sh"; exit 1; }
echo "==> coverage-to-sonar: the report is converted as expected"
