#!/bin/sh
# Publishes a release's files on GitHub, or replaces them when the tag already has a release. Why: the workflow deleted
# the old release before making the new one, so a failed upload left no release and a dead Homebrew download. Here the
# release stays, and a failed call is tried again. Needs gh with a token. [Claude Opus 5.6, 2026-12-22]
# Usage: publish.sh <tag> <title> <notes file> <file>...
set -eu
[ "$#" -ge 4 ] || { echo "usage: publish.sh <tag> <title> <notes file> <file>..." >&2; exit 2; }
tag=$1 title=$2 notes=$3
shift 3
# Checked before GitHub is touched: a missing file must not leave a release half replaced. [Claude Opus 5.6, 2026-12-22]
for f in "$notes" "$@"; do
  [ -s "$f" ] || { echo "publish.sh: $f is missing or empty" >&2; exit 2; }
done

# try <command>...: up to three times, as uploads from the runners fail now and then
try() {
  n=1
  until "$@"; do
    [ "$n" -lt 3 ] || return 1
    n=$((n + 1))
    sleep "${PUBLISH_WAIT:-15}"
  done
}

if gh release view "$tag" > /dev/null 2>&1; then
  try gh release upload "$tag" "$@" --clobber ||
    { echo "::error::$tag may lack a file now, run the workflow again"; exit 1; }
  try gh release edit "$tag" --title "$title" --notes-file "$notes" --prerelease
else
  # gh uploads to a draft first and publishes it last, so a failed try shows nothing to anyone
  try gh release create "$tag" "$@" --title "$title" --notes-file "$notes" --prerelease
fi
