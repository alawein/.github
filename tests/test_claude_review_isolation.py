"""Claude review isolation and exact-revision evidence."""

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/claude-review.yml"
BASH = shutil.which("bash")


def claude_step(doc: dict) -> dict:
    for job in doc["jobs"].values():
        for step in job.get("steps", []):
            if str(step.get("uses", "")).startswith("anthropics/claude-code-action@"):
                return step
    raise AssertionError("no claude-code-action step")


def require_subprocess_scrub(step: dict) -> None:
    value = str(step.get("env", {}).get("CLAUDE_CODE_SUBPROCESS_ENV_SCRUB", ""))
    if value != "1":
        raise ValueError(f"expected CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1, got {value!r}")


class ClaudeReviewIsolation(unittest.TestCase):
    def test_subprocess_env_scrub_is_on(self):
        step = claude_step(yaml.safe_load(WORKFLOW.read_text(encoding="utf-8")))
        require_subprocess_scrub(step)

    def test_sandbox_is_installed_before_claude(self):
        steps = next(iter(yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))["jobs"].values()))["steps"]
        names = [s.get("name", "") for s in steps]
        claude = next(i for i, s in enumerate(steps) if str(s.get("uses", "")).startswith("anthropics/claude-code-action@"))
        sandbox = names.index("Install the subprocess sandbox")
        self.assertLess(sandbox, claude)
        self.assertRegex(steps[sandbox]["run"], r"apt-get install [^\n]*bubblewrap")

    def test_bad_change_is_caught(self):
        doc = yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))
        step = claude_step(doc)
        step.pop("env", None)
        with self.assertRaises(ValueError):
            require_subprocess_scrub(step)

    def test_prompt_uses_only_captured_revisions_for_findings(self):
        inputs = claude_step(yaml.safe_load(WORKFLOW.read_text(encoding="utf-8")))["with"]
        prompt = inputs["prompt"]
        self.assertIn("`git show ${{ steps.evidence.outputs.policy-sha }}:<path>`", prompt)
        self.assertIn(
            "git diff --no-ext-diff --no-textconv "
            "${{ steps.guard.outputs.base-sha }}...${{ steps.guard.outputs.head-sha }}",
            prompt,
        )
        args = inputs["claude_args"]
        allowed = args.split('--allowedTools "', 1)[1].split('"', 1)[0]
        self.assertNotIn("gh pr diff", allowed)
        self.assertNotIn("gh pr comment", allowed)
        self.assertIn('--disallowedTools "Bash(gh pr comment:*)"', args)
        self.assertIn("--json-schema", args)


