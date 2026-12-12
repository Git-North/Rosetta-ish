#!/bin/sh
# Turns the Nix-built Mesa (KosmicKrisp) and Khronos Vulkan loader into one relocatable folder:
# libvulkan.1.dylib, libvulkan_kosmickrisp.dylib, every non-system dylib they need, and kosmickrisp_icd.json.
# Why: Nix store paths are baked into install names, so the files only run on this Mac until they are rewritten
# to @loader_path and re-signed; the same script is meant to run in GitHub Actions later.
# Usage: package.sh <mesa-out> <vulkan-loader-out> <dest-dir>   [Claude Sonnet 5.5, 2026-12-12]
set -eu

[ $# -eq 3 ] || { echo "usage: $0 <mesa-out> <vulkan-loader-out> <dest-dir>" >&2; exit 2; }
mesa=$1 loader=$2 dest=$3

# Starts from an empty folder so stale files from an earlier run cannot ride along.
rm -rf "$dest"
mkdir -p "$dest"

driver=$(find -L "$mesa/lib" -maxdepth 1 -name 'libvulkan_kosmickrisp.dylib' | head -n 1)
vkloader=$(find -L "$loader/lib" -maxdepth 1 -name 'libvulkan.1.dylib' | head -n 1)
[ -n "$driver" ] || { echo "no libvulkan_kosmickrisp.dylib under $mesa/lib" >&2; exit 1; }
[ -n "$vkloader" ] || { echo "no libvulkan.1.dylib under $loader/lib" >&2; exit 1; }

# Copies a library (following symlinks) under its own file name; `cp -L` makes a fresh inode, and the
# copy is made writable because store files are read-only and install_name_tool must rewrite them.
copy_in() {
  cp -L "$1" "$dest/$(basename "$1")"
  chmod u+w "$dest/$(basename "$1")"
}

copy_in "$driver"
copy_in "$vkloader"

# Pulls in every /nix/store dependency, repeatedly, until a pass finds nothing new (dependencies of
# dependencies). Why a loop and not recursion: plain POSIX sh, and the lists are short.
changed=1
while [ "$changed" -eq 1 ]; do
  changed=0
  for f in "$dest"/*.dylib; do
    for dep in $(otool -L "$f" | awk 'NR>1 {print $1}' | grep '^/nix/store/' || true); do
      [ -e "$dest/$(basename "$dep")" ] || { copy_in "$dep"; changed=1; }
    done
  done
done

# Rewrites each file's own install name and every /nix/store reference to @loader_path/<name>.
for f in "$dest"/*.dylib; do
  install_name_tool -id "@loader_path/$(basename "$f")" "$f"
  for dep in $(otool -L "$f" | awk 'NR>1 {print $1}' | grep '^/nix/store/' || true); do
    install_name_tool -change "$dep" "@loader_path/$(basename "$dep")" "$f"
  done
  # Nix adds rpaths into the store as well; drop them so nothing points outside this folder.
  for rp in $(otool -l "$f" | awk '/LC_RPATH/ {getline; getline; print $2}' | grep '^/nix/store/' || true); do
    install_name_tool -delete_rpath "$rp" "$f"
  done
  # Ad-hoc signature: install_name_tool invalidates the old one, and arm64-translated x86_64 code still needs one.
  codesign --force --sign - "$f"
done

# ICD manifest: take Mesa's own for api_version, point library_path at the sibling driver (relative paths
# resolve against the json's folder in the Khronos loader).
src_json=$(find "$mesa/share/vulkan/icd.d" -name 'kosmickrisp*icd*.json' | head -n 1)
[ -n "$src_json" ] || { echo "no kosmickrisp ICD json under $mesa/share/vulkan/icd.d" >&2; exit 1; }
api=$(sed -n 's/.*"api_version" *: *"\([^"]*\)".*/\1/p' "$src_json")
cat > "$dest/kosmickrisp_icd.json" <<JSON
{
  "file_format_version": "1.0.1",
  "ICD": {
    "library_path": "./libvulkan_kosmickrisp.dylib",
    "api_version": "$api"
  }
}
JSON

# Checks: nothing may still point at /nix/store, and every file must be x86_64 only.
bad=0
for f in "$dest"/*.dylib; do
  if otool -L "$f" | grep -q '/nix/store/'; then echo "store path left in $f" >&2; bad=1; fi
  if otool -l "$f" | grep -A2 LC_RPATH | grep -q '/nix/store/'; then echo "store rpath left in $f" >&2; bad=1; fi
  [ "$(lipo -archs "$f")" = x86_64 ] || { echo "$f is not x86_64 only: $(lipo -archs "$f")" >&2; bad=1; }
  codesign --verify "$f" || bad=1
done
[ "$bad" -eq 0 ] || exit 1
echo "packaged into $dest:"
ls -l "$dest"
