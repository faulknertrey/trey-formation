#!/bin/bash
# Creates a self-signed "Formation Signing" certificate in your login keychain (once per Mac).
# build.sh signs with it so macOS keeps the Accessibility grant across rebuilds; an ad hoc
# signature changes with every build and loses the grant.
# macOS may ask for your login password to trust the certificate, and once more the first
# time codesign uses the key: click "Always Allow".
set -euo pipefail

NAME="Formation Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$NAME\""; then
  echo "Certificate '$NAME' already exists."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/identity.p12" -passout pass:formation

security import "$TMP/identity.p12" -k "$KEYCHAIN" -P formation \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null
echo "Trusting '$NAME' for code signing (macOS may ask for your login password)..."
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"

if security find-identity -v -p codesigning | grep -q "\"$NAME\""; then
  echo "Created and trusted '$NAME'."
else
  echo "Certificate imported but not valid for code signing yet. In Keychain Access > login > My Certificates," >&2
  echo "double-click '$NAME' > Trust > Code Signing: Always Trust, then run this again." >&2
  exit 1
fi
