#!/bin/sh
# Says whether a release may set a Homebrew cask: yes (exit 0) unless the cask already has a newer version (exit 1).
# Why by version, not "is this commit still the head of main": a release build takes about 25 minutes, and when main
# moved meanwhile the release was replaced but the cask was left alone, so its checksum no longer matched the disk
# image and brew refused to install it. The same version must always be set again, since the image behind it is new.
# Release runs never overlap (the workflow's concurrency group), so the last one to publish also sets the cask last.
# [Claude Opus 5.6, 2026-12-22]
#
# Usage: tap-version-ok.sh <cask file> <version>
set -eu
[ $# -eq 2 ] || { echo "usage: tap-version-ok.sh <cask file> <version>" >&2; exit 2; }
file=$1 version=$2
# A missing cask or version line is an error (2), never a silent "newer". [Claude Opus 5.6, 2026-12-22]
[ -f "$file" ] || { echo "no cask at $file" >&2; exit 2; }
current=$(sed -n 's/^  version "\(.*\)"$/\1/p' "$file" | head -n 1)
[ -n "$current" ] || { echo "no version line in $file" >&2; exit 2; }
newest=$(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -n 1)
if [ "$newest" != "$version" ]; then
  echo "the cask has $current, newer than $version"
  exit 1
fi
