#!/usr/bin/env bash
# gate_commit(exit_code, log_path) -> 0|1
#
# Canonical caller-side commit gate for pilot-verify-output (PLAN.md C-1).
# Returns 0 (safe to commit) only when exit_code is 0 AND log_path
# contains all four required substrings; returns 1 (do not commit)
# otherwise, independent of exit_code (REQUIREMENTS.md R2-R4).
#
# Contains only this function definition — no top-level execution — so it
# can be sourced from tests/test_pilot_verify_output.sh (C-2) and from the
# real /implement invocation (C-3) without side effects.
gate_commit() {
    local exit_code="$1"
    local log_path="$2"

    [[ "$exit_code" -eq 0 ]] || return 1
    grep -qF "hello from greeting" "$log_path" 2>/dev/null || return 1
    grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$log_path" 2>/dev/null || return 1
    grep -qF "love what you do" "$log_path" 2>/dev/null || return 1
    grep -qF "(wave) hello" "$log_path" 2>/dev/null || return 1
    return 0
}
