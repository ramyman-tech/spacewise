#!/bin/bash
# Builds "Spacewise.app" into ./build.
#
# Needs macOS 14 or later and Swift (Xcode, or the Command Line Tools: xcode-select --install).
# The app icon needs Xcode 26 or later (its actool reads Icon Composer files); without it the
# app still builds, with the generic app icon.
#
#   ./build.sh                     build
#   ./build.sh --install           build, then copy to /Applications
#   SIGN_IDENTITY=- ./build.sh     force ad-hoc signing
#   SIGN_KEYCHAIN=<path>           look for SIGN_IDENTITY in that keychain (used by scripts/package.sh)
set -euo pipefail
cd "$(dirname "$0")"

command -v swiftc >/dev/null || { echo "Swift isn't installed. Run: xcode-select --install" >&2; exit 1; }

NAME="Spacewise"
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling…"
swiftc -O -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  Sources/*.swift -o "$APP/Contents/MacOS/PhotosBySize" -lsqlite3

cp Info.plist "$APP/Contents/Info.plist"

# Icon: an Icon Composer file with light and dark versions, compiled into Assets.car
# (macOS 26+) plus AppIcon.icns for older systems.
echo "Making the icon…"
rm -rf build/AppIcon.icon
swift Tools/make-icon.swift build/AppIcon.icon
if ! xcrun actool "$PWD/build/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" --platform macosx \
     --minimum-deployment-target 14.0 --app-icon AppIcon \
     --output-partial-info-plist "$PWD/build/icon-partial.plist" >/dev/null 2>&1; then
  echo "warning: couldn't compile the icon (needs Xcode 26 or later); the app will use the generic icon." >&2
fi

# Sign with an Apple Development certificate when there is one: macOS then remembers
# permissions like Full Disk Access across rebuilds. Ad-hoc signing (-) is the fallback,
# but each ad-hoc build looks like a new app, so those permissions must be granted again.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ && !/REVOKED/ {print $2; exit}')}"
codesign --force ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} --sign "${IDENTITY:--}" "$APP"
echo "Built: $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
  if pgrep -qf "/$NAME.app/Contents/MacOS/"; then osascript -e "quit app \"$NAME\"" >/dev/null 2>&1 || true; sleep 1; fi
  rm -rf "/Applications/$NAME.app"
  ditto "$APP" "/Applications/$NAME.app"
  echo "Installed: /Applications/$NAME.app"
fi
