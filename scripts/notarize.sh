#!/usr/bin/env bash
set -euo pipefail

TARGET=""
KEYCHAIN_PROFILE="${NOTARY_KEYCHAIN_PROFILE:-}"

usage() {
    cat <<'EOF'
Usage: ./scripts/notarize.sh <path-to-Scout.app-or-dmg> [--keychain-profile <profile>]

Submits a Developer ID signed .app bundle or .dmg archive to Apple's notary
service, waits for completion, staples the notarization ticket, and validates
the result.

Authentication (first configured method wins):
  1. --keychain-profile <name> or NOTARY_KEYCHAIN_PROFILE env var
  2. APPLE_ID, APPLE_TEAM_ID, APPLE_APP_PASSWORD env vars
  3. APPLE_API_KEY_PATH, APPLE_API_KEY_ID, APPLE_API_ISSUER env vars

Options:
  --keychain-profile <name>  notarytool keychain profile name
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --keychain-profile)
            if [[ $# -lt 2 || -z "${2:-}" ]]; then
                echo "Error: --keychain-profile requires a non-empty argument." >&2
                usage >&2
                exit 1
            fi
            KEYCHAIN_PROFILE="$2"
            shift 2
            ;;
        --keychain-profile=*)
            KEYCHAIN_PROFILE="${1#--keychain-profile=}"
            if [[ -z "$KEYCHAIN_PROFILE" ]]; then
                echo "Error: --keychain-profile requires a non-empty argument." >&2
                usage >&2
                exit 1
            fi
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Error: Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
        *)
            if [[ -n "$TARGET" ]]; then
                echo "Error: Multiple target paths provided: $TARGET and $1" >&2
                usage >&2
                exit 1
            fi
            TARGET="$1"
            shift
            ;;
    esac
done

if [[ -z "$TARGET" ]]; then
    echo "Error: Missing path to .app bundle or .dmg archive." >&2
    usage >&2
    exit 1
fi

# Strip trailing slash so "Scout.app/" matches "*.app"
TARGET="${TARGET%/}"

if [[ ! -e "$TARGET" ]]; then
    echo "Error: Target does not exist: $TARGET" >&2
    exit 1
fi

AUTH_ARGS=()
if [[ -n "$KEYCHAIN_PROFILE" ]]; then
    AUTH_ARGS=(--keychain-profile "$KEYCHAIN_PROFILE")
elif [[ -n "${APPLE_ID:-}" || -n "${APPLE_TEAM_ID:-}" || -n "${APPLE_APP_PASSWORD:-}" ]]; then
    if [[ -z "${APPLE_ID:-}" || -z "${APPLE_TEAM_ID:-}" || -z "${APPLE_APP_PASSWORD:-}" ]]; then
        echo "Error: Apple ID notarization requires APPLE_ID, APPLE_TEAM_ID, and APPLE_APP_PASSWORD." >&2
        exit 1
    fi
    AUTH_ARGS=(
        --apple-id "$APPLE_ID"
        --team-id "$APPLE_TEAM_ID"
        --password "$APPLE_APP_PASSWORD"
    )
elif [[ -n "${APPLE_API_KEY_PATH:-}" || -n "${APPLE_API_KEY_ID:-}" || -n "${APPLE_API_ISSUER:-}" ]]; then
    if [[ -z "${APPLE_API_KEY_PATH:-}" || -z "${APPLE_API_KEY_ID:-}" || -z "${APPLE_API_ISSUER:-}" ]]; then
        echo "Error: API key notarization requires APPLE_API_KEY_PATH, APPLE_API_KEY_ID, and APPLE_API_ISSUER." >&2
        exit 1
    fi
    if [[ ! -f "$APPLE_API_KEY_PATH" ]]; then
        echo "Error: APPLE_API_KEY_PATH does not exist: $APPLE_API_KEY_PATH" >&2
        exit 1
    fi
    AUTH_ARGS=(
        --key "$APPLE_API_KEY_PATH"
        --key-id "$APPLE_API_KEY_ID"
        --issuer "$APPLE_API_ISSUER"
    )
else
    echo "Error: No notarization credentials configured." >&2
    echo "Provide --keychain-profile / NOTARY_KEYCHAIN_PROFILE, Apple ID env vars, or App Store Connect API key env vars." >&2
    exit 1
fi

case "$TARGET" in
    *.app)
        if [[ ! -d "$TARGET" ]]; then
            echo "Error: Expected .app bundle directory: $TARGET" >&2
            exit 1
        fi
        TMP_DIR="$(mktemp -d)"
        trap 'rm -rf "$TMP_DIR"' EXIT

        SUBMIT_ZIP="$TMP_DIR/$(basename "$TARGET").zip"
        echo "Zipping $TARGET for notarization..."
        ditto -c -k --keepParent "$TARGET" "$SUBMIT_ZIP"

        echo "Submitting $TARGET to Apple notary service..."
        xcrun notarytool submit "$SUBMIT_ZIP" "${AUTH_ARGS[@]}" --wait

        echo "Stapling notarization ticket to $TARGET..."
        xcrun stapler staple "$TARGET"

        echo "Validating stapled bundle..."
        xcrun stapler validate "$TARGET"
        spctl --assess --type execute --verbose=2 "$TARGET"
        ;;
    *.dmg)
        if [[ ! -f "$TARGET" ]]; then
            echo "Error: Expected .dmg file: $TARGET" >&2
            exit 1
        fi

        echo "Submitting $TARGET to Apple notary service..."
        xcrun notarytool submit "$TARGET" "${AUTH_ARGS[@]}" --wait

        echo "Stapling notarization ticket to $TARGET..."
        xcrun stapler staple "$TARGET"

        echo "Validating stapled DMG..."
        xcrun stapler validate "$TARGET"
        spctl --assess --type open --context context:primary-signature --verbose=2 "$TARGET"
        ;;
    *)
        echo "Error: Unsupported target type (expected .app or .dmg): $TARGET" >&2
        exit 1
        ;;
esac

echo "Notarization and validation succeeded: $TARGET"
