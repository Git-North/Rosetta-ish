#!/bin/sh
# Ships inside the Rosetta-ish disk image. Copies the app to /Applications, replacing an older copy, and removes
# macOS's quarantine flag, so the app opens without the System Settings "Open Anyway" step.
# Why a script: Rosetta-ish is not notarized, and the user asked for the xattr step to ship with the image.
# Named .command so Finder treats it as a Terminal script. The disk image tells people to drag it into Terminal: macOS blocks
# the first double-click like any unnotarized download (Open Anyway once), and Terminal skips that.
# [Claude Opus 5.5, 2026-12-13; hint changed by Claude Opus 5.6, 2026-12-23]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
app=/Applications/Rosetta-ish.app
if [ ! -d "$here/Rosetta-ish.app" ]; then
  echo "Rosetta-ish.app is not next to this script; run it from the Rosetta-ish disk image." >&2
  exit 1
fi
# By path: the executable inside is still called NotProtonApp.
if pgrep -qf "$app/Contents/MacOS/"; then
  echo "Rosetta-ish is running. Quit it, then run this again." >&2
  exit 1
fi
# Already dragged onto Applications: the same build is there, so only its quarantine flag is removed and the app is
# left as it is. Same build means the same signed executable and the same resource list (CodeResources holds a hash
# of every file in the app). Why: the user asked for the script to be safe after a drag and drop.
# [Claude Opus 5.5, 2026-12-13]
same_build() {
  cmp -s "$here/Rosetta-ish.app/Contents/MacOS/NotProtonApp" "$app/Contents/MacOS/NotProtonApp" \
    && cmp -s "$here/Rosetta-ish.app/Contents/_CodeSignature/CodeResources" "$app/Contents/_CodeSignature/CodeResources"
}
if [ -d "$app" ] && same_build; then
  xattr -dr com.apple.quarantine "$app"
  echo "This Rosetta-ish is already in Applications; it can open now. You can eject the disk image."
  exit 0
fi
# Copies with macOS's own rsync instead of rm -rf + ditto. Why: the user asked for it. -I rewrites every file,
# each to a temp name then renamed, so no signed binary is overwritten in place (the kernel would keep the old
# signature); --delete removes files the new build no longer has.
# [Claude Opus 5.5, 2026-12-13]
rsync -a -I --delete "$here/Rosetta-ish.app/" "$app/"
xattr -dr com.apple.quarantine "$app"
echo "Rosetta-ish is installed in Applications. You can eject the disk image now."
