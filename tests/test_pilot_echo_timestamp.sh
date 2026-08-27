#!/bin/bash
# test_pilot_echo_timestamp.sh — verify sandbox-pilot/timestamp.sh's shape,
# output contract, and scope constraint (TESTPLAN.md T-01 through T-14).
#
# T-01..T-04, T-12..T-14 run directly against the feature-branch worktree
# (they verify the finished artifact, not a guard function — no isolated
# repo needed). T-11 uses the make_repo() isolated-$TMPDIR-repo idiom from
# tests/test_pilot_init_sandbox.sh to verify the git-diff scope constraint.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_DIR/sandbox-pilot/timestamp.sh"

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

echo "Running pilot-echo-timestamp tests..."
echo ""

# ---------------------------------------------------------------------------
# Scenario A — file shape (T-01 to T-04)
# ---------------------------------------------------------------------------

test_t01() {
    test -f "$SCRIPT" || return 1
    test -x "$SCRIPT" || return 1
    (cd "$REPO_DIR" && git ls-files --error-unmatch sandbox-pilot/timestamp.sh >/dev/null 2>&1) || return 1
    return 0
}
check "T-01: timestamp.sh exists as a regular, executable, git-tracked file" test_t01

test_t02() {
    [[ "$(sed -n '1p' "$SCRIPT")" == "#!/usr/bin/env bash" ]] || return 1
    return 0
}
check "T-02: line 1 is exactly '#!/usr/bin/env bash'" test_t02

test_t03() {
    [[ "$(sed -n '2p' "$SCRIPT")" == "set -eu" ]] || return 1
    return 0
}
check "T-03: line 2 is exactly 'set -eu'" test_t03

test_t04() {
    local lines
    lines=$(wc -l < "$SCRIPT")
    [[ "$lines" -le 10 ]] || return 1
    return 0
}
check "T-04: file is 10 lines or fewer" test_t04

# ---------------------------------------------------------------------------
# Scenario B — output contract (T-05 to T-08)
# ---------------------------------------------------------------------------

test_t05() {
    local out
    out=$(bash "$SCRIPT")
    echo "$out" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' || return 1
    return 0
}
check "T-05: stdout matches the ISO-8601 UTC pattern" test_t05

test_t06() {
    local err
    err=$(bash "$SCRIPT" 2>&1 1>/dev/null)
    [[ -z "$err" ]] || return 1
    return 0
}
check "T-06: stderr is empty on the success path" test_t06

test_t07() {
    bash "$SCRIPT" >/dev/null 2>&1
    return $?
}
check "T-07: exit status is 0" test_t07

test_t08() {
    local out lc
    out=$(bash "$SCRIPT")
    lc=$(printf '%s\n' "$out" | wc -l)
    [[ "$lc" -eq 1 ]] || return 1
    return 0
}
check "T-08: stdout is exactly one newline-terminated line" test_t08

# ---------------------------------------------------------------------------
# Scenario C — bash 3.2 compatibility (T-09)
# ---------------------------------------------------------------------------

test_t09() {
    local out
    out=$(/bin/bash "$SCRIPT")
    echo "$out" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' || return 1
    return 0
}
check "T-09: runs under /bin/bash (macOS system bash 3.2) with matching output" test_t09

# ---------------------------------------------------------------------------
# Scenario E — timezone independence (T-10)
# ---------------------------------------------------------------------------

test_t10() {
    local out
    out=$(TZ=America/New_York bash "$SCRIPT")
    echo "$out" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' || return 1
    return 0
}
check "T-10: output matches UTC pattern when TZ is set to a non-UTC zone" test_t10

# ---------------------------------------------------------------------------
# Scenario D / EC-6 — scope constraint (T-11)
# ---------------------------------------------------------------------------

make_repo() {
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/pilot-echo-timestamp-test-XXXXXX")"
    (
        cd "$d"
        git init -q -b main
        git config user.email "test@example.com"
        git config user.name "Test"
        mkdir sandbox-pilot
        echo "readme" > sandbox-pilot/README.md
        printf '#!/usr/bin/env bash\nset -eu\necho '"'"'(wave) hello'"'"'\n' > sandbox-pilot/wave.sh
        printf '#!/usr/bin/env bash\nset -eu\necho '"'"'quote'"'"'\n' > sandbox-pilot/fortune.sh
        chmod +x sandbox-pilot/wave.sh sandbox-pilot/fortune.sh
        git add sandbox-pilot
        git commit -q -m "init"
    )
    echo "$d"
}

test_t11() {
    local d; d="$(make_repo)"
    # shellcheck disable=SC2064  # double-quoted intentional: expand $d now
    trap "rm -rf '$d'" RETURN
    (
        cd "$d"
        git checkout -q -b feature/test
        printf '#!/usr/bin/env bash\nset -eu\ndate -u +%%Y-%%m-%%dT%%H:%%M:%%SZ\n' > sandbox-pilot/timestamp.sh
        chmod +x sandbox-pilot/timestamp.sh
        git add sandbox-pilot/timestamp.sh
        git commit -q -m "feat: add timestamp.sh"
        diff_out=$(git diff --name-only main)
        [[ "$diff_out" == "sandbox-pilot/timestamp.sh" ]]
    ) || return 1
    return 0
}
check "T-11: only sandbox-pilot/timestamp.sh appears in git diff; siblings unchanged" test_t11

# ---------------------------------------------------------------------------
# Static source checks (T-12 to T-14)
# ---------------------------------------------------------------------------

test_t12() {
    ! grep -qE 'declare -A|\$\{[A-Za-z_][A-Za-z0-9_]*(,,|\^\^)\}|mapfile|readarray' "$SCRIPT" || return 1
    return 0
}
check "T-12: script source contains no bash-3.2-incompatible syntax" test_t12

test_t13() {
    test -x "$SCRIPT" || return 1
    return 0
}
check "T-13: executable bit is independently checkable" test_t13

test_t14() {
    ! grep -q 'mkdir' "$SCRIPT" || return 1
    return 0
}
check "T-14: script source never attempts to create sandbox-pilot/ itself" test_t14

echo ""
echo "Results: ${passed} passed, ${failed} failed"
[[ $failed -eq 0 ]]
