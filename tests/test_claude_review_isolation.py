"""The Claude review job must scrub secrets from the subprocesses its tools start."""

import unittest
from pathlib import Path

import yaml

WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/claude-review.yml"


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


if __name__ == "__main__":
    unittest.main()