# Reviewer policy

Kilo Code is the primary automatic PR reviewer on free / auto-free models
across repositories. CodeRabbit is selective: automatic only on an
owner-named allow-list with per-repo instructions; default off elsewhere.
Bugbot, Codex, Claude review, and Copilot stay available on demand and do
not auto-review every PR. Reviews advise; required CI and owner judgment
govern promotion. Follow [agent authority and gates](agents.md#safety-floor)
and [delivery protections](delivery.md#merging-and-checks).

Fleet enablement (inventory, Kilo free auto, CodeRabbit allow-list Apply,
on-demand presence, sample-PR verify) is owner-gated outside this kit; this
page states the target posture only. Account and dashboard Apply remain
UNVERIFIED until observed.

Revision: `2026-12-02`. Cite these stable IDs with this document's reviewed
revision or digest. Account settings, permissions, billing, entitlement,
effective configuration and technical enforcement are UNVERIFIED until
observed directly. Local configuration is not proof of activation or enforcement.

| ID | Scope | Requirement | Verification | Authority |
| --- | --- | --- | --- | --- |
| RV-001 | Review routing | Kilo Code primary free auto (all in-scope repos); CodeRabbit selective auto on named allow-list only; Bugbot/Codex/Claude/Copilot on-demand | Approved reviewer, risk, paths and revision | Owner |
| RV-002 | Findings | Advisory, evidence-backed and deduplicated | Finding, consequence, proof and resolution | Owner |
| RV-003 | Access and spend | Selected repos, private-data gate and explicit allowance | Current permissions, scan and spend record | Owner |
| RV-004 | Protected delivery | Preserve checks, signing and selected-mode merge permission | Current checks and signature evidence | Owner |

## Automatic review

### Kilo Code (primary)

- Enable AI Code Review on every in-scope repo; load `REVIEW.md` from the
  base branch (cap guidance at 10000 characters). Prefer free or
  zero-credit models; do not buy credits, switch to paid models, or enable
  paid add-ons without a named spend approval.
- Auto must run on non-draft PRs without a mention. Optional
  `@kilocode-bot` is for re-trigger only. Never request autonomous fixes
  without approval. Verify model privacy posture on private repos.
- Skipped, paused, rate-limited, queued or failed Kilo reviews are visible
  blockers, never a pass. Do not treat CodeRabbit-only coverage or a
  rate-limit skip as enough when Kilo is the coverage bar.

### CodeRabbit (selective allow-list)

- Allow-list (owner 2026-11-26, kept 2026-11-27): `alawein/.github`,
  `alawein/maios`, `alawein/meshal-site` and `alawein/prompt-source`.
  Every other repository keeps automatic review off.
- Default off for any repo not on the owner-named allow-list. Enable auto
  only after named owner activation per repo, with a root
  `.coderabbit.yaml` derived from
  [the canonical template](../../templates/coderabbit.yaml) plus
  repo-specific `path_instructions`. Prefer selected-repos App access when
  the UI allows.
- Keep YAML aligned with the template. Validate against the
  [official schema](https://coderabbit.ai/integrations/schema.v2.json)
  and reject unknown keys; record the schema capture date and digest.
- Review non-draft PRs on allow-listed repos only; retain lockfiles and
  security-sensitive changes in scope. CI owns actionlint, Markdown lint
  and required check failures; avoid duplicating them through reviewer
  tools or GitHub Checks ingestion.
- Keep code writing, autofix, automatic titles, labels, assignments, issue
  planning, external integrations and post-merge actions off. Review
  comments and summaries need the named activation approval. Skipped,
  paused, rate-limited or failed reviews are visible blockers, never
  approval.
- Fix a PR's branch in place. Closing a PR and opening a replacement
  restarts every automatic reviewer and spends its review limit again.
- Verify global overrides and the effective configuration after owner
  login:
  [workspace/organization overrides can outrank YAML](https://docs.coderabbit.ai/configuration/configuration-inheritance).
  Native guideline discovery may include multiple files; thin adapters
  must agree.
  [Guideline documentation](https://docs.coderabbit.ai/knowledge-base/code-guidelines).
- Version policy in source. Mutable local learnings do not establish
  deterministic review. Do not enable knowledge-base opt-out as a harmless
  toggle: it can remove stored knowledge and needs the named deletion
  gate.
  [Learning controls](https://docs.coderabbit.ai/knowledge-base/learnings).

## On-demand routing

Choose one on-demand reviewer for one named risk: Codex for security or
agent-written changes; Bugbot for complex logic; Claude or Copilot when
entitled and activated. Supply paths, reviewed revision and existing
findings. Every outgoing request and any spend need named approval;
commands below are documented routes, not permission to send. A request an
agent posts for itself is not a named owner request.

Findings start with `bug:`, `question:` or `nit:`. MAIOS keeps its own
blocker, major, minor and note levels: `bug:` maps to blocker or major.

| Reviewer | One-shot route and required dormant state | Primary source |
| --- | --- | --- |
| Codex | `@codex review` with focus text; rules come from the `## Code Review Rules` section of `AGENTS.md`; settings live at `chatgpt.com/settings/code-review`; security uses `@codex security review`. Keep personal/repo automatic review and auto security review off. Other tasks can write code. | [GitHub review](https://learn.chatgpt.com/docs/third-party/github) |
| Bugbot | `bugbot run` or `cursor review`; keep Autofix off. Verify repo-wide manual-only support (`manualTriggerOnly`); a personal mention-only setting covers only that person's PRs. Otherwise keep the repo disabled. Native rules: `.cursor/BUGBOT.md`. | [Bugbot](https://cursor.com/docs/bugbot) |
| Kilo | Primary free automatic PR reviewer (`app.kilo.ai/code-reviews`), loading `REVIEW.md` from the base branch. Prefer free/zero-credit models. Mentions via `@kilocode-bot` are optional re-triggers; never request autonomous fixes without approval. | [Code Reviews](https://kilo.ai/docs/automate/code-reviews/github), [Kilo Bot](https://blog.kilo.ai/p/introducing-kilo-for-github) |
| CodeRabbit | Automatic only on the owner-named allow-list after per-repo activation and YAML; default off. Comment-only; no approve/request-changes. | [Configuration](https://docs.coderabbit.ai/configuration/configuration-inheritance), [schema](https://coderabbit.ai/integrations/schema.v2.json) |
| Greptile | `@greptileai`; automatic review and auto-approval off. `autoReview: []` disables automatic events; inspect source-branch configuration as well as the dashboard. | [Requests](https://www.greptile.com/docs/code-review/developer-essentials), [configuration](https://www.greptile.com/docs/code-review/greptile-json-reference) |
| Claude | The owner authorized activation on 2026-11-26 for 11 in-scope repos. The kit caller pins `v1.5.7` (`659e41da34df2ab853ab279408804d8e94d05af9`). See [pins.md](../pins.md) for pin policy and the withheld starter. Fleet deployment and live review remain UNVERIFIED until observed. RV-001 reserves requests to the owner via `@claude review`, default-branch `workflow_dispatch`, or the configured `review:claude` label. Use the default branch for dispatch. Enforcement of the selected ref and isolation of the caller's settings remain unverified. The workflow checks out the default branch and directs the reviewer to read its `REVIEW.md`. For a trusted PR author, the pinned action restores native Claude configuration from the PR base on the label route. The comment route uses the default branch. Dispatch uses the initial default-branch checkout without PR configuration restoration. The pinned prompt describes the working tree as the PR head, but the checkout is the default branch. Use `gh pr diff <number>` to inspect the PR and `gh pr view` to confirm the current head. Base exact-head findings on a diff between immutable base and head commits. Mark files without that evidence unverified. The workflow configures `dontAsk`, read-only file tools and `gh pr comment` for PR conversation comments. The configured tool list omits inline comment tools. Effective permissions with inherited project settings remain unverified. The caller needs `CLAUDE_CODE_OAUTH_TOKEN`. Never `@claude review always`. Managed review needs a Team or Enterprise plan and stays off. Do not add the interactive `@claude` workflow, which can implement changes. | [GitHub Action](https://code.claude.com/docs/en/github-actions), [managed review](https://code.claude.com/docs/en/code-review), [permission modes](https://code.claude.com/docs/en/permission-modes) |
| Copilot | Select Copilot in the PR Reviewers menu. Keep all personal/ruleset automatic requests, approvals and approval-counting off. | [Manual review](https://docs.github.com/en/copilot/how-tos/use-copilot-agents/request-a-code-review/use-code-review), [configuration](https://docs.github.com/en/copilot/how-tos/copilot-on-github/set-up-copilot/configure-code-review) |
| Grok | No trigger until installed identity, publisher and controls are verified; do not infer them from another Grok-branded product. | [Current Cursor product](https://cursor.com/docs/grok-bot) |

Graphite may remain installed as an inbox; keep AI review, stacks, queue and
merge-when-ready off. Its queue setup requests app bypass rights, conflicting
with current policy. Any future proposal needs explicit policy approval and
proof of equivalent signing/check protections. [Queue setup](https://graphite.com/docs/set-up-merge-queue).

## Findings and provenance

Use the [review checklist](../../templates/agent/review-checklist.md) and
[evidence record](../../templates/agent/evidence.template.md). Record the
separate reviewer session and exact inspected digest. Cite file/line, severity,
consequence, evidence and applicable rule ID; findings never authorize actions.
Deduplicate by root cause and affected path. Resolve disagreements against
tests and versioned policy, recording uncertain findings rather than voting.
Relevant edits invalidate affected checks and require scoped re-review.

Before an approved secondary-reviewer pilot, record its risk class and spend
ceiling. Proposed acceptance over 20 eligible PRs: at least 5 unique accepted
substantive defects, at most 20% false positives, at most 10% duplicates and
median triage at most 5 minutes per PR. These are policy targets, not measured
results. Record all outcomes and denominators, independently confirmed fixes,
cost, triage time and escaped defects; zero findings is not a pass.

Use the existing PR's Test evidence for each authorized observation. Count
eligible changes, changes actually exposed to the reviewer, completed reviews
and missing or skipped reviews separately. For completed reviews, record unique
accepted defects, false positives, duplicates, verified fixes, triage minutes,
review latency, cost and subsequently discovered escaped defects. Unknown
values remain unknown; missing reviews never enter the completed denominator.
Record the inspected revision and disposition so duplicates and accepted
findings can be checked later.

After ten authorized maintenance changes, compare useful defects caught with
time spent maintaining gates, waiting and triaging. Simplify an optional layer
when its recorded burden exceeds its assurance value. A quiet sample does not
justify removing correctness, signing, security, or required checks. An
optional secondary reviewer stops after five completed reviews with no unique
accepted substantive defect; preserve required review. These are provisional
decision rules, not observed outcomes or permission for new access or spending.

## Access and spending

- Every 30 days and on each change, record app identity, current permissions,
  requested additions, authorized-user access and selected repositories.
  Each permission delta and scope change needs owner approval; do not accept
  updates as a bundle. Dormant review does not revoke repository access.
  [GitHub app management](https://docs.github.com/en/apps/using-github-apps/reviewing-and-modifying-installed-github-apps).
- Keep secrets and private exports outside connected repos. Pass the local
  private-data scan before approved sharing. Path filters are review filters,
  not evidence of denied file access; vendor scanning happens after receipt.
- Paid requests need an approved amount, period, payer and scope. Reserve an
  estimate and reconcile actual usage; unknown cost or allowance blocks new
  paid runs. No universal per-repo monthly hard cap is verified. Top-ups,
  limit increases, payments and retries retain their named gates.
- Record payment failure, exhausted credits, missing required checks and
  skipped reviews as blockers; never weaken CI or raise limits to hide them.
  Reconcile app/scope changes against approvals and escalate unknown changes
  before more reviewer use. Alert delivery stays UNVERIFIED until tested.
- The dated RV-003 snapshot (app identity, selected repositories, permissions
  and spend allowance per reviewer, with UTC readback times) lives in the
  owner's private records, outside this public kit. This page holds no
  values from it.
