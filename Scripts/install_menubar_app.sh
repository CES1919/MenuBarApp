#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

LABEL="com.menubarapp.monitor"
INSTALL_APP="/Applications/MenuBarApp.app"
EXECUTABLE="$INSTALL_APP/Contents/MacOS/MenuBarApp"
AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$AGENTS_DIR/$LABEL.plist"
DOMAIN="gui/$(id -u)"

bash "$REPO_ROOT/Scripts/build_menubar_app.sh"

echo "==> Stopping existing MenuBarApp (if any)"
launchctl bootout "$DOMAIN" "$PLIST_PATH" 2>/dev/null || true
pkill -x MenuBarApp 2>/dev/null || true
sleep 0.5

echo "==> Installing $INSTALL_APP"
rm -rf "$INSTALL_APP"
ditto "$REPO_ROOT/build/MenuBarApp.app" "$INSTALL_APP"
codesign --verify --strict --verbose=2 "$INSTALL_APP"

echo "==> Installing LaunchAgent at $PLIST_PATH"
mkdir -p "$AGENTS_DIR"
cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$EXECUTABLE</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Standard</string>
</dict>
</plist>
PLIST
plutil -lint "$PLIST_PATH"

echo "==> Loading LaunchAgent ($DOMAIN/$LABEL)"
launchctl bootstrap "$DOMAIN" "$PLIST_PATH"

echo "==> Installed and running: $INSTALL_APP"
