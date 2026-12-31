#!/bin/bash
# Prepares upstream/ for a build: the pinned (or a newer) version of Ladybird with our changes on top.
#   sync.sh            the version that the repository pins
#   sync.sh --update   the newest version of upstream's master
#   sync.sh <commit>   that version
# It stops when upstream/ has edits that save-patches.sh has not saved, as they would be lost. FORCE=1 drops them.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
UP="$ROOT/upstream"
# NB: Only the first time, as this could move upstream/ to another version under edits that are not saved.
[ -e "$UP/.git" ] || git -C "$ROOT" submodule update --init --depth 1 upstream
PINNED="$(git -C "$ROOT" ls-files -s upstream | awk '{print $2}')"

# All files of upstream/ as they are now, as one hash.
tree() {
  local index; index="$(mktemp -d)"
  GIT_INDEX_FILE="$index/index" git -C "$UP" read-tree HEAD
  GIT_INDEX_FILE="$index/index" git -C "$UP" add -A
  GIT_INDEX_FILE="$index/index" git -C "$UP" write-tree
  rm -rf "$index"
}

# What the last run left. The patches cannot tell alone, as they come out different for another version of Ladybird.
SYNCED="$(git -C "$UP" rev-parse --absolute-git-dir)/ladybird-ios-synced-tree"
if [ -n "$(git -C "$UP" status --porcelain)" ] && [ -z "${FORCE:-}" ] && [ "$(tree)" != "$(cat "$SYNCED" 2>/dev/null)" ]; then
  NOW="$(mktemp -d)"
  if ! "$ROOT/scripts/save-patches.sh" "$NOW" >/dev/null || ! diff -rq "$ROOT/patches" "$NOW" >/dev/null; then
    echo "upstream/ has edits that are not in patches/. Save them with scripts/save-patches.sh, or drop them with FORCE=1." >&2
    exit 1
  fi
  rm -rf "$NOW"
fi

case "${1:-}" in
  --update) git -C "$UP" fetch --depth 1 origin master; TARGET="$(git -C "$UP" rev-parse FETCH_HEAD)" ;;
  "")
    TARGET="$PINNED"
    git -C "$UP" cat-file -e "$TARGET^{commit}" 2>/dev/null || git -C "$UP" fetch --depth 1 origin "$TARGET"
    ;;
  *) git -C "$UP" fetch --depth 1 origin "$1"; TARGET="$(git -C "$UP" rev-parse FETCH_HEAD)" ;;
esac
rm -f "$SYNCED"
git -C "$UP" reset --quiet --hard
git -C "$UP" clean --quiet -fd
git -C "$UP" checkout --quiet --detach "$TARGET"
echo "Ladybird $(git -C "$UP" show -s --format='%h (%cs)' HEAD)"

python3 "$ROOT/scripts/transform.py" "$UP"
# --3way wants the files as the transform leaves them in the index.
git -C "$UP" add -A
mkdir -p "$ROOT/build"
FAILED=()
for patch in "$ROOT/patches/"*.patch; do
  git -C "$UP" apply --3way --whitespace=nowarn "$patch" 2>"$ROOT/build/sync.log" || { cat "$ROOT/build/sync.log" >&2; FAILED+=("$(basename "$patch")"); }
done
git -C "$UP" reset --quiet
if [ ${#FAILED[@]} -gt 0 ]; then
  echo "These patches need a hand: ${FAILED[*]}" >&2
  echo "Fix the conflict markers in upstream/, run scripts/save-patches.sh, then build." >&2
  exit 1
fi
tree > "$SYNCED"
echo "All patches applied."
