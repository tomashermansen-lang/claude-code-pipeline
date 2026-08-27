#!/bin/bash
# test_pilot_verify_output.sh — verify pilot-verify-output's caller-side
# commit gate (TESTPLAN.md scenarios S1-S12).
#
# Exercises tests/lib/gate_commit.sh's gate_commit(exit_code, log_path)
# against isolated mktemp fixtures — never mutates the tracked
# sandbox-pilot/ directory. Scenarios S8-S11 are static, read-only checks
# against the real tracked repo. Does not re-test run-all.sh's own
# internal behaviour (ordering, fail-closed-on-missing-dependency, etc.) —
# that surface is covered by tests/test_pilot_create_runner.sh.
#
# Trap note: always use double-quoted traps ("rm -rf '$d'") so $d is
# expanded at registration time, not at fire time.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_DIR/sandbox-pilot/run-all.sh"

# shellcheck disable=SC1091
source "$REPO_DIR/tests/lib/gate_commit.sh"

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

# make_fixture: isolated temp copy of sandbox-pilot/ with all four sibling
# scripts plus run-all.sh. Prints the temp dir path.
make_fixture() {
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/test-verify-output-XXXXXX")"
    mkdir -p "$d/sandbox-pilot"
    cp "$REPO_DIR/sandbox-pilot/greeting.sh" "$REPO_DIR/sandbox-pilot/timestamp.sh" \
        "$REPO_DIR/sandbox-pilot/fortune.sh" "$REPO_DIR/sandbox-pilot/wave.sh" \
        "$SCRIPT" "$d/sandbox-pilot/"
    chmod +x "$d/sandbox-pilot/"*.sh
    echo "$d"
}

echo "Running pilot-verify-output tests..."
echo ""

# ---------------------------------------------------------------------------
# Scenario 1: happy path — real fixture run, gate_commit returns 0
# ---------------------------------------------------------------------------
test_s1() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    local rc=0
    (cd "$d" && bash sandbox-pilot/run-all.sh) || rc=$?
    gate_commit "$rc" "$d/sandbox-pilot/output.log"
}
check "S1: happy path — real fixture run, gate_commit returns 0" test_s1

# ---------------------------------------------------------------------------
# Scenario 2: fail-closed on non-zero exit, partial file present
# ---------------------------------------------------------------------------
test_s2() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    rm "$d/sandbox-pilot/timestamp.sh"
    local rc=0
    (cd "$d" && bash sandbox-pilot/run-all.sh) >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || return 1
    [[ -f "$d/sandbox-pilot/output.log" ]] || return 1
    ! gate_commit "$rc" "$d/sandbox-pilot/output.log"
}
check "S2: fail-closed on non-zero exit despite partial output.log present" test_s2

# ---------------------------------------------------------------------------
# Scenario 3: fail-closed on content mismatch despite exit 0
# ---------------------------------------------------------------------------
test_s3() {
    local d; d="$(mktemp -d "${TMPDIR:-/tmp}/test-verify-output-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    printf 'hello from greeting\n2026-08-27T00:00:00Z\n(wave) hello\n' > "$d/output.log"
    ! gate_commit 0 "$d/output.log"
}
check "S3: fail-closed on content mismatch despite exit 0 (missing substring)" test_s3

# ---------------------------------------------------------------------------
# Scenario 4: timestamp regex boundary — date-only string rejected
# ---------------------------------------------------------------------------
test_s4() {
    local d; d="$(mktemp -d "${TMPDIR:-/tmp}/test-verify-output-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    printf 'hello from greeting\n2026-08-27\nlove what you do\n(wave) hello\n' > "$d/output.log"
    ! gate_commit 0 "$d/output.log"
}
check "S4: timestamp regex boundary — date-only string rejected" test_s4

# ---------------------------------------------------------------------------
# Scenario 5: substring exactness — case/partial near-matches rejected
# ---------------------------------------------------------------------------
test_s5() {
    local d; d="$(mktemp -d "${TMPDIR:-/tmp}/test-verify-output-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    printf 'Hello From Greeting\n2026-08-27T00:00:00Z\nloves what you do\n(wave) hello\n' > "$d/output.log"
    ! gate_commit 0 "$d/output.log"
}
check "S5: substring exactness — case/partial near-matches rejected" test_s5

# ---------------------------------------------------------------------------
# Scenario 6: script deleted entirely — exit 127, gate_commit returns 1
# ---------------------------------------------------------------------------
test_s6() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    rm "$d/sandbox-pilot/run-all.sh"
    local rc=0
    (cd "$d" && bash sandbox-pilot/run-all.sh) >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || return 1
    ! gate_commit "$rc" "$d/sandbox-pilot/output.log"
}
check "S6: script deleted entirely — exit 127, gate_commit returns 1" test_s6

# ---------------------------------------------------------------------------
# Scenario 7: idempotent re-run — three consecutive runs all gate_commit=0
# ---------------------------------------------------------------------------
test_s7() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    local rc
    for _ in 1 2 3; do
        rc=0
        (cd "$d" && bash sandbox-pilot/run-all.sh) || rc=$?
        gate_commit "$rc" "$d/sandbox-pilot/output.log" || return 1
    done
    return 0
}
check "S7: idempotent re-run — differing timestamps never fail the gate" test_s7

# ---------------------------------------------------------------------------
# Scenario 8: no second redirection (static, real repo)
# ---------------------------------------------------------------------------
test_s8() {
    local count
    count=$(grep -c '> sandbox-pilot/output.log' "$SCRIPT")
    [[ "$count" -eq 1 ]]
}
check "S8: run-all.sh has exactly one redirection to output.log" test_s8

# ---------------------------------------------------------------------------
# Scenario 9: not-gitignored precondition (static, real repo)
# ---------------------------------------------------------------------------
test_s9() {
    (cd "$REPO_DIR" && git check-ignore -v sandbox-pilot/output.log) && return 1
    return 0
}
check "S9: sandbox-pilot/output.log is not excluded by .gitignore" test_s9

# ---------------------------------------------------------------------------
# Scenario 10: no collateral script changes (static, real repo, pre-commit)
# ---------------------------------------------------------------------------
test_s10() {
    local status_out
    status_out=$(cd "$REPO_DIR" && git status --porcelain -- sandbox-pilot/)
    if [[ -n "$status_out" ]]; then
        echo "$status_out" | grep -qv "output.log" && return 1
    fi
    return 0
}
check "S10: no sibling script shows as modified under sandbox-pilot/" test_s10

# ---------------------------------------------------------------------------
# Scenario 11: test file wiring — registered in tests/smoke.sh
# ---------------------------------------------------------------------------
test_s11() {
    grep -qE "bash tests/test_pilot_verify_output\.sh" "$REPO_DIR/tests/smoke.sh"
}
check "S11: registered in tests/smoke.sh" test_s11

# ---------------------------------------------------------------------------
# Scenario 12: R6 force-add branch — gitignore match correctly detected
# ---------------------------------------------------------------------------
test_s12() {
    local d; d="$(mktemp -d "${TMPDIR:-/tmp}/test-verify-output-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (
        cd "$d" || exit 1
        git init -q .
        echo "sandbox-pilot/output.log" > .gitignore
        git add .gitignore
        git -c user.email=test@test -c user.name=test commit -q -m init
        git check-ignore -v sandbox-pilot/output.log >/dev/null
    )
}
check "S12: R6 force-add branch — .gitignore match is correctly detected" test_s12

echo ""
echo "Results: ${passed} passed, ${failed} failed"
[[ $failed -eq 0 ]]
