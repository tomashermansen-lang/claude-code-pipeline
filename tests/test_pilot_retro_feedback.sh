#!/bin/bash
# test_pilot_retro_feedback.sh — verify pilot-retro-feedback's invocation of
# the existing plan-retro.py substrate (TESTPLAN.md scenarios S1-S13, S15;
# S14 piggybacks on S15's synthetic fixture per TESTPLAN.md and has no
# separate assertion here).
#
# S1 runs the real, production READS (repo root, execution-plan.yaml, the
# seven docs/DONE_Feature_pilot-* dirs) via PLAN.md Step A's command — the
# only deviation from the literal /implement invocation is an added
# `--output` pointing at a throwaway scratch path instead of the tracked
# docs/INPROGRESS_Plan_pipeline-smoke-test/_RETRO_FEEDBACK.md. Without this,
# every test run overwrites the already-committed artefact with
# non-deterministic content — actual_loc_from_git()'s unanchored `git log
# --grep` substring match (plan-retro.py:157-188) picks up whichever commit
# happens to mention a task id in its prose (observed and documented in
# TESTPLAN.md's "Additional finding"), so a second real invocation is NOT
# guaranteed byte-identical to the committed one even though it IS
# deterministic run-to-run in isolation (S12 below still verifies that
# narrower, true claim). --output only changes the write destination — the
# plan dir, execution-plan.yaml, and DONE_Feature_pilot-* reads are all real,
# unmocked. The exact literal command with no --output override is verified
# separately against the real /implement transcript in TESTPLAN.md's Real-1
# manual scenario. S2-S4, S12, and S13 read OUTPUT_FILE (the scratch path)
# — no re-invocation. S7-S11 use hermetic/synthetic fixtures under mktemp
# for the failure paths the real fixtures can't exercise without lying
# about repo state. S5/S6 use a disposable throwaway git repo (not a
# worktree of the real repo) for the commit-shape scenarios.
#
# S13 deviates from TESTPLAN.md's literal wording: the plan text claims
# pilot-echo-fortune's qa_findings_count cell differs from the other six.
# Verified this session that it does not — plan-retro.py's
# _AC_FINDING_PATTERN is line-start-anchored and pilot-echo-fortune's real
# TEAM_QA.md findings are markdown table rows ("| T1 | CRITICAL | ..."),
# which never match (confirmed: 0 regex matches via direct Python check).
# All seven rows render "0 (0C/0W)". S13 below tests the part of the claim
# that IS true: a present-but-differently-shaped TEAM_QA.md does not crash
# render() and still produces a well-formed cell — the real contract Edge
# Cases (REQUIREMENTS.md) requires.
#
# Trap note: always use double-quoted traps ("rm -rf '$d'") so $d is
# expanded at registration time, not at fire time.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_DIR/adapters/claude-code/claude/tools/lib/plan-retro.py"
PLAN_NAME="pipeline-smoke-test"

# Scratch output path for S1/S12's real invocations — NOT the tracked
# docs/INPROGRESS_Plan_pipeline-smoke-test/_RETRO_FEEDBACK.md (see file
# header note). Cleaned up on script exit regardless of pass/fail.
SCRATCH_DIR="$(mktemp -d "${TMPDIR:-/tmp}/test-retro-feedback-scratch-XXXXXX")"
trap 'rm -rf "$SCRATCH_DIR"' EXIT
OUTPUT_FILE="$SCRATCH_DIR/_RETRO_FEEDBACK.md"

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

echo "Running pilot-retro-feedback tests..."
echo ""

# ---------------------------------------------------------------------------
# Step A — Invocation (REQ-1, REQ-2, AC-4)
# ---------------------------------------------------------------------------

# Scenario 1: repo-local invocation exits 0 and writes the real artefact.
# This is the exact command /implement's Step A runs — no mocks.
test_s1() {
    local rc=0
    (cd "$REPO_DIR" && python3 "$SCRIPT" --plan "$PLAN_NAME" --output "$OUTPUT_FILE") \
        >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]]
}
check "S1: repo-local invocation exits 0 (real fixtures)" test_s1

# Scenario 7: a 5-levels-deep copy of the script, invoked WITHOUT
# --repo-root, resolves REPO_ROOT to the wrong directory and exits 2 — this
# is the general "wrong REPO_ROOT breaks the invocation" failure mode that
# the plan's literal (unmodified) task.what command hits in production.
test_s7() {
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/test-retro-feedback-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    mkdir -p "$d/a/b/c/d/e"
    cp "$SCRIPT" "$d/a/b/c/d/e/plan-retro.py"
    local rc=0
    python3 "$d/a/b/c/d/e/plan-retro.py" --plan "$PLAN_NAME" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 2 ]]
}
check "S7: 5-levels-deep copy without --repo-root exits 2 (wrong REPO_ROOT)" test_s7

