# Implementation Plan: Host SSH Agent and gh Login for Publishing

**Branch**: `048-ssh-agent-git-auth` | **Date**: 2026-11-06 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/048-ssh-agent-git-auth/spec.md`

## Summary

Replace the mandatory `GH_TOKEN` publishing path with the operator's own host
credentials: the host SSH agent is forwarded (socket bind mount, no key material)
for `git push`, and the host gh config dir is mounted read-only for `gh pr create`.
Both are automatic when detected, disabled by `--no-ssh-agent`; `GH_TOKEN` stays as
a fallback (and wins for PRs). The container trusts only GitHub's pinned host keys
and never prompts. Publishing credentials reach **only** the orchestrator:
`config/runtime.exs` captures `SSH_AUTH_SOCK`, `GH_CONFIG_DIR`, `GH_TOKEN`,
`GITHUB_TOKEN` into app env and deletes them from the VM environment before
`erlexec` starts, so no session inherits them; the orchestrator passes them back
explicitly to its own `git`/`gh` calls. Start prints one credential report with
remedies (warning only); every feature-starting entry refuses at preflight when
push or PR creation has no usable credential. Research: [research.md](research.md).

## Technical Context

**Language/Version**: Elixir 1.20.2 / OTP 28.5.0.6 (mise); POSIX `sh` (entrypoint, wrapper); Dockerfile (Debian base)

**Primary Dependencies**: existing only — `openssh-client` (already in `base`), pinned `gh` 2.102.0, Docker Compose v2, `claude_agent_sdk`/`erlexec` (unchanged)

**Storage**: N/A — no Mnesia change (schema stays v9); captured values live in app env only

**Testing**: ExUnit (hermetic default suite); `scripts/container-smoke.sh publish-auth` (by hand)

**Target Platform**: Linux host + Docker (primary); macOS Docker Desktop via `/run/host-services/ssh-auth.sock`

**Project Type**: OTP application + container tooling (single project)

**Performance Goals**: preflight adds ≤ 3 local subprocesses (`ssh-add -l`, `gh auth token`, `git remote get-url`), no network, well under 1 s

**Constraints**: no private key in container/image (FR-002); no TOFU (FR-004); no prompts (FR-005); host gh files never written (FR-006); sessions never see the four variables (FR-011a); token-only operators see no outcome change (SC-004)

**Scale/Scope**: ~2 new Elixir modules-worth of logic (`PublishAuth`), edits to `Worktree`, `PullRequest`, `CredentialMask`, `Report`, `Autonomous` facade, `runtime.exs`; 2 compose overlays; wrapper flag; entrypoint step; Dockerfile ssh files; smoke subcommand; docs

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment |
|---|---|
| I. Pure core, isolated contracts | PASS — decisions (`assess/1`, `push_mode/1`, `command_env/3`) are pure; facts gathered at the `PublishAuth` boundary and passed in. Pure core modules untouched. |
| II. Fail loud at boundaries | PASS — missing credential refused at preflight (before spend), unusable socket refused at start, unknown host key refused by ssh. No retired setting (`GH_TOKEN` stays valid). |
| III. Container-bounded execution | PASS with PATCH clarification — new mounts are the host agent socket and a read-only gh dir on agent services only; never the engine sidecar, never the host engine socket, no added privilege. Sessions keep the one behaviour (full tools, `bypass_permissions`); removing credentials from their env is defence in depth, not containment. Constitution 7.3.0 → 7.3.1 adds that bullet (research R10). |
| IV. Cost transparency; drain, don't kill | PASS — refusal precedes any session or cost; nothing gates on spend. |
| V. Human-in-the-loop | N/A — no gate change. |
| VI. Idiomatic Elixir/OTP | PASS — tagged tuples, pattern-matched decision tables, `@spec` on public functions, no new processes (mask pairs cached via `:persistent_term` or app env, read-only). |
| VII. Operator surfaces tell the truth | PASS — refusal rendered by `Report.format_reason/1` using real identifiers (`GH_TOKEN`, `pr_remote`, `ssh-add`, `gh auth login`); start report uses real flag/variable names. No console view change required. |
| Tech stack | PASS — no new runtime dependency, no DB, no frontend build. |
| Quality | PASS — hermetic tests via injected facts; real `ssh`/`gh` only in smoke. |
| Feature 041 inheritance (FR-014 there) | Deliberate, named exception per spec FR-011a: four publishing variables are removed from the VM env; every other variable still inherited, `clear_env? == false` still asserted. |

Post-design re-check (after Phase 1): unchanged — all PASS; only the Principle III
PATCH clarification is required.

## Project Structure

### Documentation (this feature)

```text
specs/048-ssh-agent-git-auth/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── wrapper-and-compose.md
│   ├── entrypoint-step.md
│   └── orchestrator.md
├── checklists/requirements.md
└── tasks.md             # /speckit-tasks (not created here)
```

### Source Code (repository root)

```text
config/runtime.exs                     # boot capture + delete of the four variables (all envs)
lib/autonomous/publish_auth.ex         # NEW: facts/1, assess/1, push_mode/1, command_env/3, preflight/2, mask_pairs/0
lib/autonomous/worktree.ex             # fetch/push/remote_head run with command_env(:git, mode)
lib/autonomous/pull_request.ex         # gh pr create with command_env(:gh, _)
lib/autonomous/credential_mask.ex      # default pairs include PublishAuth.mask_pairs/0
lib/autonomous/report.ex               # format_reason({:publish_credential_missing, …})
lib/autonomous.ex                      # verify_target/1 + spec_run_opts/4 append publish problems
scripts/autonomous                     # --no-ssh-agent; socket + gh dir resolution; overlays
scripts/container-entrypoint.sh        # step 4 → publish_credentials (report, FR-009 die); no global git config
scripts/container-smoke.sh             # publish-auth subcommand; secrets/conversation updated to prove absence
scripts/ssh/github_known_hosts         # NEW: pinned GitHub host keys
scripts/ssh/50-autonomous.conf         # NEW: StrictHostKeyChecking yes for github.com, BatchMode yes
Dockerfile                             # base stage: COPY the two ssh files
compose.ssh-agent.yaml                 # NEW overlay (dev/console/release)
compose.gh-login.yaml                  # NEW overlay (dev/console/release, :ro)
.env.example, docs/container.md, docs/runbook.md, docs/enforcement.md, QUICKSTART.md, README.md, CLAUDE.md
.specify/memory/constitution.md        # 7.3.1 PATCH, Principle III bullet

