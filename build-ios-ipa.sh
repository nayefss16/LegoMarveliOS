#!/usr/bin/env bash
# Builds LEGO Marvel Super Heroes (Xbox 360 static recompilation) into an unsigned iOS .ipa.
# Works on both Apple Silicon and Intel Macs (when local/generated/default is already present).
#
# Usage (from inside the LegoMarveliOS folder):
#   ./build-ios-ipa.sh
#   ./build-ios-ipa.sh /path/to/LegoMarvel.iso
#   ./build-ios-ipa.sh /path/to/default.xex

set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
LOCAL="$ROOT/local"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 8)}"
BUNDLE_ID="${BUNDLE_ID:-org.legomarvelrecomp.ios}"
BUILD_METAL="${BUILD_METAL:-auto}"

# Verify we are running inside the full LegoMarveliOS project folder
if [[ ! -f "$ROOT/stage.py" || ! -d "$ROOT/ios-app" || ! -d "$ROOT/runtime-patches" ]]; then
  echo "ERROR: Run this script from inside the full LegoMarveliOS folder (do not copy build-ios-ipa.sh alone)."
  exit 1
fi

# Verify required macOS build tools
for tool in xcodebuild xcrun cmake ninja python3 git curl unzip; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "ERROR: Missing required tool '$tool'."
    if [[ "$tool" == "cmake" || "$tool" == "ninja" ]]; then
      echo "Install with Homebrew:  brew install cmake ninja"
    elif [[ "$tool" == "xcodebuild" || "$tool" == "xcrun" ]]; then
      echo "Install Xcode from the Mac App Store and run:  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    fi
    exit 1
  fi
done

SOURCE_INPUT="${1:-$ROOT/assets/default.xex}"
if [[ ! -e "$SOURCE_INPUT" ]]; then
  echo "ERROR: Could not find $SOURCE_INPUT"
  echo "Provide path to LegoMarvel.iso or default.xex as the first argument."
  exit 1
fi

mkdir -p "$LOCAL"

echo "==> [1/6] Staging and verifying LEGO Marvel executable..."
python3 "$ROOT/stage.py" "$SOURCE_INPUT" --work-dir "$LOCAL"

echo "==> [2/6] Ensuring ReXGlue 0.13.1 macOS SDK..."
if [[ -z "${REXGLUE_SDK:-}" ]]; then
  REXGLUE_SDK="$LOCAL/rexglue-sdk/mac-arm64"
  if [[ ! -f "$REXGLUE_SDK/include/rex/ppc/context.h" ]]; then
    mkdir -p "$LOCAL/rexglue-sdk"
    curl -fL "https://github.com/rexglue/rexglue-sdk/releases/download/v0.13.1/rexglue-sdk-0.13.1-mac-arm64.zip" \
      -o "$LOCAL/rexglue-sdk-mac.zip"
    unzip -qo "$LOCAL/rexglue-sdk-mac.zip" -d "$LOCAL/rexglue-sdk"
    rm -f "$LOCAL/rexglue-sdk-mac.zip"
  fi
fi

echo "==> [3/6] Checking ReXGlue static recompilation & vexptefp fix..."
if [[ ! -f "$LOCAL/generated/default/sources.cmake" ]]; then
  (cd "$LOCAL" && "$REXGLUE_SDK/bin/rexglue" codegen legomarvel_manifest.toml)
else
  echo "Using pre-generated C++ in $LOCAL/generated/default"
fi
python3 "$ROOT/fix_generated.py" "$LOCAL/generated/default"

echo "==> [4/6] Ensuring MoltenVK 1.4.2 & building patched ReXGlue 0.13.1 iOS runtime..."
if [[ -z "${MOLTENVK_IOS:-}" ]]; then
  MVK_DIR="$LOCAL/moltenvk"
  MOLTENVK_IOS="$(find "$MVK_DIR" -path '*/ios-arm64/libMoltenVK.a' 2>/dev/null | head -n 1 || true)"
  if [[ -z "$MOLTENVK_IOS" || ! -f "$MOLTENVK_IOS" ]]; then
    mkdir -p "$MVK_DIR"
    curl -fL "https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-ios.tar" \
      -o "$LOCAL/MoltenVK-ios.tar"
    tar -xf "$LOCAL/MoltenVK-ios.tar" -C "$MVK_DIR"
    rm -f "$LOCAL/MoltenVK-ios.tar"
    MOLTENVK_IOS="$(find "$MVK_DIR" -path '*/ios-arm64/libMoltenVK.a' | head -n 1)"
  fi
fi
echo "Using MoltenVK: $MOLTENVK_IOS"

