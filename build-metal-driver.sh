#!/usr/bin/env bash
# Builds librexgpu-xenos-metal.dylib (Direct Metal driver from XeniOS commit 0761cac) for iOS arm64.
#
# Requires:
#   - Xcode 26+ (iPhoneOS SDK 26.0+)
#   - Patched ReXGlue 0.13.1 iOS runtime already built in local/rexglue-source/out/ios-arm64
#   - ReXGlue 0.13.1 macOS SDK extracted in local/rexglue-sdk/mac-arm64
#
# Output:
#   local/xenios-gpu/ios/librexgpu-xenos-metal.dylib

set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
LOCAL="$ROOT/local"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 8)}"
XENIOS_COMMIT="0761cac"
XENIOS_SRC="${XENIOS_SOURCE:-$LOCAL/XeniOS}"
XENIOS_HOST_BLD="$XENIOS_SRC/build-host"
XENIOS_IOS_BLD="${XENIOS_BUILD:-$XENIOS_SRC/ios-release-build}"
REXGLUE_SDK="${REXGLUE_SDK:-$LOCAL/rexglue-sdk/mac-arm64}"
REX_SRC="${REXGLUE_SOURCE:-$LOCAL/rexglue-source}"

IOS_SDK_VER="$(xcrun --sdk iphoneos --show-sdk-version)"
SDK_MAJOR="${IOS_SDK_VER%%.*}"
if [[ "$SDK_MAJOR" -lt 26 ]]; then
  echo "ERROR: Direct Metal (XeniOS) requires Xcode 26+ (iPhoneOS SDK 26.0+)."
  echo "Detected iPhoneOS SDK: $IOS_SDK_VER"
  echo "Options:"
  echo "  1. Update Xcode to Xcode 26+ on macOS, OR"
  echo "  2. Build with GitHub Actions (macos-26 runner) using .github/workflows/build-ios.yml, OR"
  echo "  3. Build with tuned Vulkan/MoltenVK + CPU cooling fixes: BUILD_METAL=0 ./build-ios-ipa.sh"
  exit 1
fi

echo "==> [Metal 1/4] Fetching XeniOS ($XENIOS_COMMIT) and submodules..."
if [[ ! -d "$XENIOS_SRC/.git" ]]; then
  git clone --filter=blob:none https://github.com/xenios-jp/XeniOS.git "$XENIOS_SRC"
fi
git -C "$XENIOS_SRC" fetch --depth 1 origin "$XENIOS_COMMIT" || true
git -C "$XENIOS_SRC" checkout "$XENIOS_COMMIT"
git -C "$XENIOS_SRC" submodule update --init --recursive --depth 1

echo "==> [Metal 2/4] Downloading Slang shader compiler & building host xenia-shader-cc..."
(cd "$XENIOS_SRC" && python3 xenia-build.py slang)

if [[ ! -x "$XENIOS_HOST_BLD/bin/macOS/xenia-shader-cc" ]]; then
  cmake -S "$XENIOS_SRC" -B "$XENIOS_HOST_BLD" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DXENIA_ENABLE_LTO=OFF \
    -DXENIA_BUILD_TESTS=OFF \
    -DXENIA_BUILD_MISC=OFF
  cmake --build "$XENIOS_HOST_BLD" --parallel "$JOBS" --target xenia-shader-cc
fi
SHADER_CC="$(find "$XENIOS_HOST_BLD" -type f -name xenia-shader-cc -perm -u+x | head -n 1)"
if [[ -z "$SHADER_CC" ]]; then
  echo "ERROR: Could not locate built xenia-shader-cc in $XENIOS_HOST_BLD"
  exit 1
fi
echo "Host shader compiler: $SHADER_CC"

echo "==> [Metal 3/4] Building XeniOS iOS arm64 Metal graphics static libraries..."
# XeniOS's cmake/ios/App.cmake checks these data paths at configure time even when we only build
# the Metal GPU static libraries (not xenia-app). Create lightweight placeholders if absent.
mkdir -p \
  "$XENIOS_SRC/build/data_repos/SDL_GameControllerDB" \
  "$XENIOS_SRC/build/data_repos/game-patches/patches" \
  "$XENIOS_SRC/build/data_repos/xenia-manager-database/data/game-compatibility" \
  "$XENIOS_SRC/build/data_repos/x360db"
touch "$XENIOS_SRC/build/data_repos/SDL_GameControllerDB/gamecontrollerdb.txt"
[[ -f "$XENIOS_SRC/build/data_repos/x360db/games.json" ]] || echo '[]' > "$XENIOS_SRC/build/data_repos/x360db/games.json"

# Ensure CMake 3.x script mode (-P) enables IN_LIST policy in shader_cache_version.cmake.
SCV="$XENIOS_SRC/src/xenia/gpu/metal/shader_cache_version.cmake"
if [[ -f "$SCV" ]] && ! grep -q "CMP0057" "$SCV"; then
  printf 'cmake_policy(SET CMP0057 NEW)\n%s\n' "$(cat "$SCV")" > "$SCV"
fi

cmake -S "$XENIOS_SRC" -B "$XENIOS_IOS_BLD" -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
  -DCMAKE_MACOSX_BUNDLE=OFF \
  -DCMAKE_BUILD_TYPE=Release \
  -DXENIA_ENABLE_LTO=OFF \
  -DXENIA_BUILD_TESTS=OFF \
  -DXENIA_BUILD_MISC=OFF \
  -DXENIA_BUILD_IOS_TRACE_APP=OFF \
  -DXENIA_IOS_HOST_SHADER_COMPILER="$SHADER_CC"

cmake --build "$XENIOS_IOS_BLD" --parallel "$JOBS" --target \
  xenia-ui-metal xenia-ui xenia-base xenia-gpu xenia-gpu-metal \
  spirv2air airbc mtlb glslang-spirv fmt snappy xxhash zlib-ng

echo "==> [Metal 4/4] Packaging librexgpu-xenos-metal.dylib..."
chmod +x "$ROOT/metal-driver/build-ios.sh"
XENIOS_SOURCE="$XENIOS_SRC" \
XENIOS_BUILD="$XENIOS_IOS_BLD" \
REXGLUE_SDK="$REXGLUE_SDK" \
REXGLUE_SOURCE="$REX_SRC" \
  "$ROOT/metal-driver/build-ios.sh"

echo "DONE! Direct Metal driver built at: $LOCAL/xenios-gpu/ios/librexgpu-xenos-metal.dylib"
