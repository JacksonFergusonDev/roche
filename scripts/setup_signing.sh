#!/bin/bash
# Creates a self-signed code signing identity, "Roche Local Signing", in your login keychain.
#
# macOS remembers permissions such as Full Disk Access by an app's signature. An ad hoc signature changes with every
# build, so each rebuild looks like a new app and loses its permissions. Signing with this identity keeps the
# signature stable, so you grant permissions once. The certificate is self-signed and only used on this Mac.
set -euo pipefail

name="Roche Local Signing"
if security find-identity -p codesigning | grep -q "\"$name\""; then
    echo "\"$name\" already exists. Nothing to do."
    exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/cert.cnf" <<CNF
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
CNF

# A throwaway password protects the key only while it travels to the keychain inside a temporary file.
password=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/key.pem" -out "$work/cert.pem" -days 3650 \
    -config "$work/cert.cnf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -out "$work/identity.p12" \
    -passout "pass:$password"
security import "$work/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$password" \
    -T /usr/bin/codesign >/dev/null

echo "Created \"$name\" in your login keychain."
echo "The first build that uses it may ask to let codesign use the key; choose Always Allow."
echo "To remove it later, delete \"$name\" in Keychain Access."
