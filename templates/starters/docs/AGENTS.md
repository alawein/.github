# {{name}}

{{description}}

This file is the one source of truth for any AI agent working here. Tool files
(`CLAUDE.md`, Cursor rules) only point to it. Keep it under 150 lines. Every
line must prevent a mistake.

## Start here

1. Read this file.
2. Read the last 20 lines of `docs/lessons.md`.
3. Run `git status` and the check command below once, before any change.
4. Shared standards: the `alawein/.github` repo, `docs/system/agents.md` for
   agent rules and `docs/system/delivery.md` for branches, commits, and PRs. This
   file adds restrictions; it cannot relax owner gates or account policy.
   Follow AG-002 in the shared agent policy for precedence.

Stack naming and structure guidance lives in `docs/system/repos.md#stack-conventions`
in `alawein/.github`. Follow the current framework and package layout; do not
copy the shared guidance into this instruction file.

## Commands

| Task | Command |
| --- | --- |
| Install | `winget install Casey.Just` |
| Run | `just --list` |
| Test | `just test` |
| Lint | `just lint` |
| Build | `just build` |
| All checks (run before every PR) | `just check` |

Shell: PowerShell on Windows, bash in CI.

Install Node.js/npm for `markdownlint-cli2@0.23.2` and lychee for local links
before running `just check`.

## Layout

| Path | What is in it |
| --- | --- |
| `README.md` | Front door. Links every page in `docs/` |
| `docs/overview.md` | First page. Add one page per topic and link it from `README.md` |
| `docs/` | Docs. `docs/lessons.md` is the lessons log |

## Rules for this repo

- Plain words, short sentences, American spelling, no em dashes. A fact has one home: link to it, never copy it.
- Every page is linked from `README.md`. A page holds one topic.
- Behavior changes come with a test, written first.
- CI follows the shared [cost rules](https://github.com/alawein/.github/blob/main/docs/ci.md#cost-rules) (`CI-001` to `CI-010`). State expected minutes per pull request here once CI runs.
- One topic per PR, about 300 changed lines or fewer.

## Do not touch without asking

- `LICENSE`, if the repo has one.
- `.markdownlint-cli2.yaml` and `.lycheeignore`. Fix the text, not the lint rule.
- Rulesets, branch protection, and CI permissions.
- Secrets, `.env` files, and anything that holds credentials. Never open
  them, print them, or copy them into a file.

## Remote actions

For each new task, name the repository, target branch and scope, and follow
the owner's selected publishing mode under AG-001 in the shared agent policy.
If no mode is selected, ask before publishing. Checks and review approval do
not supply owner merge permission. Other gated actions need named approval;
never expose secrets.

## Verify before you say done

- Run `just check`. Paste the commands and results into the PR's Test
  evidence section.
- Open each page you changed and follow every link you added.
- No "done" without command output. If a check could not run, say "not run"
  and why.

## Skills

None yet. List skills here by name and path using the
[shared skill placement guidance](https://github.com/alawein/.github/blob/main/docs/system/agents.md#prompts-and-skills).

## Known traps

- Local and PR link checks run offline; external links are scanned nightly. Open a reported external URL before changing `.lycheeignore`.
- The README opens with a picture element, not a heading. Do not add a title line above it.

## Close out

1. Prepare PR text from the template; open it only within the selected mode.
2. Add one line to `docs/lessons.md`.
3. Leave no stray files: stage named paths only, never `git add -A`.
