#!/usr/bin/env bash
# test_chain_exit_reclassify.sh — integration tests for the chain's
# post-exit reconciliation: a task whose autopilot exits non-zero but
# whose YAML status is already `done` was fully finalized (merge +
# /done bookend) and the exit code is post-success noise (observed
# 2026-07-18: pilot-init-sandbox exited 141/SIGPIPE from the
# output-prefix pipe teardown AFTER a clean merge; the chain called it
# failed and never evaluated the Bootstrap gate).
#
# Contract under test (autopilot-chain.sh):
#   RC-1  exit!=0 + YAML status=done  → task_exit_reclassified +
#         task_completed events; state.completed_tasks includes task;
#         NO task_failed event.
#   RC-2  after reclassification the phase gate is evaluated and passes
#         (gate_evaluated event + passed: true in the YAML).
#   RC-3  exit!=0 + YAML status still pending → task_failed preserved
#         (genuine failures are NOT masked).
#
# Drives autopilot-chain.sh as a subprocess with AUTOPILOT_CMD set to
# an inline stub (same harness pattern as test_stop_after_phase_chain.sh).
# Portability: bash 3.2 macOS-default. No mapfile, no nameref.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CHAIN_SH="$REPO_ROOT/adapters/claude-code/claude/tools/autopilot-chain.sh"
FIXTURE="$REPO_ROOT/tests/fixtures/exit-reclassify-fixture-plan.yaml"

PASS=0
FAIL=0
FAILED_NAMES=()

check() {
  local name="$1"; shift
  if "$@"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    FAILED_NAMES+=("$name")
    printf '  FAIL: %s\n' "$name" >&2
  fi
}

[[ -f "$CHAIN_SH" ]] || { echo "FATAL: $CHAIN_SH not found"; exit 1; }
[[ -f "$FIXTURE" ]] || { echo "FATAL: $FIXTURE not found"; exit 1; }

if ! command -v shlock >/dev/null 2>&1; then
  echo "SKIP: shlock not in PATH — chain integration cases need it"
  exit 0
fi
if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP: jq not in PATH — chain integration cases need it"
  exit 0
fi

TMP_DIRS=()
new_plan_dir() {
  local base
  base=$(mktemp -d "${TMPDIR:-/tmp}/exit-reclassify-chain-XXXXXX")
  TMP_DIRS+=("$base")
  local plan_dir="$base/proj/docs/INPROGRESS_Plan_fixture"
  mkdir -p "$plan_dir" "$base/proj/worktrees"
  cp "$FIXTURE" "$plan_dir/execution-plan.yaml"
  echo "$plan_dir"
}
cleanup_all() {
  local d
  for d in "${TMP_DIRS[@]+"${TMP_DIRS[@]}"}"; do
    [[ -n "$d" && -d "$d" ]] && rm -rf "$d"
  done
}
trap cleanup_all EXIT

# build_stub <plan_dir> <mark_done: true|false>
# Stub exits 141 (the observed SIGPIPE status). When mark_done=true it
# first flips its task to status: done in the plan YAML — mimicking a
# fully finalized run whose process exit was clobbered on the way out.
build_stub() {
  local plan_dir="$1"
  local mark_done="$2"
  local stub="$plan_dir/stub-autopilot.sh"
  cat > "$stub" <<STUB_EOF
#!/usr/bin/env bash
set -uo pipefail
plan_dir="$plan_dir"
mark_done="$mark_done"
echo "\$@" >> "\$plan_dir/argv.log"
task_id="\${@: -1}"
if [[ "\$mark_done" == "true" ]]; then
  python3 - "\$plan_dir/execution-plan.yaml" "\$task_id" <<'PY'
import sys, yaml
path, tid = sys.argv[1], sys.argv[2]
with open(path) as f:
    plan = yaml.safe_load(f)
for phase in plan.get("phases", []):
    for task in phase.get("tasks", []):
        if task.get("id") == tid:
            task["status"] = "done"
with open(path, "w") as f:
    yaml.safe_dump(plan, f, sort_keys=False)
PY
fi
exit 141
STUB_EOF
  chmod +x "$stub"
  echo "$stub"
}

