#!/bin/bash
# test_pilot_create_runner.sh — verify sandbox-pilot/run-all.sh's aggregation
# contract (TESTPLAN.md scenarios 1-11).
#
# Scenarios that invoke run-all.sh operate on an isolated temp copy of
# sandbox-pilot/ (never mutates the tracked directory in the repo checkout).
# Scenarios 8-11 are static checks against the real tracked file.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_DIR/sandbox-pilot/run-all.sh"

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
    d="$(mktemp -d "${TMPDIR:-/tmp}/test-run-all-XXXXXX")"
    mkdir -p "$d/sandbox-pilot"
    cp "$REPO_DIR/sandbox-pilot/greeting.sh" "$REPO_DIR/sandbox-pilot/timestamp.sh" \
        "$REPO_DIR/sandbox-pilot/fortune.sh" "$REPO_DIR/sandbox-pilot/wave.sh" \
        "$SCRIPT" "$d/sandbox-pilot/"
    chmod +x "$d/sandbox-pilot/"*.sh
    echo "$d"
}

echo "Running pilot-create-runner tests..."
echo ""

# ---------------------------------------------------------------------------
# Scenario 1: happy path
# ---------------------------------------------------------------------------
test_s1() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && bash sandbox-pilot/run-all.sh) || return 1
    grep -q "hello from greeting" "$d/sandbox-pilot/output.log" || return 1
    grep -qE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z' "$d/sandbox-pilot/output.log" || return 1
    grep -q "love what you do" "$d/sandbox-pilot/output.log" || return 1
    grep -q "(wave) hello" "$d/sandbox-pilot/output.log" || return 1
    return 0
}
check "S1: happy path — output.log contains all four outputs, exit 0" test_s1

# ---------------------------------------------------------------------------
# Scenario 2: fixed invocation order greeting -> timestamp -> fortune -> wave
# ---------------------------------------------------------------------------
test_s2() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    (cd "$d" && bash sandbox-pilot/run-all.sh) || return 1
    local l1 l2 l3 l4
    l1=$(grep -n "hello from greeting" "$d/sandbox-pilot/output.log" | head -1 | cut -d: -f1)
    l2=$(grep -nE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z' "$d/sandbox-pilot/output.log" | head -1 | cut -d: -f1)
    l3=$(grep -n "love what you do" "$d/sandbox-pilot/output.log" | head -1 | cut -d: -f1)
    l4=$(grep -n "(wave) hello" "$d/sandbox-pilot/output.log" | head -1 | cut -d: -f1)
    [[ -n "$l1" && -n "$l2" && -n "$l3" && -n "$l4" ]] || return 1
    [[ "$l1" -lt "$l2" && "$l2" -lt "$l3" && "$l3" -lt "$l4" ]] || return 1
    return 0
}
check "S2: invocation order is greeting -> timestamp -> fortune -> wave" test_s2

# ---------------------------------------------------------------------------
# Scenario 3: missing dependency — fail-closed, earlier output preserved
# ---------------------------------------------------------------------------
test_s3() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    rm "$d/sandbox-pilot/timestamp.sh"
    local rc=0
    (cd "$d" && bash sandbox-pilot/run-all.sh) >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || return 1
    [[ -f "$d/sandbox-pilot/output.log" ]] || return 1
    grep -q "hello from greeting" "$d/sandbox-pilot/output.log" || return 1
    grep -q "love what you do" "$d/sandbox-pilot/output.log" && return 1
    grep -q "(wave) hello" "$d/sandbox-pilot/output.log" && return 1
    return 0
}
check "S3: missing dependency aborts non-zero; only earlier output captured" test_s3

# ---------------------------------------------------------------------------
# Scenario 4: mid-run failure — present script exits non-zero
# ---------------------------------------------------------------------------
test_s4() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    printf '#!/usr/bin/env bash\nexit 1\n' > "$d/sandbox-pilot/fortune.sh"
    chmod +x "$d/sandbox-pilot/fortune.sh"
    local rc=0
    (cd "$d" && bash sandbox-pilot/run-all.sh) >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]] || return 1
    grep -q "hello from greeting" "$d/sandbox-pilot/output.log" || return 1
    grep -qE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z' "$d/sandbox-pilot/output.log" || return 1
    grep -q "(wave) hello" "$d/sandbox-pilot/output.log" && return 1
    return 0
}
check "S4: mid-run failure aborts non-zero; output.log has only pre-failure output" test_s4