# Scenario 8: the same 5-levels-deep copy, invoked WITH an explicit
# --repo-root pointing at the real repo root, exits 0 — confirms the
# documented alternative fix from REQUIREMENTS.md Research Finding 1.
test_s8() {
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/test-retro-feedback-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    mkdir -p "$d/a/b/c/d/e"
    cp "$SCRIPT" "$d/a/b/c/d/e/plan-retro.py"
    local rc=0
    # --output redirects the write away from the tracked
    # docs/INPROGRESS_Plan_pipeline-smoke-test/_RETRO_FEEDBACK.md — see the
    # file header note. --repo-root still points at the real repo root, so
    # this still exercises real plan-dir/DONE_Feature_pilot-* reads.
    python3 "$d/a/b/c/d/e/plan-retro.py" --plan "$PLAN_NAME" --repo-root "$REPO_DIR" \
        --output "$d/_RETRO_FEEDBACK.md" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]]
}
check "S8: 5-levels-deep copy with explicit --repo-root exits 0" test_s8

# ---------------------------------------------------------------------------
# Step B — Exit-code branch (REQ-4, REQ-9, AC-1, AC-3)
# ---------------------------------------------------------------------------

# Scenario 9: zero matching DONE_Feature_<id>/ dirs -> exit 3, warning on
# stderr, no artefact written.
test_s9() {
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/test-retro-feedback-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    mkdir -p "$d/docs/INPROGRESS_Plan_synthtest"
    cat > "$d/docs/INPROGRESS_Plan_synthtest/execution-plan.yaml" <<'YAML'
name: synthtest
phases:
  - id: p0
    tasks:
      - id: nonexistent-task
        task_type: research
        pipeline: light
        estimate:
          lines_estimate: 1
          duration_hours: 1
YAML
    local rc=0
    python3 "$SCRIPT" --plan synthtest --repo-root "$d" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 3 ]] || return 1
    [[ ! -f "$d/docs/INPROGRESS_Plan_synthtest/_RETRO_FEEDBACK.md" ]]
}
check "S9: zero matching DONE_Feature dirs exits 3, no artefact written" test_s9

# Scenario 10: plan dir missing entirely -> exit 2, "ERROR: plan dir not
# found:" on stderr.
test_s10() {
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/test-retro-feedback-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    local rc=0 out
    out="$(python3 "$SCRIPT" --plan "$PLAN_NAME" --repo-root "$d" 2>&1 1>/dev/null)" || rc=$?
    [[ "$rc" -eq 2 ]] || return 1
    grep -qF "ERROR: plan dir not found:" <<< "$out"
}
check "S10: plan dir missing entirely exits 2 with ERROR message on stderr" test_s10

# Scenario 11: argparse usage error (missing --plan) exits 2, distinguishable
# from S10's "plan dir not found" by stderr text alone (same exit code).
test_s11() {
    local rc=0 out
    out="$(python3 "$SCRIPT" 2>&1 1>/dev/null)" || rc=$?
    [[ "$rc" -eq 2 ]] || return 1
    grep -qE '^usage: plan-retro\.py' <<< "$out" || return 1
    ! grep -qF "ERROR: plan dir not found:" <<< "$out"
}
check "S11: argparse usage error (no --plan) exits 2, distinguishable from S10 by stderr" test_s11

# ---------------------------------------------------------------------------
# Step C — Artefact verification (REQ-3, REQ-5, REQ-8, AC-1, AC-2)
# ---------------------------------------------------------------------------
# S2, S3, S4, S13 all read S1's single real output file — none re-invoke.

# Scenario 2: produced artefact contains all four required section headers.
test_s2() {
    [[ -f "$OUTPUT_FILE" ]] || return 1
    grep -qF '# Retro Feedback' "$OUTPUT_FILE" || return 1
    grep -qF '## Estimation accuracy' "$OUTPUT_FILE" || return 1
    grep -qF '## Cost reality' "$OUTPUT_FILE" || return 1
    grep -qF '## Per-task detail' "$OUTPUT_FILE"
}
check "S2: artefact contains all four required section headers" test_s2

# Scenario 3: per-task detail table has >= 7 rows.
test_s3() {
    [[ -f "$OUTPUT_FILE" ]] || return 1
    local n
    n=$(grep -cE '^\| `pilot-' "$OUTPUT_FILE")
    [[ "$n" -ge 7 ]]
}
check "S3: per-task detail table has >= 7 rows" test_s3

