#!/usr/bin/env python3
"""populate-codebase-snapshot.py — mechanical subset of /done Step 3.5.

Why this exists (pilot-echo-wave smoke run, 2026-08-26): the interactive
/done command populates ``codebase_snapshot`` + ``predecessor_context``
in an LLM session. The autopilot lane finishes tasks via
commit-finalize.sh, which runs no /done session — so autopilot-completed
tasks never accreted compact metadata and every dependent phase fell
back to full artifact reads (the exact cost the compact-context design
was built to remove, backlog #64).

This tool writes the *mechanical* fields only: ``commit_ref``,
``modules_changed`` (path + header-comment role + added lines),
``interfaces_introduced`` (via lib/extract_symbols.py), and
``tests_added``. The decision shadow (``predecessor_context``:
constraints / rejected / contract) requires judgement and stays
interactive-only; predecessor-context.py emits an explicit pointer note
for dependents when the shadow is absent.

Usage:
  python3 populate-codebase-snapshot.py --plan <execution-plan.yaml> \
      --task <task-id> --commit <sha> [--repo-root <path>]

Semantics:
  - Write-once: if the task already has codebase_snapshot, exit 0
    without touching the file (mirrors /done Step 3.5 re-run rule).
  - Merge-aware: diffs against the commit's first parent, so a
    --no-ff merge commit yields the full feature diff.
  - Non-blocking by contract: callers (commit-finalize.sh) treat any
    non-zero exit as a warning, never a finalize failure.

Exit codes:
  0  written, or already present, or nothing to record
  2  bad arguments / unresolvable commit
  3  plan read error / task not found
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    print("ERROR: PyYAML required (uv sync --extra dev installs it)", file=sys.stderr)
    sys.exit(3)

_MODULE_CAP = 20        # mirror done.md Step 3.5 ("head -20")
_INTERFACE_FILE_CAP = 5
_INTERFACE_CAP = 12
_EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"


def _git(repo: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", "-C", str(repo), *args],
        capture_output=True, text=True, timeout=30,
    )
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or f"git {' '.join(args)} failed")
    return result.stdout


def _is_docs(path: str) -> bool:
    return path.startswith("docs/") or "/docs/" in path


def _is_test(path: str) -> bool:
    parts = path.split("/")
    if any(p in ("tests", "test") for p in parts[:-1]):
        return True
    base = parts[-1]
    return base.startswith(("test_", "test-"))


def _header_role(repo: Path, sha: str, path: str) -> str | None:
    """First comment/docstring line of the file at <sha> — the module's
    self-description per the repo's header-comment convention."""
    try:
        head = _git(repo, "show", f"{sha}:{path}").splitlines()[:6]
    except RuntimeError:
        return None
    for line in head:
        s = line.strip()
        if not s or s.startswith("#!"):
            continue
        if s.startswith("#"):
            role = s.lstrip("#").strip()
            return role or None
        if s.startswith(('"""', "'''")):
            role = s.strip("\"'").strip()
            return role or None
        # First non-comment code line: no header to harvest.
        return None
    return None


def _extract_interfaces(repo: Path, paths: list[str]) -> list[dict]:
    extractor = Path(__file__).resolve().parent / "lib" / "extract_symbols.py"
    if not extractor.exists():
        return []
    interfaces: list[dict] = []
    for path in paths[:_INTERFACE_FILE_CAP]:
        file_path = repo / path
        if file_path.suffix not in (".py", ".sh") or not file_path.exists():
            continue
        try:
            result = subprocess.run(
                ["python3", str(extractor), str(file_path)],
                capture_output=True, text=True, timeout=5,
            )
            parsed = json.loads(result.stdout or "[]") if result.returncode == 0 else []
        except (subprocess.SubprocessError, OSError, ValueError):
            parsed = []
        if not isinstance(parsed, list):
            continue
        for sym in parsed:
            name = sym.get("name") if isinstance(sym, dict) else None
            if not name:
                continue
            entry = {"name": name, "defined_in": path}
            signature = sym.get("signature")
            if isinstance(signature, str) and signature:
                entry["signature"] = signature
            interfaces.append(entry)
            if len(interfaces) >= _INTERFACE_CAP:
                return interfaces
    return interfaces


