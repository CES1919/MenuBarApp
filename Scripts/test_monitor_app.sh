#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/menubarapp-tests.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT

SDK_FLAGS=()
CLT_265_SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
if [[ -d "$CLT_265_SDK" ]]; then
    export SDKROOT="$CLT_265_SDK"
    SDK_FLAGS=(-sdk "$CLT_265_SDK")
fi

SCRATCH_PATH="$REPO_ROOT/build/clt-spm"
swift build --scratch-path "$SCRATCH_PATH"
BIN_DIR="$(swift build --scratch-path "$SCRATCH_PATH" --show-bin-path)"
ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macos14.0"

SOURCES=()
while IFS= read -r file; do
    SOURCES+=("$file")
done < <(find "$REPO_ROOT/App" -name '*.swift' | sort)

LIB_FLAGS=()
for lib in ProcexpModel ProcexpGraphs ProcexpNetwork ProcexpSampling; do
    LIB_FLAGS+=("$BIN_DIR/lib${lib}.a")
done

MODULE_INCLUDE_FLAGS=(-I "$BIN_DIR")
if [[ -d "$BIN_DIR/Modules" ]]; then
    MODULE_INCLUDE_FLAGS+=(-I "$BIN_DIR/Modules")
fi

xcrun swiftc \
    "${SDK_FLAGS[@]}" \
    -target "$TARGET" \
    -emit-library \
    -emit-module \
    -emit-module-path "$TEST_DIR/MenuBarApp.swiftmodule" \
    -enable-testing \
    -parse-as-library \
    -module-name MenuBarApp \
    "${MODULE_INCLUDE_FLAGS[@]}" \
    "${SOURCES[@]}" \
    "${LIB_FLAGS[@]}" \
    -framework AppKit \
    -framework SwiftUI \
    -framework IOKit \
    -framework Metal \
    -framework ApplicationServices \
    -Xlinker -install_name -Xlinker "@rpath/libMenuBarApp.dylib" \
    -o "$TEST_DIR/libMenuBarApp.dylib"

xcrun swiftc \
    "${SDK_FLAGS[@]}" \
    -target "$TARGET" \
    -parse-as-library \
    -I "$TEST_DIR" \
    "${MODULE_INCLUDE_FLAGS[@]}" \
    "$REPO_ROOT/Tests/MonitorAppRegression/MonitorAppRegression.swift" \
    "$TEST_DIR/libMenuBarApp.dylib" \
    -Xlinker -rpath -Xlinker "$TEST_DIR" \
    -o "$TEST_DIR/MonitorAppRegression"

"$TEST_DIR/MonitorAppRegression"
