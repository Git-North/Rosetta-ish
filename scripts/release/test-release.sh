#!/bin/sh
# Checks tap-version-ok.sh against small cask files. Why: a wrong answer either leaves the Homebrew cask with a stale
# checksum (brew install fails) or puts an older prototype back over a newer one. [Claude Opus 5.6, 2026-12-22]
# Usage: sh scripts/release/test-release.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

# check <what> <cask version> <release version> <wanted exit code>
check() {
  printf 'cask "x" do\n  version "%s"\n  sha256 "0"\n  url "https://example.invalid/#{version}"\nend\n' "$2" > "$work/x.rb"
  got=0
  sh "$here/tap-version-ok.sh" "$work/x.rb" "$3" > /dev/null 2>&1 || got=$?
  if [ "$got" = "$4" ]; then printf '  ok    %s\n' "$1"
  else printf '  FAIL  %s: want exit %s, got %s\n' "$1" "$4" "$got"; fails=$((fails + 1)); fi
}

check "a rebuild of the same version sets the cask again" 1.0.82-prototype 1.0.82-prototype 0
check "a newer version sets the cask" 1.0.82-prototype 1.0.83-prototype 0
check "an older version leaves the cask alone" 1.0.82-prototype 1.0.80-prototype 1
check "versions compare as numbers, newer" 1.0.9-prototype 1.0.10-prototype 0
check "versions compare as numbers, older" 1.0.10-prototype 1.0.9-prototype 1

# Errors must not look like "the cask is newer", which the workflow only warns about. [Claude Opus 5.6, 2026-12-22]
# refused <what> <cask file>
refused() {
  got=0
  sh "$here/tap-version-ok.sh" "$2" 1.0.0 > /dev/null 2>&1 || got=$?
  if [ "$got" = 2 ]; then printf '  ok    %s\n' "$1"
  else printf '  FAIL  %s: want exit 2, got %s\n' "$1" "$got"; fails=$((fails + 1)); fi
}
refused "a missing cask is an error" "$work/none.rb"
printf 'cask "x" do\nend\n' > "$work/x.rb"
refused "a cask without a version is an error" "$work/x.rb"

# publish.sh with a stand-in for gh that writes down each call and fails the first $FAIL uploads or creates. Why: a
# release that is deleted, or left half made, breaks every download link. [Claude Opus 5.6, 2026-12-22]
mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'GH'
#!/bin/sh
echo "$2" >> "$CALLS"
case "$2" in
  view) [ "$EXISTS" = 1 ] ;;
  upload | create) [ "$(grep -c "^$2\$" "$CALLS")" -gt "$FAIL" ] ;;
esac
GH
chmod +x "$work/bin/gh"
echo notes > "$work/notes.md"; echo image > "$work/a.dmg"
# published <what> <release exists> <failures> <wanted calls and exit code> [file]
published() {
  : > "$work/calls"
  got=0
  EXISTS=$2 FAIL=$3 CALLS="$work/calls" PUBLISH_WAIT=0 PATH="$work/bin:$PATH" \
    sh "$here/publish.sh" v1 1 "$work/notes.md" "$work/${5:-a.dmg}" > /dev/null 2>&1 || got=$?
  got="$(tr '\n' ' ' < "$work/calls")$got"
  if [ "$got" = "$4" ]; then printf '  ok    %s\n' "$1"
  else printf '  FAIL  %s: want [%s], got [%s]\n' "$1" "$4" "$got"; fails=$((fails + 1)); fi
}
published "a new version is created" 0 0 "view create 0"
published "a rebuild replaces the files and keeps the release" 1 0 "view upload edit 0"
published "a failed upload is tried again" 1 2 "view upload upload upload edit 0"
published "a failed create is tried again" 0 1 "view create create 0"
published "three failures stop the run and keep the release" 1 9 "view upload upload upload 1"
published "a missing file stops before GitHub is touched" 1 0 "2" none.dmg

[ "$fails" = 0 ] || { echo "$fails release script checks failed"; exit 1; }
echo "==> releasecheck: all release script checks passed"
