#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CLT_FRAMEWORKS="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"

CONFIG_ARGS=()
EXTRA_ARGS=()

usage() {
    cat <<'EOF'
Usage: ./scripts/test.sh [--release] [swift test args...]

Runs Scout's Swift Testing suite under CommandLineTools with warnings as errors.

Options:
  --release    Run tests in release configuration (-c release)
  -h, --help   Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --release)
            CONFIG_ARGS=(-c release)
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            EXTRA_ARGS+=("$1")
            shift
            ;;
    esac
done

CMD=(
    swift test
    --package-path "$REPO_ROOT"
    "${CONFIG_ARGS[@]}"
    -Xswiftc -warnings-as-errors
    -Xswiftc -F
    -Xswiftc "$CLT_FRAMEWORKS"
)
if [[ ${#EXTRA_ARGS[@]} -gt 0 ]]; then
    CMD+=("${EXTRA_ARGS[@]}")
fi

exec "${CMD[@]}"
