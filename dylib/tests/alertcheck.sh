#!/bin/sh
# Checks that a launch which stops tells the player why, once, and stays quiet when it should. A failure here means
# a game that silently does not start, or a dialog nobody asked for. osascript is always replaced, so no test
# can show anything. [Claude Opus 5.6, 2026-12-22]
# Why the lint rules below are off: the code under test is loaded with eval, so shellcheck cannot see it use these.
# shellcheck disable=SC2034,SC2154,SC2329
set -e
SRC="${1:-$(dirname "$0")/../feats/compat_run.sh}"
[ -f "$SRC" ] || { echo "alertcheck: $SRC not present, skipped"; exit 0; }
T=$(mktemp -d)
trap 'rm -rf "${T:?}"' EXIT
fails=0
is() {
  if [ "$2" = "$3" ]; then printf '  ok    %s\n' "$1"
  else printf '  FAIL  %s\n         want [%s]\n         got  [%s]\n' "$1" "$2" "$3"; fails=$((fails + 1)); fi
}
cut_function() { sed -n "/^$1() {\$/,/^}\$/p" "$SRC"; }
functions=""
for name in show_alert alert_safe show_rebuild_failure rebuild_prefix refuse_without_rosetta refuse_without_aarchx \
  refuse_without_crossarch warn_without_d3dmetal prepare_prefix_directory; do
  body=$(cut_function "$name")
  [ -n "$body" ] || { echo "FAIL: $name not found in $SRC"; exit 1; }
  functions="$functions
$body"
done
early=$(sed -n '/^report_early_exit() {$/,/^trap report_early_exit EXIT$/p' "$SRC")
not_set_up=$(sed -n '/^stage_step="runner check"$/,/^fi$/p' "$SRC")
take_lock=$(sed -n '/^  stage_step="prefix lock"$/,/^  }$/p' "$SRC")
[ -n "$early" ] && [ -n "$not_set_up" ] && [ -n "$take_lock" ] || { echo "FAIL: launch steps not found in $SRC"; exit 1; }

# titles <shell code>: runs it as a launch and prints the title of each dialog or notification it asked for.
# Each run gets a new folder, so nothing has to be deleted in between.
titles() (
  R=$(mktemp -d "${T:?}/run.XXXXXX"); mkdir -p "$R/data"
  (
    set -e
    osascript() {
      if [ "$1" = - ]; then cat > /dev/null; echo "dialog: ${2##*/}" >> "$R/shown"
        [ "${choice-}" != cancel ] || return 1
      elif [ "$1" = -e ]; then echo notification >> "$R/shown"
      else sed -n 's/^display alert "\([^"]*\)".*/\1/p' >> "$R/shown"; fi
    }
    open() { :; }
    log="$R/log" verb=waitforexitandrun stage_step=startup np_support="$R/support" np_display="Test tool"
    STEAM_COMPAT_DATA_PATH="$R/data" WINEPREFIX="$R/data/pfx" CX_ROOT="$R/root" np_build=1
    np_runtime=whisky np_flavor=rosetta wine_unix="$R/root/lib/wine/x86_64-unix"
    eval "$early"
    eval "$functions"
    eval "$1"
  ) > /dev/null 2>&1 || true
  [ ! -f "$R/shown" ] || tr '\n' '|' < "$R/shown"
)

echo "== A launch that stops says why, once =="
is "a step that fails names itself" "Couldn't start the game|" "$(titles 'stage_step=fonts; false')"
is "a dialog already shown is not followed by another" "First|" "$(titles 'show_alert First x; exit 1')"
is "a normal end shows nothing" "" "$(titles 'exit 0')"
is "Steam's Stop shows nothing" "" "$(titles 'exit 143')"
is "a helper shows nothing" "" "$(titles 'verb=run; false')"
is "Cancel in the rebuild dialog shows nothing more" "dialog: Rebuild?|" "$(titles 'choice=cancel; rebuild_prefix "Rebuild?" text')"
is "a failed rebuild shows its own dialog only" "dialog: log|" "$(titles 'np_rebuilt=1; rebuild_prefix "Rebuild?" text')"

echo "== A Mac without the parts a game needs =="
is "no CrossOver copy" "CrossOver is not set up|" "$(titles "np_runtime=crossover; $not_set_up")"
for runtime in highball whisky metalsharp; do
  is "a missing $runtime build does not mention CrossOver" "This game's Wine is not installed|" "$(titles "np_runtime=$runtime; $not_set_up")"
done
rosetta='on_apple_silicon() { true; }; rosetta_runs() { false; }; '
is "no Rosetta" "Rosetta 2 is not installed|" "$(titles "$rosetta refuse_without_rosetta")"
is "no Rosetta, arm64 Wine" "" "$(titles "$rosetta wine_unix=/x/aarch64-unix; refuse_without_rosetta")"
is "no AArchX" "AArchX is not installed|" "$(titles "$rosetta np_flavor=aarchx; np_aarchx_ready=; refuse_without_rosetta; refuse_without_aarchx")"
is "no CrossArchitecture" "CrossArchitecture is not available|" "$(titles 'np_flavor=crossarch; np_crossarch_ready=; refuse_without_crossarch')"
# shellcheck disable=SC2016 # expanded inside titles
{
  is "D3DMetal chosen but not imported" "notification|" "$(titles 'CX_GRAPHICS_BACKEND=d3dmetal; warn_without_d3dmetal')"
  is "D3DMetal imported" "" "$(titles 'CX_GRAPHICS_BACKEND=d3dmetal; mkdir -p "$CX_ROOT/renderers/d3dmetal/external"; : > "$CX_ROOT/renderers/d3dmetal/external/libd3dshared.dylib"; warn_without_d3dmetal')"
  is "another renderer" "" "$(titles 'CX_GRAPHICS_BACKEND=dxvk; warn_without_d3dmetal')"
}

echo "== A prefix that is in use =="
is "a free prefix starts" "" "$(titles "$take_lock")"
is "a busy one says so" "This game's prefix is in use|" \
  "$(titles "/usr/bin/lockf -k \"\$STEAM_COMPAT_DATA_PATH/.notproton-prefix.lock\" sleep 3 & sleep 1; $take_lock")"
is "a folder that cannot be made stops at that step" "Couldn't start the game|" \
  "$(titles "STEAM_COMPAT_DATA_PATH=/dev/null/no; $take_lock")"

if [ "$fails" -eq 0 ]; then echo "==> alertcheck: a stopped launch says why, once"
else echo "==> alertcheck: $fails failed"; exit 1; fi
