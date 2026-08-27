#!/usr/bin/env bash
# test-hook-rotation.sh — sessions.jsonl rotation with generations.
#
# Interim fix 2026-08-27: the 1MB single-generation rotation was a
# parse-speed guard that silently became a ~1-day retention policy
# (first observed as "why do metrics only go back ~24h?"). New
# contract: rotate at SESSIONS_ROTATE_BYTES (default 5MB), keep
# SESSIONS_ROTATE_GENERATIONS generations (default 4, .1 newest →
# .4 oldest, oldest dropped). Readers still parse only the active
# file, so the caps trade disk (cheap) for history, not CPU.
#
# Mirrors test-hook.sh conventions: TEST_DATA_DIR fixture, hook
# invoked via stdin JSON + DASHBOARD_DATA_DIR, assert_eq helpers.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/../hooks/report-status.sh"
TMPDIR_BASE="${TMPDIR:-/tmp}"

TOTAL=0; PASS=0; FAIL=0

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  TOTAL=$((TOTAL + 1))
  if [ "$expected" = "$actual" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "  FAIL: $label"
    echo "    expected: $expected"
    echo "    actual:   $actual"
  fi
}

new_fixture() {
  TEST_DATA_DIR="$TMPDIR_BASE/rot-$$-$RANDOM"
  mkdir -p "$TEST_DATA_DIR"
  TEST_JSONL="$TEST_DATA_DIR/sessions.jsonl"
}

fire_event() {
  echo '{"session_id":"rot-test","cwd":"'"$HOME"'","hook_event_name":"Stop"}' \
    | DASHBOARD_DATA_DIR="$TEST_DATA_DIR" \
      SESSIONS_ROTATE_BYTES="${1:-500}" \
      SESSIONS_ROTATE_GENERATIONS="${2:-4}" \
      bash "$HOOK" 2>/dev/null
}

# ── R1: below threshold → no rotation ──────────────────────────────
new_fixture
printf 'small\n' > "$TEST_JSONL"
fire_event 500 4
assert_eq "R1: no .1 below threshold" "no" "$([ -f "$TEST_JSONL.1" ] && echo yes || echo no)"

# ── R2: above threshold → current becomes .1, fresh active file ────
new_fixture
head -c 600 /dev/zero | tr '\0' 'x' > "$TEST_JSONL"
printf '\nOLD-ACTIVE\n' >> "$TEST_JSONL"
fire_event 500 4
assert_eq "R2a: .1 created"            "yes" "$([ -f "$TEST_JSONL.1" ] && echo yes || echo no)"
assert_eq "R2b: .1 holds old content"  "yes" "$(grep -q OLD-ACTIVE "$TEST_JSONL.1" && echo yes || echo no)"
assert_eq "R2c: active file is fresh"  "no"  "$(grep -q OLD-ACTIVE "$TEST_JSONL" 2>/dev/null && echo yes || echo no)"
assert_eq "R2d: new event in active"   "yes" "$(grep -q rot-test "$TEST_JSONL" 2>/dev/null && echo yes || echo no)"

# ── R3: generation shift .1→.2→.3→.4 ───────────────────────────────
new_fixture
head -c 600 /dev/zero | tr '\0' 'x' > "$TEST_JSONL"
printf '\nGEN-ACTIVE\n' >> "$TEST_JSONL"
printf 'GEN-1\n' > "$TEST_JSONL.1"
printf 'GEN-2\n' > "$TEST_JSONL.2"
printf 'GEN-3\n' > "$TEST_JSONL.3"
fire_event 500 4
assert_eq "R3a: .1 = old active" "yes" "$(grep -q GEN-ACTIVE "$TEST_JSONL.1" && echo yes || echo no)"
assert_eq "R3b: .2 = old .1"     "GEN-1" "$(head -1 "$TEST_JSONL.2" 2>/dev/null)"
assert_eq "R3c: .3 = old .2"     "GEN-2" "$(head -1 "$TEST_JSONL.3" 2>/dev/null)"
assert_eq "R3d: .4 = old .3"     "GEN-3" "$(head -1 "$TEST_JSONL.4" 2>/dev/null)"

# ── R4: oldest generation dropped ──────────────────────────────────
new_fixture
head -c 600 /dev/zero | tr '\0' 'x' > "$TEST_JSONL"
printf 'GEN-1\n' > "$TEST_JSONL.1"
printf 'GEN-2\n' > "$TEST_JSONL.2"
printf 'GEN-3\n' > "$TEST_JSONL.3"
printf 'GEN-4-OLDEST\n' > "$TEST_JSONL.4"
fire_event 500 4
assert_eq "R4: old .4 gone (holds old .3 now)" "GEN-3" "$(head -1 "$TEST_JSONL.4" 2>/dev/null)"

# ── R5: garbage env → fail-silent, hook still exits 0 and appends ──
new_fixture
printf 'x\n' > "$TEST_JSONL"
echo '{"session_id":"rot-test","cwd":"'"$HOME"'","hook_event_name":"Stop"}' \
  | DASHBOARD_DATA_DIR="$TEST_DATA_DIR" SESSIONS_ROTATE_BYTES="not-a-number" \
    bash "$HOOK" 2>/dev/null
assert_eq "R5a: hook exit 0 on garbage env" "0" "$?"
assert_eq "R5b: event still appended"       "yes" "$(grep -q rot-test "$TEST_JSONL" && echo yes || echo no)"

# ── R6: default threshold is 5MB (1MB-era file must NOT rotate) ────
new_fixture
head -c 1200000 /dev/zero | tr '\0' 'x' > "$TEST_JSONL"
echo '{"session_id":"rot-test","cwd":"'"$HOME"'","hook_event_name":"Stop"}' \
  | DASHBOARD_DATA_DIR="$TEST_DATA_DIR" bash "$HOOK" 2>/dev/null
assert_eq "R6: 1.2MB does not rotate at default (5MB)" "no" "$([ -f "$TEST_JSONL.1" ] && echo yes || echo no)"

rm -rf "$TMPDIR_BASE"/rot-$$-* 2>/dev/null

echo ""
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
