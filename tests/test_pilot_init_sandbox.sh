#!/bin/bash
# test_pilot_init_sandbox.sh — verify the pilot-init-sandbox guard sequence
# and README content contract (TESTPLAN.md T-01 through T-21).
#
# All tests run in isolated $TMPDIR git repos — never touches the real repo.
# Covers:
#   Group 1 — C-2: pre-flight guard sequence (T-01 to T-11)
#   Group 2 — C-1: README content contract (T-12 to T-16)
#   Group 3 — scope constraint (T-17 to T-18)
#   Group 4 — test script wiring / cleanup (T-19 to T-21)
#
# Trap note: always use double-quoted traps ("rm -rf '$d'") so $d is expanded
# at registration time, not at fire time — avoids "d: unbound variable" errors
# when bash pops local vars before the RETURN trap handler runs.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

passed=0
failed=0

check() {
    local name="$1"
    shift
    if "$@"; then
        echo -e "${GREEN}✓${NC} $name"
        passed=$((passed + 1))
    else
        echo -e "${RED}✗${NC} $name"
        failed=$((failed + 1))
    fi
}

# run_task: guard sequence + README write; mirrors PLAN.md C-2 exactly.
# Defined with ( ) subshell syntax so set -euo pipefail is isolated.
run_task() (
    set -euo pipefail
    if test -L sandbox-pilot; then
        echo "sandbox-pilot exists as a symlink — cannot proceed (R-5)" >&2
        exit 1
    fi
    if test -e sandbox-pilot && ! test -d sandbox-pilot; then
        echo "sandbox-pilot exists as a non-directory entry — cannot proceed (R-5)" >&2
        exit 1
    fi
    if test -d sandbox-pilot; then
        echo "sandbox-pilot/ already exists — task cannot re-run before teardown (R-4)" >&2
        exit 1
    fi
    mkdir sandbox-pilot
    cat > sandbox-pilot/README.md << 'READMEEOF'
# sandbox-pilot

This directory is a **throwaway smoke-test artefact** created by the
`pilot-init-sandbox` task in the `pipeline-smoke-test` plan. Its lifetime
is exactly one plan run.

## Teardown

Phase 5 (`pilot-cleanup-sandbox`) removes this entire `sandbox-pilot/`
directory when the plan completes. Do not add files here that you wish to keep.
READMEEOF
    git add sandbox-pilot/README.md
)

# make_repo: create a fresh isolated git repo in $TMPDIR; print its path.
# Uses a subshell for the git-init block so the caller's CWD is never mutated.
make_repo() {
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/pilot-init-test-XXXXXX")"
    (
        cd "$d"
        git init -q -b main
        git config user.email "test@example.com"
        git config user.name "Test"
        touch .gitkeep
        git add .gitkeep
        git commit -q -m "init"
    )
    echo "$d"
}

echo "Running pilot-init-sandbox tests..."
echo ""

# ---------------------------------------------------------------------------
# Group 1 — C-2: Pre-flight Guard Sequence
# ---------------------------------------------------------------------------

# T-01: symlink pointing to /tmp
test_t01() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064  # double-quoted intentional: expand $d now
    trap "rm -rf '$d'" RETURN
    (cd "$d" && ln -s /tmp sandbox-pilot)
    (cd "$d" && run_task) 2>/dev/null && return 1 || return 0
}
check "T-01: guard fires when sandbox-pilot is a symlink to /tmp" test_t01

# T-02: symlink pointing inside the repo
test_t02() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && mkdir _docs && ln -s ./_docs sandbox-pilot)
    (cd "$d" && run_task) 2>/dev/null && return 1 || return 0
}
check "T-02: guard fires when sandbox-pilot is a symlink inside the repo" test_t02

# T-03: regular file at sandbox-pilot
test_t03() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && touch sandbox-pilot)
    (cd "$d" && run_task) 2>/dev/null && return 1 || return 0
}
check "T-03: guard fires when sandbox-pilot is a regular file" test_t03

