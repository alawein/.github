"""CI cost rule checks in scripts/audit-hygiene.py on synthetic workflow shapes.

Fixtures: ci-edited-no-carveout.yml (bad: `edited` without the Mode A carve-out),
ci-carveout.yml (Mode A carve-out) and policy-carveout.yml (policy split)."""
import base64
from datetime import datetime, timezone
import importlib.util
from pathlib import Path
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests/fixtures/hygiene"
STARTERS = sorted((ROOT / "templates/starters").glob("*/.github/workflows/ci.yml"))


def load_module():
    spec = importlib.util.spec_from_file_location("hygiene", ROOT / "scripts/audit-hygiene.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


HYGIENE = load_module()


def parse(path):
    return yaml.safe_load(path.read_text(encoding="utf-8"))


def rule(findings, rule_id):
    return [finding for finding in findings if finding.startswith(rule_id + ":")]


class CiCostTests(unittest.TestCase):
    def test_edited_without_carve_out_fails_ci_002(self):
        findings = HYGIENE.ci_cost_findings({".github/workflows/ci.yml": parse(FIXTURES / "ci-edited-no-carveout.yml")}, "")
        self.assertEqual(len(rule(findings, "CI-002")), 1)

    def test_carve_out_and_policy_split_pass_ci_002(self):
        workflows = {".github/workflows/ci.yml": parse(FIXTURES / "ci-carveout.yml"),
                     ".github/workflows/policy.yml": parse(FIXTURES / "policy-carveout.yml")}
        self.assertEqual(rule(HYGIENE.ci_cost_findings(workflows, ""), "CI-002"), [])

    def test_mode_a_starters_pass_ci_002_and_fail_without_the_carve_out(self):
        self.assertTrue(STARTERS)
        for path in STARTERS:
            with self.subTest(starter=path.parts[-4]):
                workflow = parse(path)
                self.assertEqual(rule(HYGIENE.ci_cost_findings({"ci.yml": workflow}, ""), "CI-002"), [])
                workflow["concurrency"] = {"group": "${{ github.workflow }}-${{ github.ref }}", "cancel-in-progress": True}
                self.assertEqual(len(rule(HYGIENE.ci_cost_findings({"ci.yml": workflow}, ""), "CI-002")), 1)

    def test_browser_and_cross_os_jobs_on_pull_requests_need_an_agents_exception(self):
        bad = rule(HYGIENE.ci_cost_findings({"ci.yml": parse(FIXTURES / "ci-edited-no-carveout.yml")}, ""), "CI-005")
        self.assertEqual(sorted(finding.split()[3] for finding in bad), ["lighthouse", "run-e2e", "visual"])
        good = {"ci.yml": parse(FIXTURES / "ci-carveout.yml")}
        flagged = sorted(finding.split()[3] for finding in rule(HYGIENE.ci_cost_findings(good, ""), "CI-005"))
        self.assertEqual(flagged, ["run-node-ci", "windows-visual"])  # site-e2e runs on push only.
        agents = "- CI-005 exception (owner 2026-12-03): `windows-visual` and `run-node-ci` stay on pull requests.\n"
        self.assertEqual(rule(HYGIENE.ci_cost_findings(good, agents), "CI-005"), [])
        # A job name without the rule ID, or another job's exception, is not a named exception.
        self.assertEqual(len(rule(HYGIENE.ci_cost_findings(good, "windows-visual is fine\nCI-005: run-node-ci\n"), "CI-005")), 1)
        # An exception may name the required gate check of a run- producer.
        bad = {"ci.yml": parse(FIXTURES / "ci-edited-no-carveout.yml")}
        agents = "- CI-005 exception: `e2e` and `visual` stay on the pull request path.\n"
        self.assertEqual([f.split()[3] for f in rule(HYGIENE.ci_cost_findings(bad, agents), "CI-005")], ["lighthouse"])

    def test_os_matrix_and_label_gate(self):
        job = {"runs-on": "${{ matrix.os }}", "strategy": {"matrix": {"os": ["ubuntu-24.04", "macos-15"]}}, "steps": []}
        workflow = {"on": {"pull_request": None}, "jobs": {"test": job}}
        self.assertEqual(len(rule(HYGIENE.ci_cost_findings({"ci.yml": workflow}, ""), "CI-005")), 1)
        job["if"] = "contains(github.event.pull_request.labels.*.name, 'run-browser')"
        self.assertEqual(rule(HYGIENE.ci_cost_findings({"ci.yml": workflow}, ""), "CI-005"), [])
        workflow["on"] = {"schedule": [{"cron": "0 0 * * 1"}]}
        del job["if"]
        self.assertEqual(rule(HYGIENE.ci_cost_findings({"ci.yml": workflow}, ""), "CI-005"), [])

    def test_gate_runner_cases_in_fixtures(self):
        bad = HYGIENE.ci_cost_findings({"ci.yml": parse(FIXTURES / "ci-edited-no-carveout.yml")}, "")
        self.assertEqual([f.split()[3] for f in rule(bad, "CI-004")], ["e2e"])
        good = HYGIENE.ci_cost_findings({"policy.yml": parse(FIXTURES / "policy-carveout.yml")}, "")
        self.assertEqual(rule(good, "CI-004"), [])

    def test_gate_and_lint_jobs_must_use_the_small_runner(self):
        gate = {"needs": ["run-x"], "if": "${{ always() }}", "runs-on": "ubuntu-24.04", "steps": []}
        workflow = {"on": {"pull_request": None}, "jobs": {"x": gate, "lint": {"runs-on": "ubuntu-latest"},
                                                         "build": {"runs-on": "ubuntu-24.04"}}}
        self.assertEqual(sorted(f.split()[3] for f in rule(HYGIENE.ci_cost_findings({"ci.yml": workflow}, ""), "CI-004")),
                         ["lint", "x"])
        gate["runs-on"] = workflow["jobs"]["lint"]["runs-on"] = "ubuntu-slim"
        self.assertEqual(rule(HYGIENE.ci_cost_findings({"ci.yml": workflow}, ""), "CI-004"), [])

    def test_audit_reads_workflows_from_the_named_default_branch(self):
        repo, root = "owner/repo", "repos/owner/repo"
        encoded = base64.b64encode((FIXTURES / "ci-edited-no-carveout.yml").read_bytes()).decode()
        data = {root: {"default_branch": "trunk", "owner": {"login": "owner", "type": "User"}},
                root + "/contents/.github/workflows?ref=trunk": [
                    {"name": "ci.yml", "path": ".github/workflows/ci.yml", "type": "file"}],
                root + "/contents/.github/workflows/ci.yml?ref=trunk": {"content": encoded},
                root + "/contents/AGENTS.md?ref=trunk": HYGIENE.HttpError(404, "Not Found")}

        def fetch(path):
            value = data.get(path, OSError("not in fixture"))
            if isinstance(value, Exception):
                raise value
            return value

        result = HYGIENE.audit(fetch, repo, default_branch="trunk", now=datetime(2026, 12, 1, tzinfo=timezone.utc))
        self.assertTrue(rule(result["observed"]["ci_cost_findings"], "CI-002"))
        self.assertFalse(any("Default branch" in finding for finding in result["findings"]))
        self.assertEqual(result["coverage"]["rulesets"]["endpoint"], root + "/rules/branches/trunk")


if __name__ == "__main__":
    unittest.main()
