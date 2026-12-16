#!/usr/bin/env bash
# Builds the release .app bundle at build/micro_terminal.app (SC-020-a bundle-size gate,
# and the artifact the release workflow signs for SC-011-a).
#
# The Swift executable target is "MicroTerminal"; the bundle ships it as "micro_terminal"
# to match CFBundleExecutable and the paths the acceptance scenarios assert on.
#
# Usage:
#   ./scripts/build-app.sh                 # arm64 release build
#   ./scripts/build-app.sh --universal     # arm64 + x86_64 release build
#   ./scripts/build-app.sh --skip-build    # bundle the existing .build/release binary
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

UNIVERSAL=0
SKIP_BUILD=0
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    --skip-build) SKIP_BUILD=1 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

if [ "$SKIP_BUILD" = 0 ]; then
  if [ "$UNIVERSAL" = 1 ]; then
    echo "==> swift build -c release --arch arm64 --arch x86_64"
    swift build -c release --arch arm64 --arch x86_64
  else
    echo "==> swift build -c release"
    swift build -c release
  fi
fi

# SwiftPM puts a universal build under .build/out/Products/Release (or
# .build/apple/Products/Release on older toolchains), not .build/release. Ask the
# toolchain for the actual bin path instead of assuming the single-arch location.
if [ "$UNIVERSAL" = 1 ]; then
  BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
  BIN_DIR="$(swift build -c release --show-bin-path)"
fi
BIN="$BIN_DIR/MicroTerminal"
if [ ! -f "$BIN" ]; then
  # --skip-build with only the single-arch product present.
  BIN="$REPO_ROOT/.build/release/MicroTerminal"
fi
if [ ! -f "$BIN" ]; then
  echo "error: MicroTerminal binary not found (looked in $BIN_DIR and .build/release)" >&2
  exit 1
fi

APP="$REPO_ROOT/build/micro_terminal.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/micro_terminal"
chmod +x "$APP/Contents/MacOS/micro_terminal"
cp "$REPO_ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

APP_VERSION="${APP_VERSION:-1.0.10}"
APP_BUILD="${APP_BUILD:-11}"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>micro_terminal</string>
    <key>CFBundleIdentifier</key>
    <string>dev.microterminal</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleName</key>
    <string>micro_terminal</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

ARCHS="$(lipo -archs "$APP/Contents/MacOS/micro_terminal" 2>/dev/null || echo unknown)"
if [ "$UNIVERSAL" = 1 ]; then
  case "$ARCHS" in
    *x86_64*arm64*|*arm64*x86_64*) ;;
    *) echo "expected a universal binary, got: $ARCHS" >&2; exit 1 ;;
  esac
fi

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  echo "==> codesign with $CODESIGN_IDENTITY"
  codesign --force --deep --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "$APP"
else
  # Ad-hoc signature so the bundle launches locally without a Developer ID. Full release
  # signing + notarization (SC-011-a) is done by scripts/make-dmg.sh with a Developer ID.
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
fi

SIZE_KB="$(du -sk "$APP" | awk '{print $1}')"
echo "==> bundle ready: $APP (${SIZE_KB} KB, arm64/x86_64: ${ARCHS:-unknown}, budget 5120 KB)"
