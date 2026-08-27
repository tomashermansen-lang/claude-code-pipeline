#!/usr/bin/env bash
# Test suite for populate-codebase-snapshot.py (autopilot producer gap,
# found by the pilot-echo-wave smoke run 2026-08-26).
#
# The interactive /done Step 3.5 populates codebase_snapshot via LLM
# session; the autopilot lane has no /done session, so tasks finished
# by commit-finalize.sh never accrete compact metadata and dependents
# always fall back to full artifact reads. This tool is the mechanical
# subset of Step 3.5 (commit_ref, modules_changed, interfaces, tests)
# callable from commit-finalize.sh post-merge. The decision shadow
# (predecessor_context) stays interactive-only — it needs judgement.
#
# Hermetic: synthetic git repo + plan.yaml in $TMPDIR per test case.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TOOL="$REPO_ROOT/adapters/claude-code/claude/tools/populate-codebase-snapshot.py"

PASS=0
FAIL=0
FAILED_NAMES=()
TMP_DIRS=()

new_tmp() {
  local d
  d=$(mktemp -d "${TMPDIR:-/tmp}/popsnap.XXXXXX")
  TMP_DIRS+=("$d")
  echo "$d"
}

cleanup_all() {
  local d
  for d in "${TMP_DIRS[@]+"${TMP_DIRS[@]}"}"; do
    [[ -d "$d" ]] && rm -rf "$d"
  done
}
trap cleanup_all EXIT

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

check_not() {
  local name="$1"
  shift
  if "$@"; then
    FAIL=$((FAIL + 1))
    FAILED_NAMES+=("$name")
    echo "  FAIL: $name (expected predicate to fail)" >&2
  else
    PASS=$((PASS + 1))
  fi
}

# Build a synthetic repo with a plan and one feature commit.
# Sets globals: REPO, PLAN, FEATURE_SHA
build_repo() {
  REPO=$(new_tmp)
  git -C "$REPO" init -q -b main
  git -C "$REPO" config user.email t@t
  git -C "$REPO" config user.name t
  mkdir -p "$REPO/docs"
  PLAN="$REPO/docs/plan.yaml"
  cat > "$PLAN" <<'EOF'
schema_version: "2.0.0"
name: test-plan
tasks:
  - id: t1
    name: wave
    status: done
    what: x
  - id: t2
    name: other
    status: pending
    what: y
EOF
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm init
  mkdir -p "$REPO/sandbox" "$REPO/tests"
  cat > "$REPO/sandbox/foo.sh" <<'EOF'
#!/usr/bin/env bash
# foo.sh — waves hello at the caller
wave_hello() {
  echo "(wave) hello"
}
wave_hello
EOF
  printf '#!/usr/bin/env bash\ntrue\n' > "$REPO/tests/test_foo.sh"
  printf 'notes\n' > "$REPO/docs/NOTES.md"
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm "feat(t1): add wave script"
  FEATURE_SHA=$(git -C "$REPO" rev-parse HEAD)
}

# ═══════════════════════════════════════════════════════════════════════
# T1: happy path — snapshot written with commit_ref, modules, tests
# ═══════════════════════════════════════════════════════════════════════
build_repo
out=$(python3 "$TOOL" --plan "$PLAN" --task t1 --commit "$FEATURE_SHA" --repo-root "$REPO" 2>&1) && ec=0 || ec=$?
check "T1.0: exit 0"                        test "$ec" -eq 0
check "T1.1: snapshot key written"          grep -q "codebase_snapshot:" "$PLAN"
check "T1.2: commit_ref is feature sha"     grep -q "$FEATURE_SHA" "$PLAN"
check "T1.3: module path recorded"          grep -q "sandbox/foo.sh" "$PLAN"
check "T1.4: role from header comment"      grep -q "waves hello at the caller" "$PLAN"
check "T1.5: tests_added recorded"          grep -q "tests/test_foo.sh" "$PLAN"
check "T1.6: interface function captured"   grep -q "wave_hello" "$PLAN"
check_not "T1.7: docs excluded from modules" grep -q "docs/NOTES.md" "$PLAN"
check_not "T1.8: test file not in modules"   python3 -c "
import yaml,sys
t=[x for x in yaml.safe_load(open('$PLAN'))['tasks'] if x['id']=='t1'][0]
mods=[m['path'] for m in t['codebase_snapshot']['modules_changed']]
sys.exit(0 if 'tests/test_foo.sh' in mods else 1)"

