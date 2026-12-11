#!/bin/sh
# Merges upstream Proton-ish into the current branch so that only real fork hooks can conflict.
# How: in a temporary worktree the Rosetta-ish rename is undone, upstream is merged, the rename is
# redone, and the result becomes one merge commit (parents: this branch, upstream) on this branch.
# Why: upstream edits many lines that carry the name; with the name taken off first, those merge
# cleanly. The checkout itself never switches branch. [Claude Opus 5.5, 2026-12-11]
#
# Usage: scripts/fork/sync-upstream.sh [remote/branch]     default: upstream/main, else origin/main
#        scripts/fork/sync-upstream.sh --continue          after resolving conflicts in the worktree
set -eu

top=$(git rev-parse --show-toplevel)
cd "$top"
state="$(git rev-parse --git-dir)/fork-sync"
work="$top/../$(basename "$top")-fork-sync"

die() { echo "sync-upstream: $*" >&2; exit 1; }

# Finishes from the worktree: redo the rename, commit there, then put that tree on this branch as a
# merge of this branch and upstream. [Claude Opus 5.5, 2026-12-11]
finish() {
    base=$(sed -n 1p "$state"); them=$(sed -n 2p "$state"); ref=$(sed -n 3p "$state")
    [ "$(git rev-parse HEAD)" = "$base" ] || die "this branch moved since the sync started; start again"
    ( cd "$work"
      [ -z "$(git diff --name-only --diff-filter=U)" ] || die "conflicts remain in $work"
      if [ -f "$(git rev-parse --git-dir)/MERGE_HEAD" ]; then git commit -q --no-edit; fi
      python3 -I scripts/fork/rename.py
      git add -A && git commit -q -m "fork: redo the Rosetta-ish rename" || true )
    tree=$(git -C "$work" rev-parse 'HEAD^{tree}')
    msg="Merge $ref ($(git describe --tags --always "$them")) into $(git rev-parse --abbrev-ref HEAD)"
    commit=$(printf '%s\n\nMerged with scripts/fork/sync-upstream.sh: rename undone, upstream merged, rename redone.\n' "$msg" \
        | git commit-tree "$tree" -p "$base" -p "$them")
    git merge -q --ff-only "$commit"
    git worktree remove --force "$work"
    rm -f "$state"
    echo "sync-upstream: $msg"
    echo "sync-upstream: now build and run the checks in docs/FORK-RUNNERS.md section 9"
}

if [ "${1-}" = --continue ]; then
    [ -f "$state" ] || die "no sync in progress"
    finish
    exit 0
fi

[ ! -f "$state" ] || die "a sync is in progress: resolve it in $work, then run with --continue"
[ -z "$(git status --porcelain --untracked-files=no)" ] || die "commit or stash your changes first"
ref=${1:-}
if [ -z "$ref" ]; then
    if git remote | grep -qx upstream; then ref=upstream/main; else ref=origin/main; fi
fi
git fetch -q "${ref%%/*}"
them=$(git rev-parse "$ref")
base=$(git rev-parse HEAD)
if git merge-base --is-ancestor "$them" "$base"; then echo "sync-upstream: already up to date with $ref"; exit 0; fi
printf '%s\n%s\n%s\n' "$base" "$them" "$ref" > "$state"

git worktree add -q --detach "$work" "$base"
( cd "$work"
  python3 -I scripts/fork/rename.py --undo
  git add -A && git commit -q -m "fork: undo the Rosetta-ish rename for the merge" || true
  git merge -q --no-ff --no-edit "$them" ) || {
    echo "sync-upstream: conflicts to resolve in $work (these are fork hooks, see FORK-RUNNERS.md section 10)." >&2
    echo "sync-upstream: resolve and 'git add' them there, then run: scripts/fork/sync-upstream.sh --continue" >&2
    exit 1
}
finish
