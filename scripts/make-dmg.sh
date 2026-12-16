#!/usr/bin/env bash
# Builds build/micro_terminal.dmg. With a Developer ID and notarization credentials it
# produces the signed, notarized, stapled artifact SC-011-a checks; without them it
# produces an unsigned DMG for local inspection and says so.
#
# Environment:
#   CODESIGN_IDENTITY    "Developer ID Application: Name (TEAMID)"
#   NOTARY_PROFILE       a `xcrun notarytool store-credentials` profile name
#   or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD
#   or NOTARY_KEY + NOTARY_KEY_ID + NOTARY_ISSUER (App Store Connect API key)
#   APP_VERSION / APP_BUILD   bundle version (defaults 1.0.10 / 11)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

UNIVERSAL=1
SKIP_BUILD=0
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    --no-universal) UNIVERSAL=0 ;;
    --skip-build) SKIP_BUILD=1 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

BUILD_ARGS=()
[ "$UNIVERSAL" = 1 ] && BUILD_ARGS+=(--universal)
[ "$SKIP_BUILD" = 1 ] && BUILD_ARGS+=(--skip-build)
./scripts/build-app.sh "${BUILD_ARGS[@]}"

APP="$REPO_ROOT/build/micro_terminal.app"
DMG="$REPO_ROOT/build/micro_terminal.dmg"
STAGE="$REPO_ROOT/build/dmg-stage"

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/micro_terminal.app"
ln -s /Applications "$STAGE/Applications"

echo "==> hdiutil create"
hdiutil create -volname "micro_terminal" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  echo "==> codesign DMG"
  codesign --force --sign "$CODESIGN_IDENTITY" "$DMG"
fi

SIGNED=0
if [ -n "${CODESIGN_IDENTITY:-}" ]; then SIGNED=1; fi

if [ "$SIGNED" = 1 ]; then
  if [ -n "${NOTARY_KEY:-}" ] && [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER:-}" ]; then
    echo "==> notarytool submit (App Store Connect API key)"
    xcrun notarytool submit "$DMG" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" \
      --issuer "$NOTARY_ISSUER" --wait
  elif [ -n "${NOTARY_PROFILE:-}" ]; then
    echo "==> notarytool submit (keychain profile)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
    echo "==> notarytool submit"
    xcrun notarytool submit "$DMG" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
      --password "$APPLE_APP_PASSWORD" --wait
  else
    echo "error: CODESIGN_IDENTITY is set but no notarization credentials were provided" >&2
    exit 1
  fi
  echo "==> staple + verify"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  /usr/sbin/spctl -a -vv -t open --context context:primary-signature "$DMG"
else
  echo "warning: no CODESIGN_IDENTITY; this DMG is unsigned and will fail SC-011-a" >&2
fi

echo "==> DMG ready: $DMG"
/usr/bin/lipo -archs "$APP/Contents/MacOS/micro_terminal"