# T-04: non-empty directory (existing.sh must survive)
test_t04() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && mkdir sandbox-pilot && touch sandbox-pilot/existing.sh)
    (cd "$d" && run_task) 2>/dev/null && return 1 || true
    [[ -f "$d/sandbox-pilot/existing.sh" ]] || return 1
    return 0
}
check "T-04: guard fires when sandbox-pilot/ is non-empty; contents unchanged" test_t04

# T-05: empty directory (failed prior run)
test_t05() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && mkdir sandbox-pilot)
    (cd "$d" && run_task) 2>/dev/null && return 1 || return 0
}
check "T-05: guard fires when sandbox-pilot/ is an empty directory" test_t05

# T-06: symlink guard emits error containing "symlink"
test_t06() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && ln -s /tmp sandbox-pilot)
    local err
    err=$( (cd "$d" && run_task) 2>&1 || true)
    echo "$err" | grep -qi "symlink" || return 1
    return 0
}
check "T-06: symlink guard emits error message containing 'symlink'" test_t06

# T-07: plain-file guard emits non-empty error message
test_t07() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && touch sandbox-pilot)
    local err
    err=$( (cd "$d" && run_task) 2>&1 || true)
    [[ -n "$err" ]] || return 1
    return 0
}
check "T-07: plain-file guard emits non-empty error message" test_t07

# T-08: directory guard emits error containing "already exists"
test_t08() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && mkdir sandbox-pilot)
    local err
    err=$( (cd "$d" && run_task) 2>&1 || true)
    echo "$err" | grep -qi "already exists" || return 1
    return 0
}
check "T-08: directory guard emits error containing 'already exists'" test_t08

# T-09: symlink guard leaves zero disk state (no README written alongside symlink)
test_t09() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && ln -s /tmp sandbox-pilot)
    (cd "$d" && run_task) 2>/dev/null || true
    [[ ! -f "$d/sandbox-pilot/README.md" ]] || return 1
    return 0
}
check "T-09: symlink guard leaves zero disk state" test_t09

# T-10: plain-file guard leaves original file intact (same byte count)
test_t10() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && printf 'sentinel' > sandbox-pilot)
    local before_size
    before_size=$(wc -c < "$d/sandbox-pilot")
    (cd "$d" && run_task) 2>/dev/null || true
    local after_size
    after_size=$(wc -c < "$d/sandbox-pilot")
    [[ "$before_size" -eq "$after_size" ]] || return 1
    return 0
}
check "T-10: plain-file guard leaves original file intact" test_t10

# T-11: all guards pass when path is absent — task exits 0
test_t11() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && run_task) || return 1
    return 0
}
check "T-11: all guards pass when sandbox-pilot absent — exit 0" test_t11

# ---------------------------------------------------------------------------
# Group 2 — C-1: README Content Contract
# ---------------------------------------------------------------------------

# T-12: README.md exists as a regular file after happy-path run
test_t12() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && run_task) || return 1
    test -f "$d/sandbox-pilot/README.md" || return 1
    return 0
}
check "T-12: sandbox-pilot/README.md exists as regular file" test_t12

# T-13: README.md is not a symlink
test_t13() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && run_task) || return 1
    ! test -L "$d/sandbox-pilot/README.md" || return 1
    return 0
}
check "T-13: sandbox-pilot/README.md is not a symlink" test_t13

# T-14: file contains "throwaway smoke-test artefact" verbatim (case-sensitive)
test_t14() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && run_task) || return 1
    local count
    count=$(grep -c "throwaway smoke-test artefact" "$d/sandbox-pilot/README.md")
    [[ "$count" -ge 1 ]] || return 1
    return 0
}
check "T-14: README contains 'throwaway smoke-test artefact' verbatim" test_t14

