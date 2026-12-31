#!/bin/bash
# Saves what was edited by hand in upstream/ to patches/, one patch per top-level area, without what transform.py does.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
UP="$ROOT/upstream"
OUT="${1:-$ROOT/patches}" # another directory only to compare
TMP="$(mktemp -d)"
trap 'git -C "$UP" worktree remove --force "$TMP/base" 2>/dev/null || true; rm -rf "$TMP"' EXIT

# What transform.py alone makes of upstream, as a tree to compare with. Nothing is committed in the submodule.
git -C "$UP" worktree add --quiet --detach "$TMP/base" HEAD
python3 "$ROOT/scripts/transform.py" "$TMP/base" >/dev/null
git -C "$TMP/base" add -A
BASE="$(git -C "$TMP/base" write-tree)"
GIT_INDEX_FILE="$TMP/index" git -C "$UP" read-tree HEAD
GIT_INDEX_FILE="$TMP/index" git -C "$UP" add -A
OURS="$(GIT_INDEX_FILE="$TMP/index" git -C "$UP" write-tree)"

rm -rf "$TMP/patches"; mkdir "$TMP/patches"
git -C "$UP" diff --name-only "$BASE" "$OURS" | awk -F/ '
  NF == 1 { print "root"; next }
  $1 == "Libraries" || $1 == "Services" || $1 == "UI" { print $1 "/" $2; next }
  { print $1 }' | sort -u | while read -r area; do
  if [ "$area" = root ]; then paths=(":(glob)*"); else paths=("$area"); fi
  git -C "$UP" diff --binary --full-index "$BASE" "$OURS" -- "${paths[@]}" > "$TMP/patches/${area//\//-}.patch"
done
if grep -qE '^\+(<<<<<<<|>>>>>>>) ' "$TMP/patches/"*.patch; then
  echo "upstream/ still has conflict markers; nothing was saved." >&2
  exit 1
fi
mkdir -p "$OUT"
rm -f "$OUT/"*.patch
cp "$TMP/patches/"*.patch "$OUT/"
ls "$OUT"
