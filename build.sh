#!/bin/zsh
# Build "Antigravity Quota Bar.app" and install it.
# Usage:
#   ./build.sh                 # installs to ~/Applications
#   ./build.sh --system        # installs to /Applications (may need sudo)
#   ./build.sh --no-install    # build only (output in ./dist)
set -euo pipefail

PROJECT_DIR="${0:A:h}"
APP_NAME="Antigravity Quota Bar.app"
BUILD_APP="$PROJECT_DIR/dist/$APP_NAME"

INSTALL_DIR="$HOME/Applications"
DO_INSTALL=1
for arg in "$@"; do
  case "$arg" in
    --system) INSTALL_DIR="/Applications" ;;
    --no-install) DO_INSTALL=0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

command -v swiftc >/dev/null || { echo "swiftc not found. Run: xcode-select --install" >&2; exit 1; }

rm -rf "$BUILD_APP"
mkdir -p "$BUILD_APP/Contents/MacOS" "$BUILD_APP/Contents/Resources"

cp "$PROJECT_DIR/Info.plist" "$BUILD_APP/Contents/Info.plist"
cp "$PROJECT_DIR/scripts/fetch_agy_quota.py" "$BUILD_APP/Contents/Resources/fetch_agy_quota.py"
chmod +x "$BUILD_APP/Contents/Resources/fetch_agy_quota.py"

swiftc -O -parse-as-library \
  -module-cache-path /tmp/swift-module-cache \
  "$PROJECT_DIR/Sources/QuotaScanner.swift" \
  "$PROJECT_DIR/Sources/QuotaStore.swift" \
  "$PROJECT_DIR/Sources/QuotaPopoverView.swift" \
  "$PROJECT_DIR/Sources/Main.swift" \
  -framework Cocoa \
  -framework SwiftUI \
  -o "$BUILD_APP/Contents/MacOS/AntigravityQuotaBar"

codesign --force --deep --sign - "$BUILD_APP" 2>/dev/null || true

echo "Built: $BUILD_APP"

if [[ $DO_INSTALL -eq 1 ]]; then
  mkdir -p "$INSTALL_DIR"
  pkill -x AntigravityQuotaBar 2>/dev/null || true
  rm -rf "$INSTALL_DIR/$APP_NAME"
  cp -R "$BUILD_APP" "$INSTALL_DIR/$APP_NAME"
  echo "Installed: $INSTALL_DIR/$APP_NAME"
  open "$INSTALL_DIR/$APP_NAME"
fi
