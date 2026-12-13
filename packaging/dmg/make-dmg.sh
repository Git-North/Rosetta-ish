#!/bin/bash
# Builds the release disk image: Rosetta-ish.app, an Applications link, README.md and install.command, in a Finder window
# with the parchment background and drag hint from background.swift. Writes both an LZFSE and an LZMA image and
# keeps LZFSE unless LZMA is more than 7% smaller.
# Why a read-write image first: Finder can only store the window layout (.DS_Store) on a writable volume; the
# compressed images are converted from it afterwards. [Claude Opus 5.5, 2026-12-13]
#
# Usage: make-dmg.sh <Rosetta-ish.app> <README.md> <out.dmg> <work dir>
set -euo pipefail
app=$1 readme=$2 out=$3 work=$4
here=$(cd "$(dirname "$0")" && pwd)
volume=Rosetta-ish
rm -rf "$work"
mkdir -p "$work/stage/.background"

# Window content is 640x460 points; icon centres match background.swift.
swift "$here/background.swift" "$work"
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out "$work/stage/.background/background.tiff"
ditto "$app" "$work/stage/Rosetta-ish.app"
ln -s /Applications "$work/stage/Applications"
cp "$readme" "$work/stage/README.md"
cp "$here/install.command" "$work/stage/install.command"
chmod 755 "$work/stage/install.command"

# A volume of the same name would make Finder's "disk" lookup ambiguous.
if [ -e "/Volumes/$volume" ]; then
  echo "error: /Volumes/$volume is already mounted; eject it first" >&2
  exit 1
fi
hdiutil create -quiet -volname "$volume" -srcfolder "$work/stage" -fs HFS+ -format UDRW -ov "$work/rw.dmg"
device=$(hdiutil attach -readwrite -noverify -noautoopen "$work/rw.dmg" | awk '/Apple_HFS/ { print $1 }')
trap 'hdiutil detach -quiet -force "$device" 2>/dev/null || true' EXIT
# Finder lists a newly attached volume a moment later; asking before that fails with "Can't get disk" (-1728).
for _ in $(seq 1 30); do
  [ "$(osascript -e "tell application \"Finder\" to exists disk \"$volume\"")" = true ] && break
  sleep 1
done

# Same layout steps as the create-dmg tool. Bounds are the window frame, so the height adds the title bar.
osascript <<EOF
tell application "Finder"
  tell disk "$volume"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set pathbar visible of container window to false
    set bounds of container window to {200, 120, 840, 608}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 96
    set text size of opts to 13
    set shows icon preview of opts to false
    set background picture of opts to file ".background:background.tiff"
    set position of item "Rosetta-ish.app" of container window to {160, 150}
    set position of item "Applications" of container window to {480, 150}
    set position of item "README.md" of container window to {240, 360}
    set position of item "install.command" of container window to {400, 360}
    -- Set again last: Finder can grow the window while it lays out the icons.
    set bounds of container window to {200, 120, 840, 608}
    update without registering applications
    delay 2
    close
  end tell
end tell
EOF
# Finder writes .DS_Store lazily; wait for it before detaching.
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "/Volumes/$volume/.DS_Store" ] && break; sleep 1; done
[ -f "/Volumes/$volume/.DS_Store" ] || { echo "error: Finder did not save the window layout" >&2; exit 1; }
sync
hdiutil detach -quiet "$device"
trap - EXIT

hdiutil convert -quiet "$work/rw.dmg" -format ULFO -o "$work/lzfse.dmg"
hdiutil convert -quiet "$work/rw.dmg" -format ULMO -o "$work/lzma.dmg"
lzfse=$(stat -f %z "$work/lzfse.dmg")
lzma=$(stat -f %z "$work/lzma.dmg")
# LZMA's saving as a share of the LZFSE size, in tenths of a percent, so 70 means 7%.
saving=$(( (lzfse - lzma) * 1000 / lzfse ))
if [ "$saving" -gt 70 ]; then pick=lzma; else pick=lzfse; fi
echo "LZFSE $lzfse bytes, LZMA $lzma bytes, LZMA saves $((saving / 10)).$((saving % 10))%: using $pick"
mv "$work/$pick.dmg" "$out"
