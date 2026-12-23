#!/bin/sh
# Checks the parts of the run script that rewrite a finished prefix: moving a linked prefix to another Wine's
# files, and moving a profile into steamuser when a rename fails. A failure here means a game's Windows files or
# saves can go missing. Runs the functions cut out of the script on scratch folders, no Wine.
# [Claude Opus 5.6, 2026-12-22]
# Why the lint rules below are off: the code under test is loaded with eval, so shellcheck cannot see it use these.
# shellcheck disable=SC2034,SC2154,SC2329
set -e
SRC="${1:-$(dirname "$0")/../feats/compat_run.sh}"
[ -f "$SRC" ] || { echo "prefixcheck: $SRC not present, skipped"; exit 0; }
T=$(mktemp -d)
trap 'chflags -R nouchg "$T" 2>/dev/null; rm -rf "$T"' EXIT
fails=0
is() {
  if [ "$2" = "$3" ]; then printf '  ok    %s\n' "$1"
  else printf '  FAIL  %s\n         want [%s]\n         got  [%s]\n' "$1" "$2" "$3"; fails=$((fails + 1)); fi
}
log="$T/log"; : > "$log"

linked=$(sed -n '/^# fork: linked prefixes, begin/,/^# fork: linked prefixes, end/p' "$SRC")
adopt=$(sed -n '/^adopt_mac_user_profile() {$/,/^}$/p' "$SRC")
[ -n "$linked" ] && [ -n "$adopt" ] || { echo "FAIL: functions not found in $SRC"; exit 1; }
eval "$linked"
eval "$adopt"

echo "== A linked prefix survives a move that is cut short =="
compat="$T/steamapps/compatdata"; template_cache="$compat/notproton-template"
runner_id=test-x86_64-unix; np_variant_key=""; template_dir="$template_cache/$runner_id"
tpl="$template_dir/pfx/drive_c/windows/system32"
WINEPREFIX="$compat/100/pfx"; sys="$WINEPREFIX/drive_c/windows/system32"
marker="$WINEPREFIX/.rosetta-ish-master"
mkdir -p "$tpl"
# wine_version <name>: a template and its master for that Wine
wine_version() {
  for dll in a b c; do echo "$dll $1" > "$tpl/$dll.dll"; done
  identity=$1; np_master_ensure
}
# The master each DLL is read from, or "gone" when a link leads nowhere
reads() { for dll in a b c; do cat "$sys/$dll.dll" 2>/dev/null || echo "$dll gone"; done | tr '\n' ' '; }
# Moves the prefix but fails after the first link, as a full disk or a kill would. The first link moved stays moved.
cut_short() (
  moved=0
  mv() { [ "$moved" -eq 0 ] || return 1; moved=1; command mv "$@"; }
  np_master_relink
)
fresh() { rm -rf "$compat/100"; mkdir -p "$WINEPREFIX"; np_master_seed_tree "$WINEPREFIX"; }

wine_version one; one=$np_master_id
fresh
is "a new prefix reads its master" "a one b one c one " "$(reads)"
wine_version two; two=$np_master_id
cut_short || true
is "a cut-short move leaves every file readable" 0 "$(reads | grep -c gone || true)"
is "and names both masters" "$one $two " "$(tr '\n' ' ' < "$marker")"
np_master_sweep
is "so the clean-up keeps both" 0 "$(reads | grep -c gone || true)"
wine_version three
np_master_relink && np_master_sweep
is "another Wine update moves every link" "a three b three c three " "$(reads)"
is "and the marker names only the new master" "$np_master_id" "$(cat "$marker")"
is "and the old masters are gone" "$np_master_id" "$(ls "$template_cache/masters")"

wine_version one; fresh
wine_version two; cut_short || true
wine_version one
np_master_relink && np_master_sweep
is "going back to the first Wine after a cut-short move works" "a one b one c one " "$(reads)"

mkdir -p "$WINEPREFIX/drive_c/game"; echo mine > "$T/mine.dll"
ln -s "$T/mine.dll" "$WINEPREFIX/drive_c/game/mine.dll"
rm -f "$sys/b.dll"; echo "installer" > "$sys/b.dll"
wine_version two; rm -f "$tpl/c.dll"; identity=four; np_master_ensure; np_master_relink && np_master_sweep
is "the game's own files and links stay, and a file the new Wine lacks becomes a copy" \
  "a two installer c one " "$(reads)"
is "a link to somewhere else is not touched" "$T/mine.dll" "$(readlink "$WINEPREFIX/drive_c/game/mine.dll")"
[ ! -L "$sys/c.dll" ] && echo changed > "$sys/c.dll" && is "and that copy can be written" changed "$(cat "$sys/c.dll")"

echo "== A failed rename never leaves a game without its save =="
old="$T/users/me"; profile="$T/users/steamuser"
saves() { rm -rf "$T/users"; mkdir -p "$old/AppData" "$profile/AppData"
  echo synced > "$profile/AppData/slot.sav"; touch -t 202601010000 "$profile/AppData/slot.sav"; echo played > "$old/AppData/slot.sav"; }
saves; adopt_mac_user_profile "$old" "$profile"
is "the newer save wins" played "$(cat "$profile/AppData/slot.sav")"
is "and the other is in BACKUP" synced "$(cat "$old BACKUP/AppData/slot.sav")"
saves
(mv() { case "$1" in "$old/AppData/slot.sav") return 1 ;; esac; command mv "$@"; }; adopt_mac_user_profile "$old" "$profile")
is "when it cannot move, the save in use is put back" synced "$(cat "$profile/AppData/slot.sav" 2>/dev/null || echo missing)"
is "and the newer one is in BACKUP" played "$(cat "$old BACKUP/AppData/slot.sav" 2>/dev/null || echo missing)"

if [ "$fails" -eq 0 ]; then echo "==> prefixcheck: linked files and saves survive cut-short moves"
else echo "==> prefixcheck: $fails failed"; exit 1; fi
