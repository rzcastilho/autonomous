# Implementation Plan: Init generates the target file

**Branch**: `061-init-generates-target-file` | **Date**: 2026-11-25 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/061-init-generates-target-file/spec.md`

## Summary

Add `scripts/autonomous init --target <repo>`, the one command that runs an agent session for a target
without `.autonomous.toml`. The wrapper refuses offline first (file in the checkout: 86), resolves the base
image with the existing `identity_image` order, takes a host lock for the whole command (87), and runs a
one-shot container (`init-session`) that fetches `<pr_remote>/<pr_base>` with the strict variant of the
spec 051 bounded fetch (88), refuses a file on the fetched base (86) or a leftover `autonomous-init` branch
or worktree (87), forks the branch from the fetched sha into `<state_root>/worktrees/<segment>/init`, and
runs one recorded session (`:init` route, default `opus`) whose prompt is a static pack plus an embedded
schema. That VM starts only the session stack (no `:autonomous` application, no store, no endpoint), so no
run record can exist. Back on the host, three checks run in order with the start's own code: only
`.autonomous.toml` changed (`target_init.py scope`), the file validates (`target_file.py check`), the
target image builds (`target_file.py registries` + `target_image.py ensure` on the base image, plus
`target_image.py engine` when `docker = true`). Check 1 first compares the target's git control files
(config, hooks, info attributes, worktree config) with a snapshot taken before each attempt, and every
host-side git command runs with `core.fsmonitor=false` and `core.hooksPath=/dev/null` forced through
`GIT_CONFIG_*` (commit also `--no-verify`), so the session cannot make the host run code. A failure
is fed back once as the prompt of a second attempt in the same worktree; a second failure exits 89 with the
worktree kept; an interrupt runs no later step and exits 89. On success the host commits exactly
`.autonomous.toml` on `autonomous-init` and prints the branch, the worktree, every conversation path and the
cost with its source (reported, or the `:init` estimate). Nothing is pushed. Constitution 14.0.0 (landed
before implementation) amends Principle III limits (1)-(3) and (8) and the conversation-file clause for
`init`. Every other command stays byte-identical, and the default models map, recorded run settings and
Configuration page do not gain `init`.

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 (via `mise exec`); Python >= 3.11 stdlib (`scripts/target_init.py`,
existing `target_file.py`/`target_image.py`); POSIX sh (`scripts/autonomous`, `scripts/container-entrypoint.sh`).

**Primary Dependencies**: existing only — `jido_harness`/`jido_claude` (session), Phoenix PubSub (recorder
broadcast), git, Docker + Compose v2, util-linux `flock` on the host (new host requirement for `init` only).

**Storage**: No Mnesia change (schema stays v11); the store is never opened by `init`. Host files under
`<state_root>/init/<segment>/<stamp>/` (data-model InitRun); conversation files under
`<state_root>/transcripts/<segment>/init/`; one commit on branch `autonomous-init` of the target.

**Testing**: ExUnit. New: `test/autonomous/init/prepare_test.exs` (temp repos + local bare remote: fetch
failure, missing base ref, remote file, leftover branch, leftover worktree, fork from fetched sha, checkout
and local base untouched), `init/session_test.exs` (FakeSdk: request, identity, session-death restart,
`SessionRecord`, no `Autonomous.Store` call), `init/request_test.exs` (`build_init/1`: exact prompt,
`:init` model, shared permissions/metadata, only `{{FORK}}`/`{{FEEDBACK}}` vary), `target_init_py_test.exs`
(scope classes incl. rename, staged, untracked, ignored, commit, branch switch; feedback; commit adds exactly
one path, `-f` on an ignored file; report), `container_init_cli_test.exs` (StubDocker: order/codes 2-5/86-89,
no docker call before 86, retry flow, no third run, printed paths, other commands' argv unchanged),
`init_schema_parity_test.exs`, `init_no_inference_guard_test.exs` (SC-006). Extended: `config_test` (`:init`
route and cost estimate, `Config.models()` default unchanged), `run_defaults_parity_test` (`run.models.init`
refused both sides), `target_image_py_test` (worktree and checkout with the same bytes give the same tag),
`conversation_identity_test`
(`:init` kind), `conversation_coverage_test` (new site), `worktree_test` (`fetch_base/2`; `refresh_base/2`
unchanged), `container_*_step_test` (`init-session` accepted, no lock). Smoke (by hand):
`scripts/container-smoke.sh init` (SC-001, real agent).

**Target Platform**: Linux host + the orchestrator container (dev, local release, or recorded published image).

**Project Type**: OTP application + CLI wrapper + host-side helpers.

**Performance Goals**: N/A. At most two container runs and two target-image builds per invocation; the
second build reuses layers.

**Constraints**: every refusal before any branch/worktree/image (SC-002); commit only after all three checks
pass, one path (SC-003); one retry per command (SC-004); no target-reading inference code (SC-006); no run
record (SC-007); other commands byte-identical (SC-008); container is the session boundary, publishing
credentials never reach the session (Principle III).

**Scale/Scope**: new modules `Autonomous.Init.{Cli,Prepare,Session,Runtime}`, `Mix.Tasks.Autonomous.Init`;
edits to `PhaseRequest` (`build_init/1`), `Worktree` (`fetch_base/2`), `Config` (`:init` route and cost
estimate defaults outside the shared maps), `ConversationIdentity` (`:init` kind), `Report` (init reasons); new
`scripts/target_init.py`; `scripts/autonomous` (`init` command), `scripts/container-entrypoint.sh`
(`init-session`), `scripts/container-smoke.sh` (`init`); prompts `init.md`, `init_schema.md`,
`init_retry.md`; fixture `test/fixtures/init_target/`; constitution; docs (runbook, container, enforcement,
CLAUDE.md).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|-----------|--------|------|
| I. Pure core, isolated contracts | Pass | `build_init/1` is pure (prompt packs + options); the harness is reached only through the existing `ConversationSite`/`PhaseSession` boundary. No decision surface (`Pipeline`, `Release`) touched. |
| II. Fail loud at boundaries | Pass | Every refusal names its cause and the next action (86/87/88, FR-019); a failed fetch refuses instead of the lenient `refresh_base` fallback; check output is the producer's own text; `run.models.init` in a target file is refused, not ignored. |
| III. Container-bounded execution | **Amend → Pass** | Limit (1) restricts reads to the operator checkout; `init` must validate and build the proposed file from its own worktree. Limit (2) refuses every session-bearing start without the file; `init` is the named exception. Limit (3) allows `init` to propose the file "as a pull request"; this slice stops at a committed branch. Limit (8): the proof build hands declared registry tokens to agent-written, unreviewed build steps; 14.0.0 names this as accepted and `init` prints each variable it hands over. Constitution **14.0.0** (research R13) states all four precisely and lands before implementation (T001 first). Session containment is unchanged (same tools, `bypass_permissions`, container boundary, no publishing credential in the session); host-side git against the worktree runs with repository-configured execution disabled and after a control-file comparison (research R16), so the container stays the boundary. |
| IV. Cost transparency; drain, don't kill | Pass | Each attempt's cost is `Cost.for_phase(:init, result)`: reported spend, else the `:init` per-phase estimate (`Config.cost_estimate(:init)`, default 0.60, no entry added to the shared estimates map). `SessionRecord`/`InitResult` carry the amount and its source; the wrapper prints `(reported)` or `(estimate)`. No Ledger because there is no run. Nothing kills a session: a deadline is the session's own (`PhaseSession`); an interrupt stops the one-off container, runs no later step and commits nothing. |
| V. Human-in-the-loop escalation | Pass | `init` never resolves an ambiguity for the human: absence of evidence omits the key; the rationale per section and the kept branch go to human review; nothing is pushed or merged. |
| VI. Idiomatic Elixir/OTP | Pass | `with` pipelines and tagged reasons in `Init.Prepare`; `Init.Runtime` is a plain supervisor of existing children; no new GenServer. |
| VII. Operator surfaces tell the truth | Pass | `init` prints real identifiers (`autonomous-init`, paths, exit codes, conversation files) and the cost with its source (`reported` or `estimate`); console untouched. |
| Persistence (Technology Stack) | **Amend → Pass** | The conversation-file clause says Mnesia is authoritative for capture; `init` sessions have no record by design (FR-016). 14.0.0 names the printed path as their receipt. |

**Post-design re-check**: Pass with the 14.0.0 amendment. The design adds no privilege, mount, device or
store change; the only new host requirement is `flock`; `init` writes into the target only the one verified
commit on its own branch, through its own worktree.

## Project Structure

### Documentation (this feature)

```text
specs/061-init-generates-target-file/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── wrapper-init-cli.md
│   ├── init-session.md
│   ├── init-checks.md
│   └── init-prompt.md
├── checklists/
└── tasks.md             # /speckit-tasks
```

### Source Code (repository root)

```text
scripts/
├── autonomous                 # `init` command (steps 1-15), exit codes 86-89, usage line
├── container-entrypoint.sh    # `init-session` for dev and release shapes (no lock, no cookie)
├── target_init.py             # NEW stdlib: snapshot | scope | feedback | commit | report
└── container-smoke.sh         # `init` step (real agent, SC-001)
lib/autonomous/
├── init/cli.ex                # NEW: main/0 — env inputs, guard, runtime, prepare/session, halt code
├── init/prepare.ex            # NEW: fetch_base, remote file, leftovers, worktree add, prepare.json
├── init/session.ex            # NEW: build_init → ConversationSite → PhaseSession; session.json
├── init/runtime.ex            # NEW: supervisor (PubSub, ConversationRegistry/Sup, SessionSup)
├── phase_request.ex           # build_init/1
├── worktree.ex                # fetch_base/2 (strict; shares bounded_fetch/3)
├── config.ex                  # model_for(:init) / cost_estimate(:init) defaults (maps unchanged)
├── conversation_identity.ex   # :init kind
└── report.ex                  # format_reason/1 for init reasons
lib/mix/tasks/autonomous.init.ex   # NEW: dev entry (app.config only) → Init.Cli.main/0
priv/prompts/init.md, init_schema.md, init_retry.md   # NEW
test/fixtures/init_target/     # NEW: mise.toml, .github/workflows/ci.yml (libpq-dev)
test/autonomous/init/*, target_init_py_test, container_init_cli_test, init_schema_parity_test,
    init_no_inference_guard_test   # NEW; plus the extended tests listed in Technical Context
.specify/memory/constitution.md   # 14.0.0
docs/runbook.md, docs/container.md, docs/enforcement.md, CLAUDE.md
```

**Structure Decision**: Existing layout. The session side lives in a new `Autonomous.Init` namespace that
reuses the session stack unchanged; the host side follows the 052-060 pattern (wrapper steps calling stdlib
Python helpers, tested through `StubDocker` and `*_py_test`). Checks 2 and 3 call the start's own scripts
rather than new code.

## Complexity Tracking

No unjustified violation (Principle III and Persistence are amended, not deviated from). Choices worth naming:

| Choice | Why Needed | Simpler Alternative Rejected Because |
|--------|------------|-------------------------------------|
| Session in a container, checks on the host (two container runs at most) | Check 3 must be the start's host-side image build; the session must be the container's recorded session | One container run cannot build the target image (no engine socket) nor run `target_file.py` in a release image; a host-run CLI bypasses the recorder, masking and deadlines |
| Init VM without the application (`Init.Runtime`) | SC-007 by construction; no contention on the instance's Mnesia directory; no instance lock needed | A boot flag in `Autonomous.Application` changes every command's boot path (FR-020 risk) |
| Host `flock` for the whole command | The instance lock lives only while a container runs; the image build happens between runs | Entrypoint lock leaves the build window open to a second `init` |
| New exit codes 86-89 | Each has a different operator fix (existing file, leftover, network/base, read the failure) | Reusing 2 or 1 would print a misleading next step |
| Git control-file snapshot + forced `GIT_CONFIG_*` on host git | The repo's `.git` is writable from the session container; host `git status`/`commit` would otherwise run a session-planted fsmonitor or hook outside the container | Running checks and commit in a container cannot reuse the start's host-side build; flags alone miss filter drivers and other config-driven commands, so the snapshot refuses any control-file change first |
| Schema embedded in the prompt + parity test | The worktree and the release image carry no schema; FR-007 makes prompt + schema the whole contract | Pointing the agent at docs it cannot reach, or letting it guess keys, makes the retry the common path |
