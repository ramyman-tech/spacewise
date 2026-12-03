#!/bin/bash
# Creates the self-signed certificate that release builds are signed with. Run it once, on
# the Mac you make releases on. It's free and needs no Apple developer account.
#
# Why: macOS ties permissions such as Full Disk Access to an app's signature. Ad-hoc
# signatures change with every build, so people would have to grant access again after each
# update. A release certificate that never changes keeps those permissions across updates.
#
# It doesn't notarize anything: a release downloaded in a browser still shows the Gatekeeper
# warning once (install.sh avoids it).
#
# The certificate and its key live in their own keychain, spacewise-release.keychain-db, so
# scripts can sign without a password prompt. That keychain's password is kept in your login
# keychain (item "spacewise-release-keychain"). Back up both: losing the key means a new
# signature, and everyone grants Full Disk Access once more.
set -euo pipefail

NAME="Spacewise Release"
KC="$HOME/Library/Keychains/spacewise-release.keychain-db"
SERVICE="spacewise-release-keychain"

if [[ -f "$KC" ]] && security find-identity -p codesigning "$KC" | grep -q "\"$NAME\""; then
  echo "The release certificate already exists in $KC."
  exit 0
fi

OPENSSL=$(command -v /opt/homebrew/bin/openssl || command -v /usr/local/bin/openssl || command -v openssl)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$tmp/cert.cnf" \
  -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
P12PASS=$(uuidgen)
LEGACY=""
"$OPENSSL" version | grep -q "^OpenSSL 3" && LEGACY="-legacy"
"$OPENSSL" pkcs12 -export $LEGACY -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$NAME" \
  -out "$tmp/cert.p12" -passout "pass:$P12PASS"

KCPASS=$(uuidgen)
security delete-generic-password -s "$SERVICE" >/dev/null 2>&1 || true
security add-generic-password -a "$USER" -s "$SERVICE" -w "$KCPASS" -T /usr/bin/security
rm -f "$KC"
security create-keychain -p "$KCPASS" "$KC"
security set-keychain-settings "$KC"            # never lock on its own
security unlock-keychain -p "$KCPASS" "$KC"
security import "$tmp/cert.p12" -k "$KC" -P "$P12PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPASS" "$KC" >/dev/null

echo "Created \"$NAME\" in $KC (valid for 20 years)."
echo "Its SHA-256 fingerprint (install.sh checks downloads against it):"
"$OPENSSL" x509 -in "$tmp/cert.pem" -noout -fingerprint -sha256 | sed 's/.*=//; s/://g' | tr 'A-F' 'a-f'
