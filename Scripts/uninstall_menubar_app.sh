#!/usr/bin/env bash
set -euo pipefail

LABEL="com.menubarapp.monitor"
INSTALL_APP="/Applications/MenuBarApp.app"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

echo "==> Unloading LaunchAgent ($DOMAIN/$LABEL)"
launchctl bootout "$DOMAIN" "$PLIST_PATH" 2>/dev/null || true

if [[ -f "$PLIST_PATH" ]]; then
    rm -f "$PLIST_PATH"
    echo "Removed $PLIST_PATH"
fi

pkill -x MenuBarApp 2>/dev/null || true

if [[ -d "$INSTALL_APP" ]]; then
    rm -rf "$INSTALL_APP"
    echo "Removed $INSTALL_APP"
fi

echo "==> MenuBarApp uninstalled"