# T-15: file contains teardown notice naming Phase 5 or pilot-cleanup-sandbox
test_t15() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && run_task) || return 1
    local count
    count=$(grep -cE "(Phase 5|pilot-cleanup-sandbox)" "$d/sandbox-pilot/README.md")
    [[ "$count" -ge 1 ]] || return 1
    return 0
}
check "T-15: README contains teardown notice (Phase 5 or pilot-cleanup-sandbox)" test_t15

# T-16: file is staged (tracked by git) — git status shows A
test_t16() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && run_task) || return 1
    (cd "$d" && git status --porcelain) | grep -q "^A.*sandbox-pilot/README.md" || return 1
    return 0
}
check "T-16: README is staged (git status --porcelain shows A  sandbox-pilot/README.md)" test_t16

# ---------------------------------------------------------------------------
# Group 3 — C-1 & C-2: Scope Constraint
# ---------------------------------------------------------------------------

# T-17: only sandbox-pilot/README.md appears in git diff --name-only main
test_t17() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (
        cd "$d"
        git checkout -q -b feature/test
        run_task
        git commit -q -m "feat: init"
        diff_out=$(git diff --name-only main)
        [[ "$diff_out" == "sandbox-pilot/README.md" ]]
    ) || return 1
    return 0
}
check "T-17: only sandbox-pilot/README.md appears in git diff --name-only main" test_t17

# T-18: no paths outside sandbox-pilot/ appear in diff
test_t18() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (
        cd "$d"
        git checkout -q -b feature/test2
        run_task
        git commit -q -m "feat: init"
        # grep -v exits 1 when all lines match (no out-of-scope paths found) → pass
        ! git diff --name-only main | grep -v "^sandbox-pilot/"
    ) || return 1
    return 0
}
check "T-18: no paths outside sandbox-pilot/ appear in diff" test_t18

# ---------------------------------------------------------------------------
# Group 4 — C-3: Test Script Wiring / Cleanup
# ---------------------------------------------------------------------------

# T-19: harness exits non-zero when any check() call fails (genuine meta-test).
# Runs a mini harness in a subprocess that records one failure and checks the
# [[ $failed -eq 0 ]] gate exits non-zero — proves the harness wiring, not just
# the guard logic already covered by T-05.
test_t19() {
    bash -c '
        passed=0; failed=0
        check() { local n="$1"; shift; if "$@"; then passed=$((passed+1)); else failed=$((failed+1)); fi; }
        check "always-fails" false
        [[ $failed -eq 0 ]]
    ' 2>/dev/null && return 1 || return 0
}
check "T-19: harness exits non-zero when a check() call fails (meta)" test_t19

# T-20: this script is invoked via bash in tests/smoke.sh (not just mentioned in a comment)
test_t20() {
    grep -qE "bash tests/test_pilot_init_sandbox\.sh" "$REPO_DIR/tests/smoke.sh" || return 1
    return 0
}
check "T-20: bash tests/test_pilot_init_sandbox.sh is invoked in tests/smoke.sh" test_t20

# T-21: double-quoted RETURN trap fires and removes the temp dir when the
# registering function returns — uses the exact "local d; trap ... RETURN" idiom
# used by test_t01..test_t18, not a helper-function indirection.
test_t21() {
    local saved_path
    _idiom_fn() {
        local d
        d="$(mktemp -d "${TMPDIR:-/tmp}/pilot-init-trap-XXXXXX")"
        # shellcheck disable=SC2064
        trap "rm -rf '$d'" RETURN
        saved_path="$d"
    }
    _idiom_fn
    unset -f _idiom_fn
    [[ ! -d "$saved_path" ]] || { rm -rf "$saved_path"; return 1; }
    return 0
}
check "T-21: double-quoted RETURN trap fires and removes temp dir on function return" test_t21

echo ""
echo "Results: ${passed} passed, ${failed} failed"
[[ $failed -eq 0 ]]
