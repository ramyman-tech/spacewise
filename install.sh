#!/bin/bash
# Installs (or updates) Spacewise from its latest GitHub release:
#
#   curl -fsSL https://raw.githubusercontent.com/ramyman-tech/spacewise/main/install.sh | bash
#
# What it does, so you can check before running it:
#   1. Downloads Spacewise.zip from the latest release on GitHub.
#   2. Checks the app is signed with the Spacewise release certificate (pinned below), and
#      refuses to install anything else.
#   3. Quits Spacewise if it's running, puts it in /Applications (or ~/Applications if you
#      can't write there), and opens it.
#
# Files downloaded with curl aren't marked as "downloaded from the internet", so macOS
# doesn't show its Gatekeeper warning for an app that isn't notarized. That's why this
# script checks the signature itself.
set -euo pipefail

REPO="ramyman-tech/spacewise"
URL="${SPACEWISE_URL:-https://github.com/$REPO/releases/latest/download/Spacewise.zip}"
# SHA-1 of the "Spacewise Release" certificate (scripts/make-release-cert.sh).
CERT='5d8daa7513ba895798e39f0fd924f7cf42b7992d'

[[ "$(uname)" == "Darwin" ]] || { echo "Spacewise runs on macOS only." >&2; exit 1; }
MAJOR=$(sw_vers -productVersion | cut -d. -f1)
(( MAJOR >= 14 )) || { echo "Spacewise needs macOS 14 Sonoma or later." >&2; exit 1; }

DEST="${SPACEWISE_DEST:-/Applications}"
if [[ ! -w "$DEST" ]]; then DEST="$HOME/Applications"; mkdir -p "$DEST"; fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "Downloading Spacewise…"
curl -fL --progress-bar "$URL" -o "$tmp/Spacewise.zip"
ditto -x -k "$tmp/Spacewise.zip" "$tmp/unzipped"
APP="$tmp/unzipped/Spacewise.app"
[[ -d "$APP" ]] || { echo "The download didn't contain Spacewise.app; nothing was installed." >&2; exit 1; }

if ! codesign --verify --strict -R="certificate leaf = H\"$CERT\"" "$APP" 2>/dev/null; then
  echo "The download isn't signed with the Spacewise release certificate; nothing was installed." >&2
  exit 1
fi

if pgrep -qf "/Spacewise.app/Contents/MacOS/"; then
  echo "Quitting Spacewise…"
  osascript -e 'quit app "Spacewise"' >/dev/null 2>&1 || true
  sleep 1
fi

rm -rf "$DEST/Spacewise.app"
ditto "$APP" "$DEST/Spacewise.app"
xattr -r -d com.apple.quarantine "$DEST/Spacewise.app" >/dev/null 2>&1 || true
echo "Installed $DEST/Spacewise.app"
[[ -n "${SPACEWISE_NO_OPEN:-}" ]] || open "$DEST/Spacewise.app"