# ---------------------------------------------------------------------------
# Scenario 5: present-but-non-executable sibling script still runs
# ---------------------------------------------------------------------------
test_s5() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    chmod -x "$d/sandbox-pilot/wave.sh"
    (cd "$d" && bash sandbox-pilot/run-all.sh) || return 1
    grep -q "(wave) hello" "$d/sandbox-pilot/output.log" || return 1
    return 0
}
check "S5: non-executable sibling script still runs (invoked via bash <path>)" test_s5

# ---------------------------------------------------------------------------
# Scenario 6: idempotent re-run — stale prior content fully overwritten
# ---------------------------------------------------------------------------
test_s6() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    echo "stale line from a previous run" > "$d/sandbox-pilot/output.log"
    (cd "$d" && bash sandbox-pilot/run-all.sh) || return 1
    grep -q "stale line from a previous run" "$d/sandbox-pilot/output.log" && return 1
    grep -q "hello from greeting" "$d/sandbox-pilot/output.log" || return 1
    return 0
}
check "S6: stale prior output.log content is fully overwritten" test_s6

# ---------------------------------------------------------------------------
# Scenario 7: caller does not redirect — run-all.sh owns the write
# ---------------------------------------------------------------------------
test_s7() {
    local d; d="$(make_fixture)"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    local caller_stdout
    caller_stdout=$(cd "$d" && bash sandbox-pilot/run-all.sh)
    [[ -z "$caller_stdout" ]] || return 1
    [[ -f "$d/sandbox-pilot/output.log" ]] || return 1
    grep -q "hello from greeting" "$d/sandbox-pilot/output.log" || return 1
    return 0
}
check "S7: run-all.sh owns the write to output.log; caller's own stdout is empty" test_s7

# ---------------------------------------------------------------------------
# Scenario 8: executable, git-tracked file (static check on real file)
# ---------------------------------------------------------------------------
test_s8() {
    test -f "$SCRIPT" || return 1
    test -x "$SCRIPT" || return 1
    (cd "$REPO_DIR" && git ls-files --error-unmatch sandbox-pilot/run-all.sh >/dev/null 2>&1) || return 1
    return 0
}
check "S8: run-all.sh exists as an executable, git-tracked file" test_s8

# ---------------------------------------------------------------------------
# Scenario 9: shebang + set -eu (static check on real file)
# ---------------------------------------------------------------------------
test_s9() {
    [[ "$(sed -n '1p' "$SCRIPT")" == "#!/usr/bin/env bash" ]] || return 1
    [[ "$(sed -n '2p' "$SCRIPT")" == "set -eu" ]] || return 1
    return 0
}
check "S9: file begins with '#!/usr/bin/env bash' then 'set -eu'" test_s9

# ---------------------------------------------------------------------------
# Scenario 10: line budget (static check on real file)
# ---------------------------------------------------------------------------
test_s10() {
    local lines
    lines=$(wc -l < "$SCRIPT")
    [[ "$lines" -le 20 ]] || return 1
    return 0
}
check "S10: run-all.sh is 20 lines or fewer" test_s10

# ---------------------------------------------------------------------------
# Scenario 11: no file other than run-all.sh created in the real checkout
# ---------------------------------------------------------------------------
test_s11() {
    local status_out
    status_out=$(cd "$REPO_DIR" && git status --porcelain -- sandbox-pilot/)
    echo "$status_out" | grep -q "output.log" && return 1
    if [[ -n "$status_out" ]]; then
        echo "$status_out" | grep -qv "run-all.sh" && return 1
    fi
    return 0
}
check "S11: no file other than run-all.sh appears under sandbox-pilot/ in git status" test_s11

echo ""
echo "Results: ${passed} passed, ${failed} failed"
[[ $failed -eq 0 ]]
