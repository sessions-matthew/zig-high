#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPILER_DIR="$ROOT_DIR/compiler"
FORK_DIR="$COMPILER_DIR/zig-fork"
BUILD_DIR="$COMPILER_DIR/build/cmake"
OUT_DIR="$COMPILER_DIR/out"
PATCH_FILE="$COMPILER_DIR/patches/0001-zhigh-extensions.patch"
LOCAL_CACHE_REPO="${ZIG_LOCAL_CACHE_REPO:-$ROOT_DIR/../tmp/zig/.vcs/git-remote-cache}"

if ! command -v cmake >/dev/null 2>&1; then
    echo "error: cmake is required" >&2
    exit 1
fi
if ! command -v zig >/dev/null 2>&1; then
    echo "error: stock zig 0.17.0 is required on PATH to bootstrap Stage 3" >&2
    exit 1
fi

if [ ! -d "$FORK_DIR/.git" ]; then
    mkdir -p "$COMPILER_DIR"
    if [ -d "$LOCAL_CACHE_REPO" ]; then
        echo "Cloning Zig 0.17.0 from local mirror: $LOCAL_CACHE_REPO"
        git clone --branch 0.17.0 "$LOCAL_CACHE_REPO" "$FORK_DIR"
    else
        echo "Cloning Zig 0.17.0 from upstream..."
        git clone --branch 0.17.0 --depth 1 https://codeberg.org/ziglang/zig.git "$FORK_DIR"
    fi
    git -C "$FORK_DIR" checkout -b zhigh-0.17.0
fi

if [ -f "$PATCH_FILE" ] && [ -s "$PATCH_FILE" ]; then
    if git -C "$FORK_DIR" apply --check "$PATCH_FILE" 2>/dev/null; then
        echo "Applying $PATCH_FILE..."
        git -C "$FORK_DIR" apply "$PATCH_FILE"
    elif git -C "$FORK_DIR" apply --check --reverse "$PATCH_FILE" 2>/dev/null; then
        echo "Patch $PATCH_FILE is already applied cleanly."
    else
        echo "error: $PATCH_FILE does not apply cleanly and is not cleanly reversed in $FORK_DIR" >&2
        exit 1
    fi
fi

LLVM_PREFIX="${LLVM_PREFIX:-/opt/homebrew/opt/llvm@22}"
LLD_PREFIX="${LLD_PREFIX:-/opt/homebrew/opt/lld@22}"
ZSTD_PREFIX="${ZSTD_PREFIX:-/opt/homebrew/opt/zstd}"

cmake -S "$FORK_DIR" -B "$BUILD_DIR" \
    -DZIG_SHARED_LLVM=ON \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_PREFIX_PATH="${LLVM_PREFIX};${LLD_PREFIX};${ZSTD_PREFIX}"

cmake --build "$BUILD_DIR" --target zigcpp -j8

ZIG_LIB_DIR="$FORK_DIR/lib" zig build \
    --build-file "$FORK_DIR/build.zig" \
    --prefix "$OUT_DIR" \
    -Dno-lib \
    -Denable-llvm \
    -Dconfig_h="$BUILD_DIR/config.h" \
    -Dversion-string=0.17.0+zhigh

mkdir -p "$OUT_DIR/lib"
ln -sfn ../../zig-fork/lib "$OUT_DIR/lib/zig"

# Clear stale ZIR caches in the workspace since the version string stays 0.17.0+zhigh
rm -rf "$ROOT_DIR/.zig-cache/z"

echo "Built zig-high compiler fork:"
"$OUT_DIR/bin/zig" version