def _build_snapshot(repo: Path, commit: str) -> dict:
    sha = _git(repo, "rev-parse", "--verify", f"{commit}^{{commit}}").strip()
    try:
        base = _git(repo, "rev-parse", "--verify", f"{sha}^1").strip()
    except RuntimeError:
        base = _EMPTY_TREE  # root commit
    numstat = _git(repo, "diff", "--numstat", base, sha)

    modules: list[dict] = []
    tests: list[str] = []
    for line in numstat.splitlines():
        fields = line.split("\t")
        if len(fields) != 3:
            continue
        added, _removed, path = fields
        if _is_docs(path):
            continue
        if _is_test(path):
            tests.append(path)
            continue
        if len(modules) >= _MODULE_CAP:
            continue
        entry: dict = {"path": path}
        role = _header_role(repo, sha, path)
        if role:
            entry["role"] = role
        if added.isdigit():
            entry["lines"] = int(added)
        modules.append(entry)

    snapshot: dict = {"commit_ref": sha, "modules_changed": modules}
    interfaces = _extract_interfaces(repo, [m["path"] for m in modules])
    if interfaces:
        snapshot["interfaces_introduced"] = interfaces
    if tests:
        snapshot["tests_added"] = tests
    return snapshot


def _find_task(plan: dict, task_id: str):
    for task in plan.get("tasks", []) or []:
        if task.get("id") == task_id:
            return task
    for phase in plan.get("phases", []) or []:
        for task in phase.get("tasks", []) or []:
            if task.get("id") == task_id:
                return task
    return None


def _load_plan(plan_path: Path):
    """ruamel round-trip when available (preserves comments/order —
    same trade-off as deviation-tracker.py); PyYAML fallback."""
    try:
        from ruamel.yaml import YAML
        rt = YAML()
        rt.preserve_quotes = True
        with open(plan_path) as f:
            return rt.load(f), rt
    except ImportError:
        with open(plan_path) as f:
            return yaml.safe_load(f), None


def _dump_plan(plan, rt, plan_path: Path) -> None:
    if rt is not None:
        with open(plan_path, "w") as f:
            rt.dump(plan, f)
    else:
        with open(plan_path, "w") as f:
            yaml.safe_dump(plan, f, sort_keys=False, allow_unicode=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--plan", required=True)
    parser.add_argument("--task", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--repo-root", default=".")
    args = parser.parse_args()

    plan_path = Path(args.plan)
    repo = Path(args.repo_root)

    try:
        plan, rt = _load_plan(plan_path)
    except Exception as e:  # noqa: BLE001 — surface any read failure as exit 3
        print(f"ERROR: cannot read plan: {e}", file=sys.stderr)
        return 3
    if not isinstance(plan, dict):
        print("ERROR: plan is not a mapping", file=sys.stderr)
        return 3

    task = _find_task(plan, args.task)
    if task is None:
        print(f"ERROR: task not found: {args.task}", file=sys.stderr)
        return 3

    if task.get("codebase_snapshot"):
        print("codebase_snapshot already present — skipping (write-once)")
        return 0

    try:
        snapshot = _build_snapshot(repo, args.commit)
    except RuntimeError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 2

    task["codebase_snapshot"] = snapshot
    try:
        _dump_plan(plan, rt, plan_path)
    except Exception as e:  # noqa: BLE001 — surface any write failure as exit 3
        print(f"ERROR: cannot write plan: {e}", file=sys.stderr)
        return 3
    print(f"codebase_snapshot written for {args.task} "
          f"({len(snapshot['modules_changed'])} modules, "
          f"{len(snapshot.get('tests_added', []))} tests)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
