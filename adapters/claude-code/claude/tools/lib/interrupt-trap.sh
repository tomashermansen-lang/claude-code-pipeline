#!/usr/bin/env bash
# interrupt-trap.sh — process-tree kill on Ctrl-C for the autopilot lane.
#
# WHY (pilot-echo-fortune runs, 2026-08-26): autopilot.sh had no
# INT/TERM trap, and `claude -p` ignores SIGINT in headless mode — so
# Ctrl-C killed the orchestrator while the running phase session and
# its subagents survived as orphans, burning tokens until the operator
# pkill'ed them from a second terminal. This trap makes ONE Ctrl-C
# terminate the whole descendant tree: TERM first (graceful), KILL
# escalation after a 1s grace for anything that ignored TERM.
#
# Deliberately NOT `kill -- -$$`: under autopilot-chain.sh the
# orchestrator shares its parent's process group, and a group-kill from
# one task would take down the chain and every sibling autopilot. The
# pgrep-recursive walk stays scoped to THIS orchestrator's descendants.
#
# Sourced by autopilot.sh; unit-tested by tests/test_interrupt_trap.sh.

# kill_descendant_tree <pid> [signal]
# Depth-first signal to every descendant of <pid> (grandchildren before
# children, so nothing re-parents to init mid-sweep). Never signals
# <pid> itself.
kill_descendant_tree() {
  local pid=$1 sig=${2:-TERM} child
  for child in $(pgrep -P "$pid" 2>/dev/null); do
    kill_descendant_tree "$child" "$sig"
    kill -s "$sig" "$child" 2>/dev/null || true
  done
}

# INTERRUPT_TRAP_SENTINEL_DIR: when set, the handler drops a
# `trap.fired` marker there — lets the test suite distinguish a trap
# exit from a default-signal death (both yield exit 130).
_autopilot_on_interrupt() {
  trap - INT TERM
  if [[ -n "${INTERRUPT_TRAP_SENTINEL_DIR:-}" && -d "${INTERRUPT_TRAP_SENTINEL_DIR}" ]]; then
    : > "${INTERRUPT_TRAP_SENTINEL_DIR}/trap.fired"
  fi
  echo "" >&2
  echo "autopilot: interrupted — terminating phase process tree (TERM, then KILL)" >&2
  kill_descendant_tree $$ TERM
  sleep 1
  kill_descendant_tree $$ KILL
  exit 130
}

autopilot_install_interrupt_trap() {
  trap _autopilot_on_interrupt INT TERM
}
