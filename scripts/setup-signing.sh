#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="Scout Local Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
VALIDITY_DAYS=3650

usage() {
    cat <<'EOF'
Usage: ./scripts/setup-signing.sh <option>

Manages a persistent self-signed local Code Signing certificate ("Scout Local Dev")
in your login Keychain so local rebuilds keep a stable Designated Requirement and
macOS preserves Full Disk Access (TCC) permissions across rebuilds.

Options:
  --status    Read-only check for "Developer ID Application" and "Scout Local Dev"
              identities in Keychain.
  --create    Create and import "Scout Local Dev" into the login Keychain if missing
              (idempotent). Uses RSA-2048 with extendedKeyUsage=codeSigning and
              10-year validity.
  -h, --help  Show this help message.

Running with no flags prints this usage message without modifying Keychain.
EOF
}

find_valid_identities() {
    security find-identity -v -p codesigning 2>/dev/null || true
}

cert_exists_in_keychain() {
    security find-certificate -c "$CERT_NAME" "$KEYCHAIN" >/dev/null 2>&1
}

print_trust_instructions() {
    cat <<EOF
To finish trusting "$CERT_NAME" for code signing:
  1. Open Keychain Access and select the "login" keychain.
  2. Find "$CERT_NAME" under "My Certificates" or "Certificates".
  3. Double-click it, expand "Trust", and set "Code Signing" to "Always Trust".
  4. Close the window and confirm with your login password.
EOF
}

cmd_status() {
    local identities dev_id_line local_dev_line
    identities="$(find_valid_identities)"

    dev_id_line="$(printf '%s\n' "$identities" | grep -E '"Developer ID Application:' | head -n 1 || true)"
    local_dev_line="$(printf '%s\n' "$identities" | grep -F "\"$CERT_NAME\"" | head -n 1 || true)"

    if [[ -n "$dev_id_line" ]]; then
        echo "Developer ID Application: FOUND"
        echo "  $dev_id_line"
    else
        echo "Developer ID Application: not found"
    fi

    if [[ -n "$local_dev_line" ]]; then
        echo "$CERT_NAME: FOUND (valid for code signing)"
        echo "  $local_dev_line"
    elif cert_exists_in_keychain; then
        echo "$CERT_NAME: PRESENT in login keychain, but NOT yet trusted for code signing"
        print_trust_instructions
    else
        echo "$CERT_NAME: not found"
    fi
}

cmd_create() {
    local identities local_dev_line
    identities="$(find_valid_identities)"
    local_dev_line="$(printf '%s\n' "$identities" | grep -F "\"$CERT_NAME\"" | head -n 1 || true)"

    if [[ -n "$local_dev_line" ]]; then
        echo "\"$CERT_NAME\" already exists and is valid for code signing:"
        echo "  $local_dev_line"
        exit 0
    fi

    if cert_exists_in_keychain; then
        echo "\"$CERT_NAME\" already exists in $KEYCHAIN, but is not yet trusted for code signing."
        print_trust_instructions
        exit 0
    fi

    if ! command -v openssl >/dev/null 2>&1; then
        echo "Error: openssl is required to generate the local signing certificate." >&2
        exit 1
    fi

    if [[ ! -f "$KEYCHAIN" ]]; then
        echo "Error: login keychain not found at $KEYCHAIN" >&2
        exit 1
    fi

    umask 077
    TMPDIR_CERT="$(mktemp -d)"
    trap 'rm -rf "$TMPDIR_CERT"' EXIT

    local cfg_file="$TMPDIR_CERT/openssl.cnf"
    local key_pem="$TMPDIR_CERT/scout-local-dev.key.pem"
    local cert_pem="$TMPDIR_CERT/scout-local-dev.cert.pem"
    local cert_p12="$TMPDIR_CERT/scout-local-dev.p12"
    local p12_pass

    cat >"$cfg_file" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = dn
x509_extensions    = codesign
prompt             = no

[ dn ]
CN = $CERT_NAME

[ codesign ]
basicConstraints     = critical,CA:FALSE
keyUsage             = critical,digitalSignature
extendedKeyUsage     = critical,codeSigning
subjectKeyIdentifier = hash
EOF

    echo "Generating RSA-2048 self-signed code signing certificate \"$CERT_NAME\"..."
    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$key_pem" \
        -out "$cert_pem" \
        -days "$VALIDITY_DAYS" \
        -config "$cfg_file" \
        >/dev/null 2>&1

    p12_pass="$(openssl rand -hex 24)"

    openssl pkcs12 -export \
        -inkey "$key_pem" \
        -in "$cert_pem" \
        -out "$cert_p12" \
        -name "$CERT_NAME" \
        -passout "pass:$p12_pass" \
        -keypbe PBE-SHA1-3DES \
        -certpbe PBE-SHA1-3DES \
        -macalg sha1

    echo "Importing \"$CERT_NAME\" into $KEYCHAIN..."
    security import "$cert_p12" \
        -k "$KEYCHAIN" \
        -P "$p12_pass" \
        -T /usr/bin/codesign \
        -T /usr/bin/security

    echo "Marking \"$CERT_NAME\" as trusted for code signing..."
    if ! security add-trusted-cert -d -r trustRoot -p codeSign -k "$KEYCHAIN" "$cert_pem"; then
        echo "Warning: Could not automatically mark \"$CERT_NAME\" as trusted." >&2
        print_trust_instructions
        exit 0
    fi

    echo "Done. Verify with: ./scripts/setup-signing.sh --status"
}

if [[ $# -eq 0 ]]; then
    usage
    exit 0
fi

if [[ $# -ne 1 ]]; then
    echo "Error: Expected exactly one option." >&2
    usage >&2
    exit 1
fi

case "$1" in
    --status)
        cmd_status
        ;;
    --create)
        cmd_create
        ;;
    -h|--help)
        usage
        ;;
    *)
        echo "Error: Unknown option: $1" >&2
        usage >&2
        exit 1
        ;;
esac
