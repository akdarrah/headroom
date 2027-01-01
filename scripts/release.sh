#!/bin/bash
# Builds dist/Headroom.zip for other people's Macs: signed with the Developer ID certificate and checked by Apple.
# Needs, once: that certificate for team 5FQ5X7L68A, and
#   xcrun notarytool store-credentials headroom --team-id 5FQ5X7L68A
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -version >/dev/null 2>&1 || export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HEADROOM_IDENTITY=$(security find-identity -v -p codesigning | awk '/Developer ID Application.*\(5FQ5X7L68A\)/{print $2; exit}')
[ -n "$HEADROOM_IDENTITY" ] || { echo "No Developer ID certificate for team 5FQ5X7L68A on this Mac." >&2; exit 1; }
export HEADROOM_IDENTITY
unset HEADROOM_ID
scripts/build.sh
xcrun notarytool submit dist/Headroom.zip --keychain-profile headroom --wait
xcrun stapler staple dist/Headroom.app
spctl --assess --type execute --verbose dist/Headroom.app
rm dist/Headroom.zip && ditto -c -k --keepParent dist/Headroom.app dist/Headroom.zip
shasum -a 256 dist/Headroom.zip