# ───────────────────────────────────────────────────────────────────────
# RC-1 / RC-2 — done-in-YAML + exit 141 → reclassified, gate evaluated
# ───────────────────────────────────────────────────────────────────────
{
  PLAN_DIR=$(new_plan_dir)
  STUB=$(build_stub "$PLAN_DIR" "true")
  : > "$PLAN_DIR/argv.log"
  RC=0
  CHAIN_MAIN_DIRTY_OVERRIDE=false \
  AUTOPILOT_CMD="bash $STUB" \
    bash "$CHAIN_SH" --max-parallel 1 "$PLAN_DIR" \
      >"$PLAN_DIR/out" 2>"$PLAN_DIR/err" || RC=$?
  events_file="$PLAN_DIR/chain-events.ndjson"
  check "RC-1: chain-events.ndjson exists" test -f "$events_file"
  check "RC-1: task_exit_reclassified event present" \
    bash -c "grep -F -q 'task_exit_reclassified' '$events_file'"
  check "RC-1: reclassified event carries exit_code=141" \
    bash -c "grep -F 'task_exit_reclassified' '$events_file' | grep -F -q '141'"
  check "RC-1: task_completed emitted for task-a" \
    bash -c "grep -F 'task_completed' '$events_file' | grep -F -q 'task-a'"
  check "RC-1: NO task_failed event" \
    bash -c "! grep -F -q 'task_failed' '$events_file'"
  check "RC-1: state.completed_tasks includes task-a" \
    bash -c "jq -e '.completed_tasks | index(\"task-a\")' '$PLAN_DIR/chain-state.json' >/dev/null"
  check "RC-1: state.failed_tasks empty" \
    bash -c "jq -e '.failed_tasks | length == 0' '$PLAN_DIR/chain-state.json' >/dev/null"
  check "RC-2: gate_evaluated event present" \
    bash -c "grep -F -q 'gate_evaluated' '$events_file'"
  check "RC-2: gate passed flipped to true in the YAML" \
    bash -c "python3 -c \"
import yaml, sys
plan = yaml.safe_load(open('$PLAN_DIR/execution-plan.yaml'))
sys.exit(0 if plan['phases'][0]['gate']['passed'] is True else 1)
\""
}

# ───────────────────────────────────────────────────────────────────────
# RC-3 — still-pending + exit 141 → genuine failure preserved
# ───────────────────────────────────────────────────────────────────────
{
  PLAN_DIR=$(new_plan_dir)
  STUB=$(build_stub "$PLAN_DIR" "false")
  : > "$PLAN_DIR/argv.log"
  CHAIN_MAIN_DIRTY_OVERRIDE=false \
  AUTOPILOT_CMD="bash $STUB" \
    bash "$CHAIN_SH" --max-parallel 1 "$PLAN_DIR" \
      >"$PLAN_DIR/out" 2>"$PLAN_DIR/err" || true
  events_file="$PLAN_DIR/chain-events.ndjson"
  check "RC-3: task_failed preserved for genuine failure" \
    bash -c "grep -F 'task_failed' '$events_file' | grep -F -q 'task-a'"
  check "RC-3: no task_exit_reclassified event" \
    bash -c "! grep -F -q 'task_exit_reclassified' '$events_file'"
  check "RC-3: state.failed_tasks includes task-a" \
    bash -c "jq -e '.failed_tasks | index(\"task-a\")' '$PLAN_DIR/chain-state.json' >/dev/null"
}

echo ""
echo "test_chain_exit_reclassify: PASS=$PASS FAIL=$FAIL"
if [[ $FAIL -gt 0 ]]; then
  printf 'Failed: %s\n' "${FAILED_NAMES[@]}" >&2
  exit 1
fi
exit 0
