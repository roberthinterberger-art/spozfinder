#!/bin/bash
# Legt einmalig ein eigenes Zertifikat „Spozfinder Signatur“ im Anmelde-Schlüsselbund an.
# build_app.sh signiert danach damit – so bleiben macOS-Erlaubnisse (z. B. Festplattenvollzugriff)
# auch nach neuem Bauen gültig.
set -euo pipefail
NAME="Spozfinder Signatur"
KC="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$KC" 2>/dev/null | grep -q "$NAME"; then
  echo "Zertifikat „${NAME}“ ist bereits vorhanden."
  exit 0
fi

TMP=$(mktemp -d)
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
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
PASS="spozfinder"
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/cert.p12" -passout "pass:$PASS" 2>/dev/null \
  || openssl pkcs12 -export -legacy -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
       -name "$NAME" -out "$TMP/cert.p12" -passout "pass:$PASS"

security import "$TMP/cert.p12" -k "$KC" -P "$PASS" -T /usr/bin/codesign
echo "Jetzt fragt macOS nach deinem Passwort, um dem Zertifikat fürs Signieren zu vertrauen …"
security add-trusted-cert -r trustRoot -p codeSign -k "$KC" "$TMP/cert.pem"
echo "Fertig: Zertifikat „${NAME}“ angelegt."