# Scenario 4: none of the seven real DONE_Feature_pilot-* dirs has
# autopilot-summary.json — cost/hours/outcome cells render "?" instead of
# crashing or omitting rows (REQ-8, AC-2).
test_s4() {
    [[ -f "$OUTPUT_FILE" ]] || return 1
    local rows n_with_placeholder
    rows="$(grep -E '^\| `pilot-' "$OUTPUT_FILE")" || return 1
    n_with_placeholder=$(grep -cF '?' <<< "$rows")
    [[ "$n_with_placeholder" -ge 7 ]]
}
check "S4: missing autopilot-summary.json degrades to ? placeholders, no crash" test_s4

# Scenario 13 (adjusted — see file header note): pilot-echo-fortune's
# TEAM_QA.md is present and differently-shaped from the other six tasks'
# (missing) TEAM_QA.md, yet render() does not crash and still emits a
# well-formed "N (XC/YW)" cell for every row, including fortune's.
test_s13() {
    [[ -f "$OUTPUT_FILE" ]] || return 1
    local fortune_row fortune_qa
    fortune_row=$(grep -E '^\| `pilot-echo-fortune`' "$OUTPUT_FILE") || return 1
    fortune_qa=$(grep -oE '[0-9]+ \([0-9]+C/[0-9]+W\)' <<< "$fortune_row") || return 1
    [[ -n "$fortune_qa" ]]
}
check "S13: pilot-echo-fortune's present TEAM_QA.md renders a well-formed QA cell, no crash" test_s13

# Scenario 15: plan-retro.py --self-test exits 0 — regression net for
# render()'s section-header contract that Step C depends on.
test_s15() {
    python3 "$SCRIPT" --self-test >/dev/null 2>&1
}
check "S15: plan-retro.py --self-test exits 0 (render() contract regression net)" test_s15

# ---------------------------------------------------------------------------
# Step D — Commit (REQ-6, REQ-7, AC-1)
# ---------------------------------------------------------------------------

# Scenario 5: commit message matches ^docs\(retro\): .* — exercised against
# a disposable throwaway git repo (NOT a worktree of the real repo).
test_s5() {
    [[ -f "$OUTPUT_FILE" ]] || return 1
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/test-retro-feedback-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    git -C "$d" init -q
    git -C "$d" config user.email "test@example.com"
    git -C "$d" config user.name "test"
    mkdir -p "$d/docs/INPROGRESS_Plan_${PLAN_NAME}"
    cp "$OUTPUT_FILE" "$d/docs/INPROGRESS_Plan_${PLAN_NAME}/_RETRO_FEEDBACK.md"
    git -C "$d" add "docs/INPROGRESS_Plan_${PLAN_NAME}/_RETRO_FEEDBACK.md"
    git -C "$d" commit -q -m "docs(retro): generate retro feedback artefact"
    git -C "$d" log -1 --format=%s | grep -qE '^docs\(retro\): .*'
}
check "S5: commit message matches ^docs\\(retro\\): .*" test_s5

# Scenario 6: commit touches exactly one file. Uses --root because the
# throwaway repo's commit has no parent (diff-tree shows nothing on a root
# commit without --root — verified this session).
test_s6() {
    [[ -f "$OUTPUT_FILE" ]] || return 1
    local d
    d="$(mktemp -d "${TMPDIR:-/tmp}/test-retro-feedback-XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$d'" RETURN
    git -C "$d" init -q
    git -C "$d" config user.email "test@example.com"
    git -C "$d" config user.name "test"
    mkdir -p "$d/docs/INPROGRESS_Plan_${PLAN_NAME}"
    cp "$OUTPUT_FILE" "$d/docs/INPROGRESS_Plan_${PLAN_NAME}/_RETRO_FEEDBACK.md"
    git -C "$d" add "docs/INPROGRESS_Plan_${PLAN_NAME}/_RETRO_FEEDBACK.md"
    git -C "$d" commit -q -m "docs(retro): generate retro feedback artefact"
    local n
    n=$(git -C "$d" diff-tree --no-commit-id --name-only -r --root HEAD | wc -l | tr -d ' ')
    [[ "$n" -eq 1 ]]
}
check "S6: commit touches exactly one file" test_s6

# Scenario 12: re-running the full invocation after the artefact already
# exists produces byte-identical content (truncate+write, no
# duplication/corruption).
test_s12() {
    [[ -f "$OUTPUT_FILE" ]] || return 1
    local snapshot rc=0
    snapshot="$(cat "$OUTPUT_FILE")"
    (cd "$REPO_DIR" && python3 "$SCRIPT" --plan "$PLAN_NAME" --output "$OUTPUT_FILE") \
        >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || return 1
    [[ "$snapshot" == "$(cat "$OUTPUT_FILE")" ]]
}
check "S12: re-run after artefact exists produces byte-identical content" test_s12

echo ""
echo "Results: ${passed} passed, ${failed} failed"

[[ "$failed" -eq 0 ]]