@unittest.skipUnless(BASH, "bash is required to exercise workflow steps")
class ClaudeReviewRevisions(unittest.TestCase):
    def setUp(self):
        self.steps = yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))["jobs"]["review"]["steps"]
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.remote = self.root / "remote"
        self.checkout = self.root / "checkout"
        self.output = self.root / "output"
        self.summary = self.root / "summary"
        self.published = self.root / "published"
        self.env = {
            "GH_POST": self.published.as_posix(),
            "GH_TOKEN": "fixture",
            "GITHUB_OUTPUT": self.output.as_posix(),
            "GITHUB_SERVER_URL": "https://github.com",
            "GITHUB_STEP_SUMMARY": self.summary.as_posix(),
            "PR_NUMBER": "1",
            "REPO": "example/repo",
        }

    @staticmethod
    def git(cwd, *args):
        return subprocess.run(
            ["git", "-c", "core.hooksPath=/dev/null", "-C", str(cwd), *args],
            capture_output=True, text=True, check=True,
        ).stdout.strip()

    def commit(self, name, body):
        (self.remote / name).write_text(body, encoding="utf-8")
        self.git(self.remote, "add", name)
        self.git(
            self.remote, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
            "-c", "commit.gpgsign=false", "commit", "-m", body,
        )
        return self.git(self.remote, "rev-parse", "HEAD")

    def run_step(self, name, reply, **overrides):
        step = next(step for step in self.steps if step["name"] == name)
        fake_gh = """gh() {
          case "$1" in
            api) test "$GH_EXIT" = 0 && printf '%s\\n' "$GH_REPLY" ;;
            pr) test "$*" = 'pr comment 1 --repo example/repo --body-file -' && cat > "$GH_POST" ;;
            *) return 1 ;;
          esac
        }
        """
        return subprocess.run(
            [BASH, "-c", fake_gh + step["run"]],
            cwd=self.checkout,
            env={**os.environ, **self.env, "GH_REPLY": reply, "GH_EXIT": "0", **overrides},
            capture_output=True, text=True,
        )

    def test_guard_rejects_missing_base_and_forks(self):
        self.checkout.mkdir()
        self.env.update(
            EVENT_NAME="workflow_dispatch", PR_NUMBER_INPUT="1", HAS_OAUTH="true",
            HAS_API_KEY="false", MODEL="claude-fixture", MAX_TURNS="15",
        )
        for metadata in (f"false\t\t{'a' * 40}", f"true\t{'b' * 40}\t{'a' * 40}"):
            with self.subTest(metadata=metadata):
                result = self.run_step("Validate caller inputs and auth secret", metadata)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertFalse(self.output.exists())

    def test_fetch_keeps_policy_checkout_and_rejects_pre_review_drift(self):
        self.remote.mkdir()
        self.git(self.remote, "init", "-b", "policy")
        ancestor = self.commit("REVIEW.md", "original policy")
        policy = self.commit("REVIEW.md", "trusted policy")
        self.git(self.remote, "switch", "-c", "base", ancestor)
        base = self.commit("base.txt", "base change")
        self.git(self.remote, "switch", "-c", "head", ancestor)
        head = self.commit("REVIEW.md", "untrusted PR content")
        self.git(self.root, "clone", "--branch", "policy", "--depth", "1",
                 self.remote.as_uri(), str(self.checkout))
        self.assertEqual(self.git(self.checkout, "rev-parse", "--is-shallow-repository"), "true")
        self.env.update(BASE_SHA=base, HEAD_SHA=head)

        exact = self.run_step("Capture policy and PR diff revisions", f"{base} {head}")
        self.assertEqual(exact.returncode, 0, exact.stdout + exact.stderr)
        self.assertEqual(self.output.read_text(encoding="utf-8").splitlines(), [f"policy-sha={policy}"])
        self.assertEqual(self.git(self.checkout, "rev-parse", "HEAD"), policy)
        self.assertEqual((self.checkout / "REVIEW.md").read_text(encoding="utf-8"), "trusted policy")
        comparison = self.git(self.checkout, "diff", "--no-ext-diff", "--no-textconv", f"{base}...{head}")
        self.assertIn("+untrusted PR content", comparison)
        self.assertNotIn("+trusted policy", comparison)
        self.assertNotIn("extraheader", self.git(self.checkout, "config", "--local", "--list"))
        self.assertFalse((self.checkout / ".git" / "FETCH_HEAD").exists())
        for sha in (policy, base, head):
            self.assertIn(sha, self.summary.read_text(encoding="utf-8"))

        self.output.unlink()
        stale = self.run_step("Capture policy and PR diff revisions", f"{ancestor} {head}")
        self.assertNotEqual(stale.returncode, 0)
        self.assertIn("changed before review", stale.stdout)
        self.assertFalse(self.output.exists())

    def test_publisher_requires_valid_result_and_current_revisions(self):
        self.checkout.mkdir()
        policy, base, head = ("a" * 40, "b" * 40, "c" * 40)
        advisory = 'No findings. Coverage: exact diff.\nLiteral shell text: $(not a command)'
        self.env.update(
            POLICY_SHA=policy, BASE_SHA=base, HEAD_SHA=head, MODEL="claude-fixture",
            REVIEW_CONCLUSION="success",
            REVIEW_OUTPUT=json.dumps({"status": "complete", "advisory": advisory}),
        )
        publish = "Publish exact-revision advisory"
        expected = f"{base} {head}"
        for reply, overrides in (
            (f"{base} {policy}", {}),
            (f"{policy} {head}", {}),
            ("", {"GH_EXIT": "1"}),
            (expected, {"REVIEW_CONCLUSION": "failure"}),
            (expected, {"REVIEW_OUTPUT": ""}),
            (expected, {"REVIEW_OUTPUT": "not json"}),
            (expected, {"REVIEW_OUTPUT": '{"status":"complete","advisory":" "}'}),
            (expected, {"REVIEW_OUTPUT": '{"status":"incomplete","advisory":"coverage missing"}'}),
        ):
            with self.subTest(reply=reply, overrides=overrides):
                rejected = self.run_step(publish, reply, **overrides)
                self.assertNotEqual(rejected.returncode, 0, rejected.stdout + rejected.stderr)
                self.assertIn("Review incomplete", rejected.stdout)
                self.assertFalse(self.published.exists())

        complete = self.run_step(publish, expected)
        self.assertEqual(complete.returncode, 0, complete.stdout + complete.stderr)
        body = self.published.read_text(encoding="utf-8")
        for sha in (policy, base, head):
            self.assertIn(sha, body)
        self.assertTrue(body.endswith(advisory + "\n"), body)


if __name__ == "__main__":
    unittest.main()
