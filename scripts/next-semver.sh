#!/usr/bin/env bash
set -euo pipefail

REPO="."
REV="HEAD"
BASE_TAG_OVERRIDE=""
FORMAT="tag"

usage() {
    cat <<'EOF'
Usage: ./scripts/next-semver.sh [options]

Compute the next Semantic Versioning tag (vMAJOR.MINOR.PATCH) from Conventional
Commits 1.0.0 messages reachable from a revision since the latest reachable
strict SemVer tag.

Options:
  --repo <path>         Path to Git repository (default: .)
  --rev <rev>           Target revision to inspect (default: HEAD)
  --base-tag <tag>      Override base SemVer tag (bypasses skip/idempotency checks)
  --format <fmt>        Output format: tag | version | bump | env (default: tag)
  -h, --help            Show this help message
EOF
}

die() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}

require_arg() {
    local flag="$1"
    local remaining="$2"
    if [[ "$remaining" -lt 2 ]]; then
        die "Missing value for ${flag}"
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo)
            require_arg "$1" "$#"
            REPO="$2"
            shift 2
            ;;
        --rev)
            require_arg "$1" "$#"
            REV="$2"
            shift 2
            ;;
        --base-tag)
            require_arg "$1" "$#"
            BASE_TAG_OVERRIDE="$2"
            shift 2
            ;;
        --format)
            require_arg "$1" "$#"
            FORMAT="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "Unknown option: $1"
            ;;
    esac
done

case "$FORMAT" in
    tag|version|bump|env) ;;
    *) die "Invalid --format '${FORMAT}' (expected: tag, version, bump, env)" ;;
esac

if ! git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1; then
    die "Not a git repository: ${REPO}"
fi

if ! git -C "$REPO" rev-parse --verify "${REV}^{commit}" >/dev/null 2>&1; then
    die "Revision not found or not a commit: ${REV}"
fi

find_latest_base_tag() {
    git -C "$REPO" tag -l 'v[0-9]*.[0-9]*.[0-9]*' --merged "$REV" --sort=-v:refname \
        | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
        | head -n 1 || true
}

emit_output() {
    local should_tag="$1"
    local reason="$2"
    local base_tag="$3"
    local bump="$4"
    local version="$5"
    local tag="$6"

    case "$FORMAT" in
        tag)
            printf '%s\n' "$tag"
            ;;
        version)
            printf '%s\n' "$version"
            ;;
        bump)
            printf '%s\n' "$bump"
            ;;
        env)
            printf 'SHOULD_TAG=%s\n' "$should_tag"
            printf 'REASON=%s\n' "$reason"
            printf 'BASE_TAG=%s\n' "$base_tag"
            printf 'BUMP=%s\n' "$bump"
            printf 'VERSION=%s\n' "$version"
            printf 'TAG=%s\n' "$tag"
            ;;
    esac
}

if [[ -n "$BASE_TAG_OVERRIDE" ]]; then
    if [[ ! "$BASE_TAG_OVERRIDE" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        die "Invalid --base-tag '${BASE_TAG_OVERRIDE}' (expected strict vMAJOR.MINOR.PATCH)"
    fi
    if ! git -C "$REPO" rev-parse --verify "${BASE_TAG_OVERRIDE}^{commit}" >/dev/null 2>&1; then
        die "Base tag not found or not a commit: ${BASE_TAG_OVERRIDE}"
    fi
    BASE_TAG="$BASE_TAG_OVERRIDE"
else
    # 1. Idempotency: if REV already has a strict SemVer tag pointing at it, do not re-tag.
    EXISTING_TAG="$(
        git -C "$REPO" tag --points-at "$REV" 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname \
            | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
            | head -n 1 || true
    )"
    if [[ -n "$EXISTING_TAG" ]]; then
        emit_output "false" "already_tagged" "$EXISTING_TAG" "none" "${EXISTING_TAG#v}" "$EXISTING_TAG"
        exit 0
    fi

    # 2. Skip marker on REV's commit message.
    BASE_TAG="$(find_latest_base_tag)"
    if [[ -z "$BASE_TAG" ]]; then
        BASE_TAG="none"
        BASE_VERSION="0.0.0"
        BASE_TAG_OUT="v0.0.0"
    else
        BASE_VERSION="${BASE_TAG#v}"
        BASE_TAG_OUT="$BASE_TAG"
    fi

    HEAD_MSG="$(git -C "$REPO" log -1 --format=%B "$REV")"
    if printf '%s\n' "$HEAD_MSG" | grep -Eiq '\[(skip|no) release\]'; then
        emit_output "false" "skip_release" "$BASE_TAG" "none" "$BASE_VERSION" "$BASE_TAG_OUT"
        exit 0
    fi
fi

if [[ "$BASE_TAG" == "none" ]]; then
    BASE_VERSION="0.0.0"
    RANGE="$REV"
else
    BASE_VERSION="${BASE_TAG#v}"
    RANGE="${BASE_TAG}..${REV}"
fi

COMMIT_COUNT="$(git -C "$REPO" rev-list --count "$RANGE")"
if [[ "$COMMIT_COUNT" -eq 0 ]]; then
    emit_output "false" "no_commits" "$BASE_TAG" "none" "$BASE_VERSION" "v${BASE_VERSION}"
    exit 0
fi

RS_CHAR="$(printf '\036')"
BUMP="$(
    git -C "$REPO" log --format='%x1e%s%n%b' "$RANGE" \
        | awk -v sep="$RS_CHAR" '
            function promote(level) {
                if (level > max_level) {
                    max_level = level
                }
            }
            BEGIN {
                max_level = 0
                in_commit = 0
            }
            {
                sub(/\r$/, "")
                if (substr($0, 1, 1) == sep) {
                    subject = substr($0, 2)
                    in_commit = 1
                    if (subject ~ /^[A-Za-z][A-Za-z0-9_-]*(\([^)]+\))?!:[[:space:]]/) {
                        promote(3)
                    } else if (subject ~ /^[Ff][Ee][Aa][Tt](\([^)]+\))?:[[:space:]]/) {
                        promote(2)
                    } else {
                        promote(1)
                    }
                    next
                }
                if (in_commit && $0 ~ /^BREAKING[ -]CHANGE:[[:space:]]/) {
                    promote(3)
                }
            }
            END {
                if (max_level == 3) {
                    print "major"
                } else if (max_level == 2) {
                    print "minor"
                } else if (max_level == 1) {
                    print "patch"
                }
            }
        '
)"

if [[ -z "$BUMP" ]]; then
    die "Failed to classify commits in range: ${RANGE}"
fi

IFS='.' read -r MAJOR MINOR PATCH <<< "$BASE_VERSION"
case "$BUMP" in
    major)
        VERSION="$((10#$MAJOR + 1)).0.0"
        ;;
    minor)
        VERSION="${MAJOR}.$((10#$MINOR + 1)).0"
        ;;
    patch)
        VERSION="${MAJOR}.${MINOR}.$((10#$PATCH + 1))"
        ;;
    *)
        die "Unexpected bump type: ${BUMP}"
        ;;
esac

TAG="v${VERSION}"
emit_output "true" "ok" "$BASE_TAG" "$BUMP" "$VERSION" "$TAG"
