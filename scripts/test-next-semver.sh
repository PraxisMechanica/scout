#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NEXT_SEMVER="${SCRIPT_DIR}/next-semver.sh"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/next-semver-test.XXXXXX")"
cleanup() {
    rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

export GIT_AUTHOR_NAME="Test Author"
export GIT_AUTHOR_EMAIL="test@example.com"
export GIT_COMMITTER_NAME="Test Author"
export GIT_COMMITTER_EMAIL="test@example.com"

PASS_COUNT=0
FAIL_COUNT=0

fail() {
    local name="$1"
    local msg="$2"
    printf 'FAIL: %s\n      %s\n' "$name" "$msg" >&2
    FAIL_COUNT=$((FAIL_COUNT + 1))
}

pass() {
    local name="$1"
    printf 'PASS: %s\n' "$name"
    PASS_COUNT=$((PASS_COUNT + 1))
}

new_repo() {
    local dir
    dir="$(mktemp -d "${TMP_ROOT}/repo.XXXXXX")"
    git -C "$dir" init -q
    printf '%s\n' "$dir"
}

commit_msg() {
    local repo="$1"
    local subject="$2"
    local body="${3:-}"
    if [[ -n "$body" ]]; then
        git -C "$repo" commit --allow-empty -q -m "$subject" -m "$body"
    else
        git -C "$repo" commit --allow-empty -q -m "$subject"
    fi
}

assert_eq() {
    local name="$1"
    local actual="$2"
    local expected="$3"
    if [[ "$actual" != "$expected" ]]; then
        fail "$name" "expected: $(printf '%q' "$expected"), got: $(printf '%q' "$actual")"
        return 1
    fi
    return 0
}

assert_env() {
    local name="$1"
    local repo="$2"
    local expected="$3"
    shift 3
    local actual
    if ! actual="$("$NEXT_SEMVER" --repo "$repo" --format env "$@")"; then
        fail "$name" "next-semver.sh exited non-zero"
        return
    fi
    if assert_eq "$name" "$actual" "$expected"; then
        pass "$name"
    fi
}

make_tagged_repo() {
    local base_tag="$1"
    local repo
    repo="$(new_repo)"
    commit_msg "$repo" "chore: initial commit"
    git -C "$repo" tag "$base_tag"
    printf '%s\n' "$repo"
}

# 1. feat: add tabs on v0.2.0 -> v0.3.0 (minor)
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "feat: add tabs"
assert_env "1. feat: add tabs on v0.2.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=minor
VERSION=0.3.0
TAG=v0.3.0"

# 2. feat(hud): scoped feature on v0.2.0 -> v0.3.0 (minor)
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "feat(hud): scoped feature"
assert_env "2. feat(hud): scoped feature on v0.2.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=minor
VERSION=0.3.0
TAG=v0.3.0"

# 3. FEAT(hud): uppercase feat on v0.2.0 -> v0.3.0 (minor)
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "FEAT(hud): uppercase feat"
assert_env "3. FEAT(hud): uppercase feat on v0.2.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=minor
VERSION=0.3.0
TAG=v0.3.0"

# 4. fix: nil guard on v0.2.0 -> v0.2.1 (patch)
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "fix: nil guard"
assert_env "4. fix: nil guard on v0.2.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=patch
VERSION=0.2.1
TAG=v0.2.1"

# 5. docs: polish readme on v0.2.0 -> v0.2.1 (patch)
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "docs: polish readme"
assert_env "5. docs: polish readme on v0.2.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=patch
VERSION=0.2.1
TAG=v0.2.1"

# 6. chore(ci): tidy cache on v0.2.0 -> v0.2.1 (patch)
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "chore(ci): tidy cache"
assert_env "6. chore(ci): tidy cache on v0.2.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=patch
VERSION=0.2.1
TAG=v0.2.1"

# 7. Non-conventional commit Update icons on v0.2.0 -> v0.2.1 (patch)
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "Update icons"
assert_env "7. non-conventional commit on v0.2.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=patch
VERSION=0.2.1
TAG=v0.2.1"

# 8. feat!: drop macOS 13 on v0.2.0 -> v1.0.0 (major)
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "feat!: drop macOS 13"
assert_env "8. feat!: breaking on v0.2.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=major
VERSION=1.0.0
TAG=v1.0.0"

# 9. fix(db)!: rebuild schema on v1.2.3 -> v2.0.0 (major)
repo="$(make_tagged_repo v1.2.3)"
commit_msg "$repo" "fix(db)!: rebuild schema"
assert_env "9. fix(db)!: breaking on v1.2.3" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v1.2.3
BUMP=major
VERSION=2.0.0
TAG=v2.0.0"

# 10. refactor: rewrite index with BREAKING CHANGE: footer on v0.2.3 -> v1.0.0 (major)
repo="$(make_tagged_repo v0.2.3)"
commit_msg "$repo" "refactor: rewrite index" "Some context.

BREAKING CHANGE: index format v2"
assert_env "10. BREAKING CHANGE: footer on v0.2.3" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.3
BUMP=major
VERSION=1.0.0
TAG=v1.0.0"

# 11. fix: migrate settings with BREAKING-CHANGE: footer on v1.4.2 -> v2.0.0 (major)
repo="$(make_tagged_repo v1.4.2)"
commit_msg "$repo" "fix: migrate settings" "BREAKING-CHANGE: removed old key"
assert_env "11. BREAKING-CHANGE: footer on v1.4.2" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v1.4.2
BUMP=major
VERSION=2.0.0
TAG=v2.0.0"

# 12. Lowercase breaking change: in body -> stays patch
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "fix: clarify wording" "breaking change: this is lowercase so not major"
assert_env "12. lowercase breaking change: stays patch" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=patch
VERSION=0.2.1
TAG=v0.2.1"

# 13. Multi-commit range (fix: + feat: + docs:) -> minor
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "fix: guard nil"
commit_msg "$repo" "feat: add hotkey"
commit_msg "$repo" "docs: update guide"
assert_env "13. multi-commit fix+feat+docs -> minor" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=minor
VERSION=0.3.0
TAG=v0.3.0"

# 14. Multi-commit range (fix: + feat: + refactor!:) -> major
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "fix: guard nil"
commit_msg "$repo" "feat: add hotkey"
commit_msg "$repo" "refactor!: change plugin protocol"
assert_env "14. multi-commit fix+feat+refactor! -> major" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=major
VERSION=1.0.0
TAG=v1.0.0"

# 15. Fresh repo with NO prior tags
repo="$(new_repo)"
commit_msg "$repo" "feat: initial feature"
assert_env "15a. fresh repo feat: -> v0.1.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=none
BUMP=minor
VERSION=0.1.0
TAG=v0.1.0"

repo="$(new_repo)"
commit_msg "$repo" "fix: initial fix"
assert_env "15b. fresh repo fix: -> v0.0.1" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=none
BUMP=patch
VERSION=0.0.1
TAG=v0.0.1"

repo="$(new_repo)"
commit_msg "$repo" "feat!: initial breaking"
assert_env "15c. fresh repo feat!: -> v1.0.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=none
BUMP=major
VERSION=1.0.0
TAG=v1.0.0"

# 16. Ignores non-SemVer tags (notes-v1, v0.2.0-beta.1)
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "chore: draft notes"
git -C "$repo" tag "notes-v1"
commit_msg "$repo" "chore: beta build"
git -C "$repo" tag "v0.2.0-beta.1"
commit_msg "$repo" "fix: stable fix"
assert_env "16. ignores non-SemVer tags" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=patch
VERSION=0.2.1
TAG=v0.2.1"

# 17. Double-digit SemVer tag sorting (v0.9.0 vs v0.10.0)
repo="$(make_tagged_repo v0.9.0)"
commit_msg "$repo" "feat: tenth minor"
git -C "$repo" tag "v0.10.0"
commit_msg "$repo" "fix: after v0.10.0"
assert_env "17. sorts v0.10.0 above v0.9.0" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.10.0
BUMP=patch
VERSION=0.10.1
TAG=v0.10.1"

# 18. HEAD already tagged with v0.2.0 -> SHOULD_TAG=false, REASON=already_tagged
repo="$(make_tagged_repo v0.2.0)"
assert_env "18. already tagged HEAD" "$repo" \
"SHOULD_TAG=false
REASON=already_tagged
BASE_TAG=v0.2.0
BUMP=none
VERSION=0.2.0
TAG=v0.2.0"

# 19. [skip release] and [NO RELEASE] in head commit -> SHOULD_TAG=false, REASON=skip_release
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "chore: bump notes [skip release]"
assert_env "19a. [skip release] marker" "$repo" \
"SHOULD_TAG=false
REASON=skip_release
BASE_TAG=v0.2.0
BUMP=none
VERSION=0.2.0
TAG=v0.2.0"

repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "docs: typo fix" "Footer note [NO RELEASE]"
assert_env "19b. [NO RELEASE] marker in body" "$repo" \
"SHOULD_TAG=false
REASON=skip_release
BASE_TAG=v0.2.0
BUMP=none
VERSION=0.2.0
TAG=v0.2.0"

# 20. Squash-merge body rules
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "docs: refresh readme (#9)" "* feat: sub-commit
* fix: another sub-commit"
assert_env "20a. squash-merge bulleted * feat: stays patch" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=patch
VERSION=0.2.1
TAG=v0.2.1"

repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "docs: refresh readme (#10)" "* chore: cleanup

BREAKING CHANGE: removed flag"
assert_env "20b. squash-merge col-0 BREAKING CHANGE: -> major" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=major
VERSION=1.0.0
TAG=v1.0.0"

# 21. Output formats and exit codes
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "feat: add command"

out_tag="$("$NEXT_SEMVER" --repo "$repo" --format tag)"
out_ver="$("$NEXT_SEMVER" --repo "$repo" --format version)"
out_bump="$("$NEXT_SEMVER" --repo "$repo" --format bump)"
out_default="$("$NEXT_SEMVER" --repo "$repo")"
if assert_eq "21a. --format tag" "$out_tag" "v0.3.0" && \
   assert_eq "21b. --format default" "$out_default" "v0.3.0" && \
   assert_eq "21c. --format version" "$out_ver" "0.3.0" && \
   assert_eq "21d. --format bump" "$out_bump" "minor"; then
    pass "21. output formats (tag/default/version/bump)"
fi

# --base-tag override with 0 commits -> SHOULD_TAG=false, REASON=no_commits
repo="$(make_tagged_repo v0.2.0)"
assert_env "21e. --base-tag at HEAD -> no_commits" "$repo" \
"SHOULD_TAG=false
REASON=no_commits
BASE_TAG=v0.2.0
BUMP=none
VERSION=0.2.0
TAG=v0.2.0" \
--base-tag v0.2.0

# --base-tag override pointing to older tag bypasses already_tagged on HEAD
repo="$(make_tagged_repo v0.2.0)"
commit_msg "$repo" "feat: something"
git -C "$repo" tag "v0.3.0"
assert_env "21f. --base-tag overrides already_tagged check" "$repo" \
"SHOULD_TAG=true
REASON=ok
BASE_TAG=v0.2.0
BUMP=minor
VERSION=0.3.0
TAG=v0.3.0" \
--base-tag v0.2.0

# Invalid --format exits non-zero
if "$NEXT_SEMVER" --repo "$repo" --format bogus >/dev/null 2>&1; then
    fail "21g. invalid --format exits non-zero" "expected non-zero exit code"
else
    pass "21g. invalid --format exits non-zero"
fi

# --help exits 0
if "$NEXT_SEMVER" --help >/dev/null 2>&1; then
    pass "21h. --help exits 0"
else
    fail "21h. --help exits 0" "expected exit code 0"
fi

printf '\nSummary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
if [[ "$FAIL_COUNT" -ne 0 ]]; then
    exit 1
fi
