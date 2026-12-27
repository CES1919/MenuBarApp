#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

SCRATCH_PATH="$REPO_ROOT/build/clt-spm"
APP_BUNDLE="$REPO_ROOT/build/ProcExpMonitor.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
EXECUTABLE_PATH="$MACOS_DIR/ProcExpMonitor"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/procexp-monitor-build.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

SDK_FLAGS=()
CLT_265_SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
if [[ -d "$CLT_265_SDK" ]]; then
    export SDKROOT="$CLT_265_SDK"
    SDK_FLAGS=(-sdk "$CLT_265_SDK")
fi

echo "==> Building SwiftPM packages ($SCRATCH_PATH)"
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

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "==> Compiling ProcExpMonitor executable"
xcrun swiftc \
    "${SDK_FLAGS[@]}" \
    -target "$TARGET" \
    -parse-as-library \
    -module-name ProcExpMonitor \
    -I "$BIN_DIR" \
    "${SOURCES[@]}" \
    "${LIB_FLAGS[@]}" \
    -framework AppKit \
    -framework SwiftUI \
    -framework IOKit \
    -framework Metal \
    -framework ApplicationServices \
    -o "$EXECUTABLE_PATH"

echo "==> Writing Info.plist (LSUIElement = true)"
cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>ProcExp Monitor</string>
    <key>CFBundleExecutable</key>
    <string>ProcExpMonitor</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.sysinternals.procexpmac.monitor</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ProcExp Monitor</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Standalone System Resource &amp; Battery Menu Bar Monitor for macOS</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "==> Generating AppIcon.icns"
ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
cp "$REPO_ROOT/Resources/AppIcon.appiconset/"*.png "$ICONSET_DIR/"
/usr/bin/iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"

echo "==> Ad-hoc signing $APP_BUNDLE"
codesign --force --sign - "$APP_BUNDLE"
codesign --verify --strict --verbose=2 "$APP_BUNDLE"

echo "==> Built: $APP_BUNDLE"