# ═══════════════════════════════════════════════════════════════════════
# T2: write-once — second run is a no-op
# ═══════════════════════════════════════════════════════════════════════
before=$(md5 -q "$PLAN" 2>/dev/null || md5sum "$PLAN" | cut -d' ' -f1)
out2=$(python3 "$TOOL" --plan "$PLAN" --task t1 --commit "$FEATURE_SHA" --repo-root "$REPO" 2>&1) && ec2=0 || ec2=$?
after=$(md5 -q "$PLAN" 2>/dev/null || md5sum "$PLAN" | cut -d' ' -f1)
check "T2.1: second run exit 0"             test "$ec2" -eq 0
check "T2.2: second run reports presence"   grep -qi "already" <<<"$out2"
check "T2.3: plan unchanged"                test "$before" = "$after"

# ═══════════════════════════════════════════════════════════════════════
# T3: unknown task → exit 3
# ═══════════════════════════════════════════════════════════════════════
ec3=0
python3 "$TOOL" --plan "$PLAN" --task nope --commit "$FEATURE_SHA" --repo-root "$REPO" >/dev/null 2>&1 || ec3=$?
check "T3.1: unknown task exit 3"           test "$ec3" -eq 3

# ═══════════════════════════════════════════════════════════════════════
# T4: merge commit — diff against first parent covers the feature
# ═══════════════════════════════════════════════════════════════════════
build_repo
git -C "$REPO" checkout -qb feature/t1 "$FEATURE_SHA"
printf '#!/usr/bin/env bash\n# bar.sh — second module\ntrue\n' > "$REPO/sandbox/bar.sh"
git -C "$REPO" add -A && git -C "$REPO" commit -qm "feat(t1): add bar"
git -C "$REPO" checkout -q main
git -C "$REPO" reset -q --hard "$FEATURE_SHA~1"
git -C "$REPO" merge -q --no-ff feature/t1 -m "feat(t1): merge" 2>/dev/null
MERGE_SHA=$(git -C "$REPO" rev-parse HEAD)
out4=$(python3 "$TOOL" --plan "$PLAN" --task t1 --commit "$MERGE_SHA" --repo-root "$REPO" 2>&1) && ec4=0 || ec4=$?
check "T4.0: merge commit exit 0"           test "$ec4" -eq 0
check "T4.1: module from branch diff"       grep -q "sandbox/bar.sh" "$PLAN"
check "T4.2: earlier branch file included"  grep -q "sandbox/foo.sh" "$PLAN"

# ═══════════════════════════════════════════════════════════════════════
# T5: schema validity — written block passes the 2.0 validator shape
# (jsonschema subset check on the snapshot alone; full validate-plan.py
# needs a complete plan and is exercised by test_validate_plan*.)
# ═══════════════════════════════════════════════════════════════════════
check "T5.1: snapshot shape is schema-legal" "$REPO_ROOT/.venv/bin/python" -c "
import yaml, json, jsonschema, sys
schema = json.load(open('$REPO_ROOT/core/schema/execution-plan.schema.json'))
snap_schema = schema['\$defs']['codebase_snapshot']
t=[x for x in yaml.safe_load(open('$PLAN'))['tasks'] if x['id']=='t1'][0]
jsonschema.validate(t['codebase_snapshot'], snap_schema)"

# ═══════════════════════════════════════════════════════════════════════
# T6: wiring pin — commit-finalize.sh calls the tool post-merge
# ═══════════════════════════════════════════════════════════════════════
check "T6.1: commit-finalize wired"         grep -q "populate-codebase-snapshot.py" "$REPO_ROOT/adapters/claude-code/claude/tools/commit-finalize.sh"

echo
echo "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then
  echo "Failed:"
  for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done
  exit 1
fi
