#!/bin/bash
# Makes the public download: build/Unstuck.dmg, signed and notarized by Apple.
#
# Needs full Xcode, a "Developer ID Application" certificate in the keychain, and one of:
#   ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH   an App Store Connect API key
#   NOTARY_PROFILE                               a profile saved with "notarytool store-credentials"
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -n "${NOTARY_PROFILE:-}" ]; then
  AUTH=(--keychain-profile "$NOTARY_PROFILE")
else
  AUTH=(--key "${ASC_KEY_PATH:?}" --key-id "${ASC_KEY_ID:?}" --issuer "${ASC_ISSUER_ID:?}")
fi
SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
[ -n "$SIGN_IDENTITY" ] || { echo "No Developer ID Application certificate in the keychain."; exit 1; }
export SIGN_IDENTITY UNIVERSAL=1

# notarytool can exit 0 for a rejected upload, so read the status it reports.
notarize() {
  local out id
  out=$(xcrun notarytool submit "$1" "${AUTH[@]}" --wait --timeout 30m --output-format json)
  id=$(plutil -extract id raw - <<<"$out")
  echo "$1: $(plutil -extract status raw - <<<"$out") ($id)"
  if [ "$(plutil -extract status raw - <<<"$out")" != Accepted ]; then
    xcrun notarytool log "$id" "${AUTH[@]}"
    exit 1
  fi
}

./build.sh
A=build/Unstuck.app
V=$(plutil -extract CFBundleShortVersionString raw "$A/Contents/Info.plist")
D=build/Unstuck.dmg

# The app gets its own ticket first, so it opens without a connection once it is out of the disk image.
ditto -c -k --keepParent "$A" build/Unstuck.zip
notarize build/Unstuck.zip
xcrun stapler staple "$A"

S=$(mktemp -d)
trap 'rm -rf "$S" build/Unstuck.zip' EXIT
ditto "$A" "$S/Unstuck.app"
ln -s /Applications "$S/Applications"
rm -f "$D"
hdiutil create -volname "Unstuck $V" -srcfolder "$S" -format UDZO "$D" >/dev/null
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$D"
notarize "$D"
xcrun stapler staple "$D"

spctl --assess --type execute -v "$A"
spctl --assess --type open --context context:primary-signature -v "$D"
shasum -a 256 "$D"