REX_SRC="$LOCAL/rexglue-source"
if [[ ! -d "$REX_SRC/.git" ]]; then
  git clone --branch v0.13.1 --depth 1 --recurse-submodules --shallow-submodules \
    https://github.com/rexglue/rexglue-sdk.git "$REX_SRC"
  for patch in "$ROOT"/runtime-patches/*.patch; do
    echo "Applying $(basename "$patch")..."
    git -C "$REX_SRC" apply "$patch"
  done
fi

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_SDK_VER="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "Using iPhoneOS SDK $IOS_SDK_VER at $IOS_SDK"

cmake -S "$REX_SRC" -B "$REX_SRC/out/build/ios-arm64" -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 \
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
  -DCMAKE_MACOSX_BUNDLE=OFF \
  -DCMAKE_BUILD_TYPE=Release \
  -DREXGLUE_BUILD_TESTS=OFF \
  -DREXGLUE_ENABLE_TRACY=OFF \
  -DIconv_IS_BUILT_IN=OFF \
  -DIconv_LIBRARY="$IOS_SDK/usr/lib/libiconv.tbd" \
  -DREXGLUE_IOS_MOLTENVK_LIBRARY="$MOLTENVK_IOS"

cmake --build "$REX_SRC/out/build/ios-arm64" --parallel "$JOBS" --target \
  rexapp rexxam rexxbdm rexfilesystem rexapu rexhid rexui rexgpu-xenos-vulkan \
  rexapu-sdl3 rexhid-sdl3 rexui-sdl3

METAL_FLAG=""
SDK_MAJOR="${IOS_SDK_VER%%.*}"
if [[ "$BUILD_METAL" == "1" || ( "$BUILD_METAL" == "auto" && "$SDK_MAJOR" -ge 26 ) ]]; then
  echo "==> [5/6] Building Direct Metal driver (XeniOS commit 0761cac)..."
  METAL_DYLIB="$LOCAL/xenios-gpu/ios/librexgpu-xenos-metal.dylib"
  if [[ ! -f "$METAL_DYLIB" ]]; then
    chmod +x "$ROOT/build-metal-driver.sh"
    JOBS="$JOBS" REXGLUE_SDK="$REXGLUE_SDK" REXGLUE_SOURCE="$REX_SRC" \
      "$ROOT/build-metal-driver.sh"
  else
    echo "Using existing Direct Metal driver: $METAL_DYLIB"
  fi
  METAL_FLAG="-DLEGOMARVEL_METAL_DRIVER=$METAL_DYLIB"
else
  echo "==> [5/6] Using Vulkan/MoltenVK graphics driver (iOS SDK $IOS_SDK_VER)."
fi

echo "==> [6/6] Compiling LEGO Marvel ARM64 CPU & packaging unsigned .ipa..."
CMAKE_ARGS=(
  -S "$ROOT/ios-app"
  -B "$LOCAL/build-ios"
  -G Ninja
  -DCMAKE_SYSTEM_NAME=iOS
  -DCMAKE_OSX_SYSROOT=iphoneos
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0
  -DCMAKE_BUILD_TYPE=Release
  -DREXGLUE_RECOMP_OPTIMIZATION="${RECOMP_OPT:-O2}"
  -DREXGLUE_SDK="$REXGLUE_SDK"
  -DREXGLUE_IOS_SOURCE="$REX_SRC"
  -DLEGOMARVEL_BUNDLE_IDENTIFIER="$BUNDLE_ID"
  -DLEGOMARVEL_APP_ICON_ASSETS="$ROOT/ios-app/AppIcon.xcassets"
)
if [[ -n "$METAL_FLAG" ]]; then
  CMAKE_ARGS+=("$METAL_FLAG")
fi

cmake "${CMAKE_ARGS[@]}"
cmake --build "$LOCAL/build-ios" --parallel "$JOBS"

IPA_STAGE="$LOCAL/ipa-stage"
rm -rf "$IPA_STAGE"
mkdir -p "$IPA_STAGE/Payload"
cp -R "$LOCAL/build-ios/legomarvel.app" "$IPA_STAGE/Payload/legomarvel.app"
IPA_OUT="$LOCAL/LegoMarvel-iOS-unsigned.ipa"
rm -f "$IPA_OUT"
(cd "$IPA_STAGE" && zip -qr "$IPA_OUT" Payload)

echo ""
echo "DONE! Unsigned IPA created at:"
echo "  $IPA_OUT"
echo "Sign/sideload with SideStore, AltStore, Sideloadly, Feather, or TrollStore."
