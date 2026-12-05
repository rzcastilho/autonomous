# Implementation Plan: Init opens a pull request

**Branch**: `062-init-opens-pull-request` | **Date**: 2026-11-26 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/062-init-opens-pull-request/spec.md`

## Summary

`scripts/autonomous init` stops at a committed branch today (spec 061). This slice publishes it. Before the
session, the attempt-1 container now runs the feature-run credential assessment (`PublishAuth.preflight/2`,
exit 90), and after the 061 fetch and remote-file check it looks up an open pull request from
`autonomous-init` (`gh pr list`, exit 92) and the branch on the push remote (`git ls-remote`, exit 87); a
failed lookup exits 88. The wrapper removes the run's state directory on every pre-session refusal. After the
host commit, `target_init.py body` assembles the pull request body from the committed file's declared tables,
the agent's closing message (now stored masked in `session.json`), the proof image tag and fixed text. A
third container run of the existing `init-session` entrypoint (`AUTONOMOUS_INIT_ATTEMPT=publish`) masks the
body again, pushes the branch with a plain non-force push (`Worktree.push_new/3`) and opens the pull request
with the existing `PullRequest.open/2`. No session runs in that container. On success the wrapper removes
the worktree (the local branch stays: it is the head) and prints the URL. A push or pull-request failure
prints the existing `PublishOutcome` text, keeps branch and worktree, prints the hand-publish commands, and
exits 91. Constitution 15.0.0 amends Principle III limits (1) and (3) first. Every other command is
byte-identical.

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 (via `mise exec`); Python >= 3.11 stdlib
(`scripts/target_init.py`); POSIX sh (`scripts/autonomous`, `scripts/container-entrypoint.sh`).

**Primary Dependencies**: existing only — `gh` (already in every image), git, `PublishAuth`,
`PullRequest`, `PublishOutcome`, `CredentialMask`, `Worktree.network_invocation/4`, `tomllib`.

**Storage**: No Mnesia change (schema stays v11). State-directory files: `session.json` gains `closing`;
new `pr-body.md`, `publish.json`; `result.json` gains `pr_url`, `pushed`, `worktree_removed`
(data-model.md). Target: one pushed branch and one pull request.

**Testing**: ExUnit. Extended: `init/prepare_test` (steps 0, 3, 4 with `:publish_facts` and the `gh` seam;
bare remote with and without `autonomous-init`; unreachable remote), `init/session_test` (`closing` masked),
`worktree_test` (`push_new/3`: new branch ok, diverging
remote rejected, argv never has `--force*`/`-u`; `remote_branch?/3` present/absent/failure),
`report_test` (new reasons), `pull_request_test` (`open/3` runner seam; `open/2` argv unchanged), `target_init_py_test` (`body`: order, omitted, `no rationale given`, dropped
undeclared heading, registry table, cut at 60,000 bytes; `report` published/publish_failed),
`container_init_cli_test` (StubDocker: 90/92 pass-through, state dir removed for 86-88/90/92, step 15a/16
order and argv, success/91/interrupt output, worktree-removal warning, no publish run on 89),
`container_init_session_step_test` (`publish` accepted, other values still 2), `init/request_test` (closing
headings in the prompt). New: `init/cli_test` (attempt `publish`, exit 90/91/92), `init/publish_test` (bare remote + `gh` seam: success, push rejected, PR failed, masked body,
no session/runtime started). Unchanged guards must stay green: `session_env_inheritance_test`,
`init_no_inference_guard_test`, `init_schema_parity_test`. Smoke (by hand): `scripts/container-smoke.sh
init-pr`.

**Target Platform**: Linux host + the orchestrator container (dev, local release, or recorded published image).

**Project Type**: OTP application + CLI wrapper + host-side helpers.

**Performance Goals**: N/A. One more container boot (publish) per successful `init`; two bounded network
lookups before the session.

**Constraints**: credential, open-PR and leftover checks before any session/worktree/branch/state dir
(FR-009, FR-012, FR-020); never force-push, never retry (FR-011); body masked, no build output (FR-006); the
agent never holds the credential (FR-015); other commands byte-identical (FR-018).

**Scale/Scope**: new `Autonomous.Init.Publish`; edits to `Init.Prepare` (steps 0, 3, 4), `Init.Cli`
(`publish` attempt, exit codes 90-92), `Init.Session` (`closing`), `Worktree` (`push_new/3`,
`remote_branch?/3`), `PullRequest` (`open/3` with a `:gh` runner; `open/2` byte-identical), `Report`
(four reason clauses), `Mix.Tasks.Autonomous.Init` (doc only),
`priv/prompts/init.md` (closing headings); `scripts/target_init.py` (`body`, `report` outcomes),
`scripts/autonomous` (`init` steps 10, 15a-18, usage, header), `scripts/container-entrypoint.sh` (accept
`publish`), `scripts/container-smoke.sh` (`init-pr`); constitution; docs (runbook, container, enforcement,
CLAUDE.md).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|-----------|--------|------|
| I. Pure core, isolated contracts | Pass | Body assembly is a pure function of files (Python, unit-tested); `gh` and `git` stay behind `PullRequest`, `Worktree` and the `gh` seam. No `Pipeline`/`Release` change. |
| II. Fail loud at boundaries | Pass | Every new refusal names cause and next action (90/92/87/88); a failed lookup refuses instead of assuming none (FR-013); a rejected push is reported, never forced or retried. |
| III. Container-bounded execution | **Amend → Pass** | Limit (3) says publishing the commit "is a later slice"; limit (1) allows reading the proposed file only "to validate and build it". **15.0.0** (research R10) lets operator-invoked `init` push only `autonomous-init` (never force) and open one pull request from the orchestrator's publishing step, and read the proposed file to describe it in the body. The credential bullet is unchanged and satisfied: credentials reach the init containers as for any start, `config/runtime.exs` removes them from the OS env, and the publish container runs no session. Lands before implementation (first task). |
| IV. Cost transparency; drain, don't kill | Pass | The credential check precedes any session cost (US2). Cost is still printed on every outcome. Publishing adds no model cost. Nothing kills a session. |
| V. Human-in-the-loop escalation | Pass | The pull request *is* the human review: nothing merges, nothing reaches the checkout without a human merge and pull. Rationale is the agent's, unedited; missing rationale is stated, not invented. |
| VI. Idiomatic Elixir/OTP | Pass | `with` chains and tagged reasons; no new process; the publish VM starts no supervisor. |
| VII. Operator surfaces tell the truth | Pass | Real identifiers in every line (`autonomous-init`, remote, URL, paths); existing `PublishOutcome` wording; hand-publish commands name files that exist. Console untouched. |
| Persistence | Pass | No store; state-directory files only (061 receipt model). |

**Post-design re-check**: Pass with the 15.0.0 amendment. No new privilege, mount, device, image package or
store change. The only new write outside the state directory and the 061 commit is the pushed branch and the
pull request, both on the remote.

## Project Structure

### Documentation (this feature)

```text
specs/062-init-opens-pull-request/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── wrapper-init-cli.md     # delta over 061: steps 15a-18, exit codes 90-92
│   ├── init-preflight.md       # Prepare steps 0, 3, 4 and their lines
│   ├── init-publish.md         # publish container, push, PR, outputs
│   └── init-pr-body.md         # closing headings, body shape, size, masking
├── checklists/
└── tasks.md                    # /speckit-tasks
```

### Source Code (repository root)

```text
scripts/
├── autonomous                 # init: pass 90/92, rm state dir on refusals, steps 15a-18, usage, header 90-92
├── container-entrypoint.sh    # AUTONOMOUS_INIT_ATTEMPT accepts "publish"
├── target_init.py             # body; report --outcome published|publish_failed
└── container-smoke.sh         # init-pr (disposable GitHub repo)
lib/autonomous/
├── init/prepare.ex            # step 0 credential, step 3 open PR, step 4 remote branch
├── init/publish.ex            # NEW: mask body, push_new, PullRequest.open, publish.json
├── init/cli.ex                # attempt :publish dispatch; exit codes 90, 91, 92
├── init/session.ex            # closing (masked final_text) in session.json
├── worktree.ex                # push_new/3, remote_branch?/3
├── pull_request.ex            # open/3 (:gh runner seam); open/2 delegates, byte-identical
└── report.ex                  # init_publish_credential, init_pr_open, init_lookup_failed, init_leftover :remote_branch
priv/prompts/init.md           # closing-message headings
test/autonomous/init/publish_test.exs   # NEW; plus the extended tests in Technical Context
.specify/memory/constitution.md          # 15.0.0
docs/runbook.md, docs/container.md, docs/enforcement.md, CLAUDE.md
```

**Structure Decision**: Existing 061 layout. Publishing joins the `Autonomous.Init` namespace and reuses the
feature-run publishing modules; the host side keeps the 061 pattern (wrapper step calling a stdlib helper).

## Complexity Tracking

No unjustified violation (Principle III is amended, not deviated from). Choices worth naming:

| Choice | Why Needed | Simpler Alternative Rejected Because |
|--------|------------|-------------------------------------|
| Third container run for publishing | Credentials, `PublishAuth`, `PullRequest`, `PublishOutcome` and `CredentialMask` live in the VM; the commit happens on the host after the attempt containers exit | Host `gh`/`git` = second publishing implementation, no masking, `gh` maybe absent on host |
| `Worktree.push_new/3` instead of `push/2` | `push/2`'s lease can overwrite a branch someone else created (FR-011) | An option on `push/2` mixes two push semantics in a function feature runs depend on |
| `git ls-remote` for the remote branch | Fetch without prune leaves stale tracking refs (false 87) | `fetch --prune` changes 061's fetch and prunes the operator's refs |
| Body assembled in Python | Sections come from the file's tables; only Python has `tomllib` here | An Elixir TOML dependency for one read |
| State dir removed on every pre-session refusal | FR-009/SC-002 say "no state directory"; the container needs the dir as input | A separate preflight container boot per `init` |
