"""Structural contract for the kit Claude review caller workflow."""

from __future__ import annotations

import importlib.util
import re
import subprocess
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
CALLER = ROOT / ".github/workflows/claude-review-caller.yml"

_SPEC = importlib.util.spec_from_file_location(
    "check_publication_contract",
    ROOT / "scripts" / "check-publication-contract.py",
)
pub = importlib.util.module_from_spec(_SPEC)
assert _SPEC.loader is not None
_SPEC.loader.exec_module(pub)


def load_caller() -> dict:
    return yaml.safe_load(CALLER.read_text(encoding="utf-8"))


class ClaudeReviewCallerTests(unittest.TestCase):
    def test_workflow_permissions_contents_read(self):
        doc = load_caller()
        self.assertEqual(doc.get("permissions"), {"contents": "read"})

    def test_no_workflow_level_concurrency(self):
        doc = load_caller()
        self.assertNotIn("concurrency", doc)

    def test_job_if_filters_broad_triggers(self):
        job = load_caller()["jobs"]["claude-review"]
        cond = str(job.get("if", ""))
        self.assertIn("workflow_dispatch", cond)
        self.assertIn("issue_comment", cond)
        self.assertIn("@claude review", cond)
        self.assertIn("pull_request", cond)
        self.assertIn("review:claude", cond)

    def test_job_permissions_cover_callee(self):
        doc = load_caller()
        job = doc["jobs"]["claude-review"]
        granted = pub.job_permissions(job) or pub.top_level_permissions(doc)
        uses = str(job["uses"])
        match = pub.USES_PIN_RE.search(uses)
        self.assertIsNotNone(match, f"unpinned workflow_call uses: {uses!r}")
        workflow, sha = match.group(1), match.group(2)
        callee = pub.load_yaml(pub.git_show(sha, f".github/workflows/{workflow}"))
        needed = pub.top_level_permissions(callee if isinstance(callee, dict) else {})
        missing = pub.permission_covers(granted, needed)
        self.assertEqual(missing, [], msg=f"job permissions missing {missing}")

    def test_pinned_callee_exists_at_uses_sha(self):
        job = load_caller()["jobs"]["claude-review"]
        match = pub.USES_PIN_RE.search(str(job["uses"]))
        self.assertIsNotNone(match)
        workflow, sha = match.group(1), match.group(2)
        rel = f".github/workflows/{workflow}"
        self.assertTrue(
            pub.git_path_exists(sha, rel),
            f"missing {rel} at caller pin {sha}",
        )
        raw = CALLER.read_text(encoding="utf-8")
        self.assertIn(f"@{sha}", raw)
        self.assertRegex(raw, rf"@{re.escape(sha)}[^\n]*#\s*v\d+\.\d+\.\d+")

    def test_secrets_forward_only_oauth_token(self):
        secrets = load_caller()["jobs"]["claude-review"].get("secrets") or {}
        self.assertEqual(set(secrets.keys()), {"CLAUDE_CODE_OAUTH_TOKEN"})


class ClaudeReviewCallerPinHeadTests(unittest.TestCase):
    """On main, the caller pin must resolve to the same callee path in-tree."""

    def test_local_head_matches_caller_pin_for_callee(self):
        job = load_caller()["jobs"]["claude-review"]
        match = pub.USES_PIN_RE.search(str(job["uses"]))
        self.assertIsNotNone(match)
        workflow, pin_sha = match.group(1), match.group(2)
        head = subprocess.run(
            ["git", "-C", str(ROOT), "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            check=True,
        ).stdout.strip()
        if head != pin_sha:
            self.skipTest(
                f"caller pin {pin_sha[:7]} is not current HEAD {head[:7]} "
                "(freeze lag is intentional)"
            )
        rel = Path(".github/workflows") / workflow
        self.assertTrue(rel.is_file(), f"missing working-tree {rel}")


if __name__ == "__main__":
    unittest.main()