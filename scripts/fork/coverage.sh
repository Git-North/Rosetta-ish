#!/bin/sh
# Runs all Swift tests with coverage and writes build/coverage.xml for SonarQube (sonar.coverageReportPaths). A failing
# test fails the script. Run from the repository root, after `make dobby`. [Claude Opus 5.6, 2026-12-23]
#
# The installer tests need the app's components. All are built here except the ones made in the Wine trees and the
# fonts, which take an hour without app.yml's caches; the tests only copy those, so short stand-ins take their place
# when they are missing. They are removed at the end, because `make app` keeps bridge files that are already staged and
# would ship them. [Claude Opus 5.6, 2026-12-23]
set -eu
payload=app/Sources/NotProtonApp/Resources/payload
standins=
clean() {
  for file in $standins; do rm -f "$file"; done
  rmdir build/fonts/alt build/fonts 2> /dev/null || true
}
trap clean EXIT
trap 'exit 130' HUP INT TERM
standin() {
  [ ! -e "$1" ] || return 0
  mkdir -p "$(dirname "$1")"
  echo "stand-in from scripts/fork/coverage.sh" > "$1"
  standins="$standins $1"
}
for name in steam.exe x86_64-windows-lsteamclient.dll x86_64-unix-lsteamclient.so aarch64-unix-lsteamclient.so \
  i386-windows-lsteamclient.dll; do
  standin "$payload/bridge/$name"
done
if [ ! -d build/fonts ]; then
  standin build/fonts/arial.ttf
  standin build/fonts/alt/arial.ttf
  standins="$standins $payload/fonts/arial.ttf $payload/fonts/alt/arial.ttf"
fi
make -s app-payload

(
  cd app
  swift build --build-tests --enable-code-coverage
  swift test --skip-build --enable-code-coverage --manifest-cache none --no-parallel
)

# The test products are found by name, as each build system of SwiftPM puts them elsewhere.
bin=$(swift build --package-path app --show-bin-path)
set --
for bundle in "$bin"/*.xctest; do
  binary="$bundle/Contents/MacOS/$(basename "$bundle" .xctest)"
  if [ $# = 0 ]; then set -- "$binary"; else set -- "$@" -object "$binary"; fi
done
[ $# -gt 0 ] || { echo "coverage: no test bundle in $bin" >&2; exit 1; }
mkdir -p build
xcrun llvm-profdata merge -sparse "$bin"/codecov/*.profraw -o build/coverage.profdata
xcrun llvm-cov export -format=lcov -instr-profile build/coverage.profdata "$@" > build/coverage.lcov
sh scripts/fork/coverage-to-sonar.sh . < build/coverage.lcov > build/coverage.xml
awk '/<lineToCover/ { all++ } /covered="true"/ { hit++ }
  END { if (!all) { print "coverage: the report is empty"; exit 1 }
        printf "coverage: %d of %d lines of the app (%.1f%%)\n", hit, all, 100 * hit / all }' build/coverage.xml
