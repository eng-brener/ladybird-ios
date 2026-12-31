#!/bin/bash
# Builds the third-party libraries with vcpkg. Usage: build-deps.sh [device|simulator]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
case "${1:-device}" in
  device) TRIPLET=arm64-ios ;;
  simulator) TRIPLET=arm64-ios-simulator ;;
  *) echo "usage: $0 [device|simulator]" >&2; exit 2 ;;
esac
VCPKG="$ROOT/build/vcpkg"
BASELINE="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["builtin-baseline"])' "$ROOT/upstream/vcpkg.json")"
if [ ! -d "$VCPKG/.git" ]; then git clone https://github.com/microsoft/vcpkg.git "$VCPKG"; fi
if [ "$(git -C "$VCPKG" rev-parse HEAD)" != "$BASELINE" ] || [ ! -x "$VCPKG/vcpkg" ]; then
  git -C "$VCPKG" fetch -q origin
  git -C "$VCPKG" checkout -q "$BASELINE"
  "$VCPKG/bootstrap-vcpkg.sh" -disableMetrics
fi
python3 "$ROOT/scripts/gen-vcpkg-manifest.py" "$ROOT/upstream/vcpkg.json" "$ROOT/build/manifest/vcpkg.json"
export VCPKG_BINARY_SOURCES="clear;files,$ROOT/build/vcpkg-cache,readwrite"
export VCPKG_DOWNLOADS="$ROOT/build/vcpkg-downloads"
mkdir -p "$ROOT/build/vcpkg-cache" "$VCPKG_DOWNLOADS"
exec "$VCPKG/vcpkg" install --x-manifest-root="$ROOT/build/manifest" \
  --x-install-root="$ROOT/build/deps-$TRIPLET" \
  --triplet="$TRIPLET" --host-triplet=arm64-osx \
  --overlay-triplets="$ROOT/ios/vcpkg/triplets" \
  --overlay-ports="$ROOT/upstream/Meta/CMake/vcpkg/overlay-ports" \
  --disable-metrics --keep-going --allow-unsupported "${@:2}"
