#!/usr/bin/env bash
# Build waxum (Rust WhatsApp API gateway) for the phone on this machine.
#
# Cross-compiles for aarch64-linux-android with the Android NDK (bionic).
#
# Source: submodules/waxum (git submodule)
# Output: .build/waxum-android/aarch64-linux-android/release/waxum
#
# Requires: rustup + cargo, Android NDK (ANDROID_NDK_HOME or
# ~/Android/Sdk/ndk/<latest>).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO_ROOT/submodules/waxum"
NDK="${ANDROID_NDK_HOME:-$(find "$HOME/Android/Sdk/ndk" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | sort -V | tail -1)}"
[[ -n "$NDK" && -d "$NDK" ]] || {
	echo "Android NDK not found (set ANDROID_NDK_HOME)" >&2
	exit 1
}
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
API="${ANDROID_API_LEVEL:-30}"
NDK_CC="$TOOLCHAIN/bin/aarch64-linux-android${API}-clang"
[[ -x "$NDK_CC" ]] || {
	echo "missing $NDK_CC" >&2
	exit 1
}
TARGET=aarch64-linux-android
TARGET_DIR="${WAXUM_TARGET_DIR:-$REPO_ROOT/.build/waxum-android}"

log() { printf '==> %s\n' "$*"; }

if ! grep -qx "$TARGET" <<<"$(rustup target list --installed)"; then
	log "adding rust target $TARGET"
	rustup target add "$TARGET"
fi

log "updating submodule"
git -C "$REPO_ROOT" submodule update --init --recursive submodules/waxum

log "building waxum for $TARGET (NDK $NDK, API $API)"
cd "$SRC"
CARGO_TARGET_DIR="$TARGET_DIR" \
	CARGO_BUILD_JOBS="${WAXUM_BUILD_JOBS:-2}" \
	CC_aarch64_linux_android="$NDK_CC" \
	CXX_aarch64_linux_android="$TOOLCHAIN/bin/aarch64-linux-android${API}-clang++" \
	AR_aarch64_linux_android="$TOOLCHAIN/bin/llvm-ar" \
	CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$NDK_CC" \
	CMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
	ANDROID_NDK_HOME="$NDK" \
	ANDROID_ABI=arm64-v8a \
	ANDROID_PLATFORM="android-$API" \
	cargo build --release --target "$TARGET"

git -C "$REPO_ROOT/submodules/waxum" describe --tags --always >"$TARGET_DIR/VERSION" 2>/dev/null || echo dev >"$TARGET_DIR/VERSION"
log "waxum version: $(cat "$TARGET_DIR/VERSION")"
log "built: $TARGET_DIR/$TARGET/release/waxum"
