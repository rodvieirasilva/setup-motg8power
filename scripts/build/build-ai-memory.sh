#!/usr/bin/env bash
# Build ai-memory (Rust long-term memory server for AI agents) for the phone.
#
# Cross-compiles for aarch64-linux-android with the Android NDK (bionic).
#
# Source: submodules/ai-memory (git submodule)
# Output: .build/ai-memory-android/aarch64-linux-android/release/ai-memory
#
# Requires: rustup + cargo, Android NDK (ANDROID_NDK_HOME or
# ~/Android/Sdk/ndk/<latest>).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO_ROOT/submodules/ai-memory"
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
TARGET_DIR="${AI_MEMORY_TARGET_DIR:-$REPO_ROOT/.build/ai-memory-android}"

log() { printf '==> %s\n' "$*"; }

if ! grep -qx "$TARGET" <<<"$(rustup target list --installed)"; then
	log "adding rust target $TARGET"
	rustup target add "$TARGET"
fi

log "updating submodule"
git -C "$REPO_ROOT" submodule update --init --recursive submodules/ai-memory

log "building ai-memory for $TARGET (NDK $NDK, API $API)"
cd "$SRC"
CARGO_TARGET_DIR="$TARGET_DIR" \
	CARGO_BUILD_JOBS="${AI_MEMORY_BUILD_JOBS:-4}" \
	CC_aarch64_linux_android="$NDK_CC" \
	CXX_aarch64_linux_android="$TOOLCHAIN/bin/aarch64-linux-android${API}-clang++" \
	AR_aarch64_linux_android="$TOOLCHAIN/bin/llvm-ar" \
	CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$NDK_CC" \
	CMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
	ANDROID_NDK_HOME="$NDK" \
	ANDROID_ABI=arm64-v8a \
	ANDROID_PLATFORM="android-$API" \
	cargo build --release --target "$TARGET" -p ai-memory-cli

git -C "$REPO_ROOT/submodules/ai-memory" describe --tags --always >"$TARGET_DIR/VERSION" 2>/dev/null || echo dev >"$TARGET_DIR/VERSION"
log "ai-memory version: $(cat "$TARGET_DIR/VERSION")"
log "built: $TARGET_DIR/$TARGET/release/ai-memory"
