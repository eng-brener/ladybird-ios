#!/bin/bash
# Builds the app. Usage: build.sh [device|simulator]
# For a device, this ends with an unsigned IPA in dist/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
case "${1:-device}" in
  device) TRIPLET=arm64-ios; SDK=iphoneos; RUST=aarch64-apple-ios ;;
  simulator) TRIPLET=arm64-ios-simulator; SDK=iphonesimulator; RUST=aarch64-apple-ios-sim ;;
  *) echo "usage: $0 [device|simulator]" >&2; exit 2 ;;
esac
TARGET_VERSION=17.4
DEPS="$ROOT/build/deps-$TRIPLET"
BUILD="$ROOT/build/$SDK"
[ -d "$DEPS/$TRIPLET/lib" ] || "$ROOT/scripts/build-deps.sh" "${1:-device}"

export PKG_CONFIG_PATH="$DEPS/$TRIPLET/lib/pkgconfig:$DEPS/$TRIPLET/share/pkgconfig"
export PKG_CONFIG_LIBDIR="$PKG_CONFIG_PATH"

# rustup looks for this file from the directory of the build, which is not in upstream/.
export RUSTUP_TOOLCHAIN="$(sed -n 's/^channel = "\(.*\)"/\1/p' "$ROOT/upstream/rust-toolchain.toml")"
rustup target add --toolchain "$RUSTUP_TOOLCHAIN" "$RUST" >/dev/null 2>&1 || true

VERSION="$(git -C "$ROOT/upstream" show -s --format=%cd --date=format:%Y.%m.%d HEAD)"
if [ ! -f "$BUILD/build.ninja" ] || [ -n "${RECONFIGURE:-}" ]; then
  cmake -S "$ROOT/upstream" -B "$BUILD" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_TOOLCHAIN_FILE="$ROOT/build/vcpkg/scripts/buildsystems/vcpkg.cmake" \
    -DVCPKG_MANIFEST_MODE=OFF -DVCPKG_INSTALLED_DIR="$DEPS" \
    -DVCPKG_TARGET_TRIPLET="$TRIPLET" -DVCPKG_HOST_TRIPLET=arm64-osx \
    -DVCPKG_OVERLAY_TRIPLETS="$ROOT/ios/vcpkg/triplets" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 \
    -DCMAKE_OSX_SYSROOT="$(xcrun --sdk "$SDK" --show-sdk-path)" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET="$TARGET_VERSION" \
    -DRUST_TARGET_TRIPLE="$RUST" \
    -DLADYBIRD_IOS_DIR="$ROOT/ios" -DLADYBIRD_IOS_VERSION="$VERSION" \
    -DLADYBIRD_CACHE_DIR="$ROOT/build/caches" \
    -DENABLE_JS_JIT=OFF -DENABLE_LADYBIRD_ALLOCATOR=OFF \
    -DLADYBIRD_ENABLE_UPDATE_CHECK=OFF -DLADYBIRD_ENABLE_SPARKLE=OFF \
    -DLADYBIRD_ENABLE_CPPTRACE=OFF -DLADYBIRD_CARGO_REPLAY=OFF \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF -DENABLE_INSTALL_HEADERS=OFF ${CMAKE_ARGS:-}
fi
ninja -C "$BUILD" ${JOBS:+-j$JOBS} LadybirdApp ${NINJA_ARGS:-}

if [ "$SDK" = iphoneos ]; then
  STAGE="$ROOT/build/ipa"
  rm -rf "$STAGE"; mkdir -p "$STAGE/Payload" "$ROOT/dist"
  cp -R "$BUILD/Ladybird.app" "$STAGE/Payload/"
  find "$STAGE/Payload" \( -name '*.dylib' -o -name Ladybird -type f \) -exec strip -x {} \; 2>/dev/null
  find "$STAGE/Payload" \( -name '*.dylib' -o -name Ladybird -type f \) -exec codesign --remove-signature {} \; 2>/dev/null || true
  # NB: Only an unsigned binary can be changed.
  python3 "$ROOT/scripts/erase-paths.py" "$STAGE/Payload" "$ROOT" "$HOME" "${CARGO_HOME:-$HOME/.cargo}"
  IPA="$ROOT/dist/Ladybird-$VERSION-unsigned.ipa"
  rm -f "$IPA"; (cd "$STAGE" && zip -qry "$IPA" Payload)
  echo "$IPA"
fi
