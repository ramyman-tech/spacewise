#!/bin/bash
# Builds a release and zips it: build/Spacewise.zip (attach it to a GitHub release under that
# exact name, so https://github.com/ramyman-tech/spacewise/releases/latest/download/Spacewise.zip
# and install.sh always get the newest one).
#
# Signs with the "Spacewise Release" certificate from scripts/make-release-cert.sh, so updates
# keep the same signature and people keep the permissions they gave the app. Without that
# certificate it falls back to ad-hoc signing (and install.sh will refuse the download).
set -euo pipefail
cd "$(dirname "$0")/.."

KC="$HOME/Library/Keychains/spacewise-release.keychain-db"
if [[ -f "$KC" ]] && PASS=$(security find-generic-password -s spacewise-release-keychain -w 2>/dev/null); then
  security unlock-keychain -p "$PASS" "$KC"
  export SIGN_IDENTITY="Spacewise Release" SIGN_KEYCHAIN="$KC"
else
  echo "warning: no release certificate (run scripts/make-release-cert.sh); signing ad hoc." >&2
  export SIGN_IDENTITY="-"
fi

./build.sh
APP="build/Spacewise.app"
codesign --verify --strict "$APP"
# Don't ship a build that leaves out a kind of Mac, or the protection of the hardened runtime.
SLICES=" $(lipo -archs "$APP/Contents/MacOS/PhotosBySize") "
[[ "$SLICES" == *" arm64 "* && "$SLICES" == *" x86_64 "* ]] \
  || { echo "The build must hold both arm64 and x86_64 (unset ARCHS)." >&2; exit 1; }
SIGNATURE=$(codesign -dv "$APP" 2>&1)
[[ "$SIGNATURE" == *"flags="*"runtime"* ]] || { echo "The hardened runtime is off." >&2; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
ZIP="build/Spacewise.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo
echo "Spacewise $VERSION: $PWD/$ZIP"
echo "SHA-256: $(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /Signed: /p'
echo
echo "Publish it:  gh release create v$VERSION \"$ZIP\" --title \"Spacewise $VERSION\" --generate-notes"
