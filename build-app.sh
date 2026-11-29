#!/bin/bash
# Builds a universal, signed SwitchScout.app (and a .zip for sharing) into ./build
#
# Signing identity, in order of preference:
#   $SIGN_IDENTITY, then "Developer ID Application", then "Apple Development", then ad-hoc.
# Notarization (needed for other Macs to open it without a warning) runs when $NOTARY_PROFILE
# names a notarytool keychain profile, e.g.:
#   xcrun notarytool store-credentials notary --apple-id you@example.com --team-id TEAMID
#   NOTARY_PROFILE=notary ./build-app.sh
set -euo pipefail
cd "$(dirname "$0")"

ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/SwitchScout"

APP=build/SwitchScout.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

pick_identity() {
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then echo "$SIGN_IDENTITY"; return; fi
  local ids; ids="$(security find-identity -v -p codesigning 2>/dev/null)"
  for kind in "Developer ID Application" "Apple Development"; do
    local hit; hit="$(grep -o "\"$kind: [^\"]*\"" <<<"$ids" | head -1 | tr -d '"')"
    if [[ -n "$hit" ]]; then echo "$hit"; return; fi
  done
  echo "-"
}
IDENTITY="$(pick_identity)"
echo "Signing with: $IDENTITY"
codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP" 2>/dev/null \
  || codesign --force --sign "$IDENTITY" "$APP"
if [[ "$IDENTITY" == Developer\ ID* ]]; then
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
fi
codesign --verify --strict "$APP"

ZIP=build/SwitchScout.zip
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  if [[ "$IDENTITY" != Developer\ ID* ]]; then
    echo "error: notarization needs a 'Developer ID Application' certificate (found: $IDENTITY)." >&2
    echo "Create one in Xcode > Settings > Accounts > Manage Certificates, then re-run." >&2
    exit 1
  else
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
    spctl --assess --type execute -v "$APP"
  fi
fi
echo "Built $APP and $ZIP"
