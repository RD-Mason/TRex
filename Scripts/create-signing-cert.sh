#!/usr/bin/env bash
#
# Create a local code signing certificate, once per machine.
#
# Why this exists: ad-hoc signing (`codesign -s -`) produces a designated
# requirement pinned to the binary's cdhash, so every rebuild looks like a brand new
# application to TCC and Screen Recording permission has to be granted again. Signing
# with a certificate instead pins the requirement to
# `identifier <bundle id> and certificate leaf = H"..."`, which survives rebuilds —
# grant permission once and it sticks.
#
# The certificate is self-signed and stays untrusted for validation purposes
# (find-identity -v will not list it), but codesign only needs the matching private
# key in the keychain, and TCC only needs the requirement to keep matching.
#
set -euo pipefail

CERT_NAME="TRex Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$CERT_NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "Certificate '$CERT_NAME' already exists — nothing to do."
    echo "Re-creating it would change its hash and invalidate existing TCC grants."
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/cert.cnf" <<'CNF'
[req]
distinguished_name = dn
prompt = no
x509_extensions = v3

[dn]
CN = TRex Local Signing

[v3]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF

echo "==> Generating certificate"
openssl req -newkey rsa:2048 -nodes -keyout "$WORK/key.pem" -x509 -days 3650 \
    -out "$WORK/cert.pem" -config "$WORK/cert.cnf" 2>/dev/null

# macOS' security(1) cannot read PKCS12 files written with OpenSSL 3 defaults,
# so ask for the legacy algorithms it understands.
openssl pkcs12 -export -legacy \
    -macalg sha1 -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES \
    -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$CERT_NAME" \
    -out "$WORK/bundle.p12" -passout pass:trexlocal 2>/dev/null

echo "==> Importing into the login keychain"
# -T grants codesign access without prompting on every signature.
security import "$WORK/bundle.p12" -k "$KEYCHAIN" \
    -T /usr/bin/codesign -T /usr/bin/security -P trexlocal

echo ""
echo "Done. Build with Scripts/build-selfsigned.sh — it picks this certificate up"
echo "automatically. Screen Recording has to be granted once more after the next"
echo "install, because the signing identity changed; it persists from then on."
