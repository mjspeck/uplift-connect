#!/usr/bin/env bash
# Creates a self-signed code-signing identity in the login keychain (once). build-app.sh signs with it,
# so the app's code requirement stays the same across rebuilds and macOS remembers its Bluetooth permission.
# Ad-hoc signatures change with every build, so macOS treats each build as a new app and asks again.
set -euo pipefail

name="Uplift Connect Local Signing"
keychain="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$keychain" | grep -q "\"$name\""; then
    echo "\"$name\" already exists in the login keychain"
    exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat > "$work/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/cert.cnf" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
# The PKCS#12 file only carries the key into the keychain; its password never leaves this script.
password=$(openssl rand -hex 16)
openssl pkcs12 -export -legacy -inkey "$work/key.pem" -in "$work/cert.pem" -out "$work/identity.p12" \
    -passout "pass:$password" 2>/dev/null
security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null

echo "Created \"$name\" in the login keychain."
echo "The first build may ask to let codesign use the key: choose Always Allow."