test/autonomous/publish_auth_test.exs               # NEW: assess/push_mode/command_env tables
test/autonomous/publish_env_capture_test.exs        # NEW: runtime capture removes vars, keeps values
test/autonomous/publish_auth_compose_guard_test.exs # NEW: overlays never name engine, gh :ro, no key mounts
test/autonomous/session_env_inheritance_test.exs    # + none of the four names in launch env
test/autonomous/credential_mask_test.exs            # + mask from captured publish env
test/autonomous/report_test.exs                     # + renderer strings
test/autonomous/pull_request_test.exs, worktree tests # + env/args passed (pure builders)
```

**Structure Decision**: Single OTP project. All new runtime logic sits in one
boundary module (`PublishAuth`) with pure decision functions; container changes
follow the existing overlay pattern (`compose.claude-login.yaml`,
`compose.engine.yaml`) and entrypoint step pattern (`trust_workspaces`,
`agent_root`, `container_engine`).

## Implementation Notes

- Capture must sit at top level of `runtime.exs`, outside the `:test` gate, so the
  test VM also boots without the four variables (hermetic and proves the guard).
- `Worktree` private `git/2` gets an optional `{args, env}`; only `fetch`,
  `remote_head` and `push` use it. Other git calls are local and unchanged.
- `PublishAuth.facts/1` is injectable (`:publish_facts` option or app env seam) so
  facade tests can drive refusals without real `ssh-add`/`gh`.
- Feature 040 smoke step that echoed `$GH_TOKEN` in a session flips to asserting an
  empty value (spec Assumptions).
- `volumes.py` reserved list already contains `GH_TOKEN`; add `SSH_AUTH_SOCK`,
  `GH_CONFIG_DIR`, `GITHUB_TOKEN` so a declared volume cannot override them.

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|---|---|---|
| Side effect (`System.delete_env/1`) in `config/runtime.exs` | Only point that runs before `:erlexec` spawns its port program, the parent of every session | Session-env `nil` overrides cannot unset inherited vars (SDK only deletes from its own map); deleting in `Application.start/2` is after `erlexec` starts; a CLI wrapper leaves values in the VM env for any future session site |
| Exception to feature 041 "sessions inherit untouched" | Spec FR-011a requires publishing credentials absent from sessions | Leaving them inherited contradicts the clarified requirement |
