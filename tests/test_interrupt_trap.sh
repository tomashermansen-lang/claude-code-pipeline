#!/usr/bin/env bash
# Test suite for lib/interrupt-trap.sh (Ctrl-C friction fix, 2026-08-26).
#
# Observed live during the pilot-echo-fortune runs: Ctrl-C killed the
# autopilot orchestrator but the running `claude -p` phase session (and
# its subagents) survived as orphans, burning tokens until pkill'ed
# from a second terminal. Root cause: no INT/TERM trap in autopilot.sh
# and claude ignores SIGINT in headless mode.
#
# Contract under test: sourcing lib/interrupt-trap.sh and calling
# autopilot_install_interrupt_trap makes ONE SIGINT to the orchestrator
# terminate its entire descendant tree (children AND grandchildren,
# TERM first, KILL escalation), then exit 130.
#
# Hermetic: synthetic parent/child/grandchild sleep-processes in
# $TMPDIR. No autopilot, no claude, no network.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LIB="$REPO_ROOT/adapters/claude-code/claude/tools/lib/interrupt-trap.sh"

PASS=0
FAIL=0
FAILED_NAMES=()
TMP=$(mktemp -d "${TMPDIR:-/tmp}/inttrap.XXXXXX")
# EXIT: kill any straggler tree members (pid files) BEFORE removing TMP —
# orphaned sleeps otherwise hold the suite's stdout pipe open and hang
# the calling harness (observed on the first red run of this suite).
cleanup() {
  local f
  for f in "$TMP"/*.pid; do
    [[ -f "$f" ]] && kill -9 "$(cat "$f")" 2>/dev/null || true
  done
  rm -rf "$TMP"
}
trap cleanup EXIT

check() {
  local name="$1"
  shift
  if "$@"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    FAILED_NAMES+=("$name")
    echo "  FAIL: $name" >&2
  fi
}

# ═══════════════════════════════════════════════════════════════════════
# T1: lib exists, is sourceable, and exposes the two functions
# ═══════════════════════════════════════════════════════════════════════
check "T1.1: lib file exists" test -f "$LIB"
check "T1.2: sourceable + functions defined" bash -c "
  source '$LIB' &&
  declare -F kill_descendant_tree >/dev/null &&
  declare -F autopilot_install_interrupt_trap >/dev/null"

# ═══════════════════════════════════════════════════════════════════════
# T2: behavioural — one SIGINT to the parent kills child + grandchild
# ═══════════════════════════════════════════════════════════════════════
cat > "$TMP/grandchild.sh" <<'EOF'
#!/usr/bin/env bash
echo $$ > "$1/gc.pid"
sleep 300
EOF
cat > "$TMP/child.sh" <<'EOF'
#!/usr/bin/env bash
# Ignore SIGINT like claude -p does — only TERM/KILL may stop us.
trap '' INT
echo $$ > "$1/child.pid"
bash "$1/grandchild.sh" "$1" &
sleep 300
EOF
cat > "$TMP/parent.sh" <<EOF
#!/usr/bin/env bash
export INTERRUPT_TRAP_SENTINEL_DIR="$TMP"
source "$LIB"
autopilot_install_interrupt_trap
echo \$\$ > "$TMP/parent.pid"
bash "$TMP/child.sh" "$TMP" &
wait
EOF
chmod +x "$TMP"/*.sh

bash "$TMP/parent.sh" >/dev/null 2>&1 &
PARENT_WRAPPER=$!
# Wait for the tree to be fully up (grandchild pid file present).
for _ in $(seq 1 50); do
  [[ -f "$TMP/gc.pid" ]] && break
  sleep 0.1
done
check "T2.0: process tree came up" test -f "$TMP/gc.pid"

PARENT=$(cat "$TMP/parent.pid" 2>/dev/null || echo "")
CHILD=$(cat "$TMP/child.pid" 2>/dev/null || echo "")
GC=$(cat "$TMP/gc.pid" 2>/dev/null || echo "")

# TERM, not INT: bash sets SIGINT to SIG_IGN for background children of
# non-interactive shells, and a non-interactive shell cannot trap a
# signal ignored at entry — so the INT path is only exercisable from an
# interactive terminal (where autopilot actually runs). TERM reaches
# the exact same handler and proves the tree-kill behaviour hermetically.
kill -TERM "$PARENT" 2>/dev/null || true

# The trap TERMs descendants, sleeps 1s, KILLs stragglers, exits 130.
ec=0
wait "$PARENT_WRAPPER" 2>/dev/null || ec=$?
check "T2.1: parent exited 130" test "$ec" -eq 130
# Sentinel proves the TRAP ran (a default-INT death also yields 130,
# so exit code alone cannot distinguish trap from no-trap).
check "T2.1b: trap actually fired" test -f "$TMP/trap.fired"

# Tree-kill asserts need pgrep (the handler's enumeration primitive).
# The Claude Code sandbox blocks the process-list syscall (pgrep exit 3,
# "Cannot get process list"); exit 0/1 means pgrep works. Skip loudly
# rather than fail on an environment that cannot express the behaviour —
# same pattern as run-all.sh's git-fixture SKIP.
PGREP_OK=1
pgrep -P $$ >/dev/null 2>&1 || [[ $? -eq 1 ]] || PGREP_OK=0
if [[ $PGREP_OK -eq 1 ]]; then
  # Give the OS a beat to reap, then assert the tree is gone.
  for _ in $(seq 1 30); do
    kill -0 "$CHILD" 2>/dev/null || kill -0 "$GC" 2>/dev/null || break
    sleep 0.1
  done
  check "T2.2: child (INT-ignoring) is dead" bash -c "! kill -0 '$CHILD' 2>/dev/null"
  check "T2.3: grandchild is dead"           bash -c "! kill -0 '$GC' 2>/dev/null"
else
  echo "  SKIP: T2.2/T2.3 — pgrep blocked in this sandbox; run this suite" >&2
  echo "        from a normal terminal for the full tree-kill proof" >&2
fi

# ═══════════════════════════════════════════════════════════════════════
# T3: wiring pin — autopilot.sh installs the trap
# ═══════════════════════════════════════════════════════════════════════
check "T3.1: autopilot.sh sources interrupt-trap.sh" \
  grep -q "interrupt-trap.sh" "$REPO_ROOT/adapters/claude-code/claude/tools/autopilot.sh"
check "T3.2: autopilot.sh installs the trap" \
  grep -q "autopilot_install_interrupt_trap" "$REPO_ROOT/adapters/claude-code/claude/tools/autopilot.sh"

echo
echo "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done
  exit 1
fi
