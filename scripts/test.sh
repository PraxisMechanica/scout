#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ACTIVE_DEV_DIR="$(xcode-select -p 2>/dev/null || true)"

CONFIG_ARGS=()
EXTRA_ARGS=()

usage() {
    cat <<'EOF'
Usage: ./scripts/test.sh [--release] [swift test args...]

Runs Scout's Swift Testing suite with warnings as errors.

Options:
  --release    Run tests in release configuration (-c release)
  -h, --help   Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --release)
            CONFIG_ARGS=(-c release --no-parallel)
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

FRAMEWORK_ARGS=()
if [[ "$ACTIVE_DEV_DIR" == "/Library/Developer/CommandLineTools"* ]] && \
   [[ -d "$ACTIVE_DEV_DIR/Library/Developer/Frameworks/Testing.framework" ]]; then
    export SCOUT_USE_CLT_TESTING=1
    FRAMEWORK_ARGS=(-Xswiftc -F -Xswiftc "$ACTIVE_DEV_DIR/Library/Developer/Frameworks")
else
    export SCOUT_USE_CLT_TESTING=0
fi

CMD=(
    swift test
    --package-path "$REPO_ROOT"
)
if [[ ${#CONFIG_ARGS[@]} -gt 0 ]]; then
    CMD+=("${CONFIG_ARGS[@]}")
fi
CMD+=(-Xswiftc -warnings-as-errors)
if [[ ${#FRAMEWORK_ARGS[@]} -gt 0 ]]; then
    CMD+=("${FRAMEWORK_ARGS[@]}")
fi
if [[ ${#EXTRA_ARGS[@]} -gt 0 ]]; then
    CMD+=("${EXTRA_ARGS[@]}")
fi

exec "${CMD[@]}"
