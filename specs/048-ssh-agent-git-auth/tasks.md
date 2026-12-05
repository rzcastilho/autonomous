---

description: "Task list for feature 048 — Host SSH Agent and gh Login for Publishing"
---

# Tasks: Host SSH Agent and gh Login for Publishing

**Input**: Design documents from `/specs/048-ssh-agent-git-auth/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/ (wrapper-and-compose, entrypoint-step, orchestrator), quickstart.md

**Tests**: Included. The plan names hermetic ExUnit files, a suite guard (FR-011a, compose guard) and a smoke subcommand (FR-014). Write each test first and see it fail.

**Organization**: Grouped by user story. Run Elixir through `mise exec -- mix …` (`warnings_as_errors` is on). Prefix git/gh with `rtk`.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1–US4 from spec.md

---

## Phase 1: Setup

**Purpose**: Static artifacts every story reads.

- [X] T001 [P] Create `scripts/ssh/github_known_hosts` with GitHub's three published host keys (ed25519, ecdsa-sha2-nistp256, rsa) for `github.com`; re-verify each against GitHub's published fingerprints page (expected ed25519 `SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU`, ecdsa `SHA256:p2QAMXNIC1TJYWeIOttrVc98/R1BUFWu3/LiyKgUfQM`, rsa `SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s`). Never use `ssh-keyscan`.
- [X] T002 [P] Create `scripts/ssh/50-autonomous.conf` per research R3 (`Host github.com`: `StrictHostKeyChecking yes`, `GlobalKnownHostsFile /etc/ssh/github_known_hosts`, `UserKnownHostsFile /dev/null`, `UpdateHostKeys no`; `Host *`: `BatchMode yes`)

---

## Phase 2: Foundational (blocking)

**Purpose**: Boot capture and the `PublishAuth` core used by every story.

**⚠️ CRITICAL**: No story starts until this phase is done.

- [X] T003 [P] Write failing test `test/autonomous/publish_env_capture_test.exs`: after boot, `System.get_env/1` is nil for `SSH_AUTH_SOCK`, `GH_CONFIG_DIR`, `GH_TOKEN`, `GITHUB_TOKEN`; values stay in `Application.get_env(:autonomous, :publish_env)`; empty string normalises to nil (use a subprocess/`Config.Reader` evaluation of `config/runtime.exs` with injected env)
- [X] T004 [P] Write failing tests `test/autonomous/publish_auth_test.exs`: `assess/1` table (all six causes in data-model, both credentials evaluated, all problems returned, `{:keys, n>=1}` usable), `push_mode/1` table (research R5), `command_env/3` argv/env for `:git/:ssh`, `:git/:https_token`, `:gh` (data-model CommandEnv)
- [X] T005 Add boot capture at top level of `config/runtime.exs` (outside the `config_env() != :test` gate): read the four variables, `System.delete_env/1` each, `config :autonomous, :publish_env, map` per contracts/orchestrator.md
- [X] T006 Create `lib/autonomous/publish_auth.ex` with `@spec`'d `publish_env/0`, pure `assess/1`, `push_mode/1`, `command_env/3` (T003/T004 now pass); stub `facts/1`, `preflight/2`, `mask_pairs/0` to be completed in US2/US3
- [X] T007 [P] Extend `test/autonomous/session_env_inheritance_test.exs`: keep `clear_env? == false`, add assertion that none of the four names appear in any session launch env (phase, chunk, remediation, describe) — FR-011a suite guard
- [X] T008 [P] Add `SSH_AUTH_SOCK`, `GH_CONFIG_DIR`, `GITHUB_TOKEN` to the reserved-variable list in `scripts/volumes.py` (`GH_TOKEN` already there); update its test if one asserts the list

**Checkpoint**: Capture works, decisions are pure and tested, sessions provably carry none of the four variables.

---

## Phase 3: User Story 1 — Push with my own SSH identity (P1) 🎯 MVP

**Goal**: Pushes go over SSH through the forwarded host agent; no key material, no HTTPS rewrite, pinned host keys, never prompts.

**Independent Test**: Host agent with push key, no `GH_TOKEN`: inside the container `git push` of a throwaway branch works, no private key file exists, `git config --global --get-regexp url` is empty.

### Tests for User Story 1

- [X] T009 [P] [US1] Write failing test `test/autonomous/publish_auth_compose_guard_test.exs`: `compose.ssh-agent.yaml` names only `dev`/`console`/`release`, never `engine`; mounts only the agent socket; no `~/.ssh`/`id_*` path; `compose.yaml` `x-instance` environment sets neither `SSH_AUTH_SOCK` nor `GH_CONFIG_DIR`
- [X] T010 [P] [US1] Add failing tests in `test/autonomous/worktree_test.exs` for the pure arg/env builder used by `fetch`, `remote_head`, `push`: `:ssh` mode → no `-c` args, env has `SSH_AUTH_SOCK`, `GIT_SSH_COMMAND`, `GIT_TERMINAL_PROMPT=0`

### Implementation for User Story 1

- [X] T011 [P] [US1] Create `compose.ssh-agent.yaml` (dev/console/release: bind `${AUTONOMOUS_SSH_AGENT_SOCK}:/run/autonomous/ssh-agent.sock`, env `SSH_AUTH_SOCK=/run/autonomous/ssh-agent.sock`) per contracts/wrapper-and-compose.md
- [X] T012 [P] [US1] Edit `Dockerfile` `base` stage: `COPY` `scripts/ssh/github_known_hosts` to `/etc/ssh/github_known_hosts` and `scripts/ssh/50-autonomous.conf` to `/etc/ssh/ssh_config.d/50-autonomous.conf`
- [X] T013 [US1] Edit `scripts/autonomous`: add `--no-ssh-agent` (accepted by `shell|console|release` only, other commands → `unknown option`, exit 2); per start resolve socket (Docker Desktop → `/run/host-services/ssh-auth.sock`, else `$SSH_AUTH_SOCK` when `[ -S ]`), export `AUTONOMOUS_SSH_AGENT_SOCK`, add `-f compose.ssh-agent.yaml`; not found → one `note:` on stderr, never an error; export `AUTONOMOUS_SSH_AGENT=0` when disabled; never cache
- [X] T014 [US1] Edit `lib/autonomous/worktree.ex`: private `git/2` accepts optional `{extra_args, env}`; `fetch`, `remote_head`, `push` compute `PublishAuth.push_mode/1` and run with `PublishAuth.command_env(publish_env, :git, mode)` (args after `-C repo`, env to `System.cmd/3`); other git calls unchanged
- [X] T015 [US1] Edit `scripts/container-entrypoint.sh`: remove the global `url.https://github.com/.pushInsteadOf` rule, `gh auth setup-git` and every `~/.gitconfig` write from step 4 (full report step lands in US3)

**Checkpoint**: US1 independently works (quickstart step 4 push half, step 8 revocation once US3 lands).

---

## Phase 4: User Story 2 — Open PRs with my host gh login (P1)

**Goal**: `gh pr create` uses the read-only mounted host login; token still wins; host files never written; login token masked.

**Independent Test**: Host gh logged in (file-based), no `GH_TOKEN`: `gh auth status` inside the container reports logged in; PR gets created; host `hosts.yml` mtime unchanged.

### Tests for User Story 2

- [X] T016 [P] [US2] Extend `test/autonomous/publish_auth_compose_guard_test.exs`: `compose.gh-login.yaml` never names `engine`, gh mount ends `:ro`, mounts only `/run/autonomous/gh`
- [X] T017 [P] [US2] Add failing tests in `test/autonomous/pull_request_test.exs`: `gh` runs with env `GH_CONFIG_DIR` (when set), `GH_TOKEN` (when set, so token wins), `GH_PROMPT_DISABLED=1`, `GH_NO_UPDATE_NOTIFIER=1`, `GH_SPINNER_DISABLED=1`
- [X] T018 [P] [US2] Extend `test/autonomous/credential_mask_test.exs`: default pairs include captured `GH_TOKEN`/`GITHUB_TOKEN` (no longer in `System.get_env/1`) and a `GH_CONFIG_DIR` pair for the host login token; values under 8 chars still unmasked (existing rule)

### Implementation for User Story 2

- [X] T019 [P] [US2] Create `compose.gh-login.yaml` (dev/console/release: `${AUTONOMOUS_GH_CONFIG_DIR}:/run/autonomous/gh:ro`, env `GH_CONFIG_DIR=/run/autonomous/gh`)
- [X] T020 [US2] Edit `scripts/autonomous`: unless `--no-ssh-agent`, resolve gh dir (`${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}` holding `hosts.yml`), export `AUTONOMOUS_GH_CONFIG_DIR`, add `-f compose.gh-login.yaml`; missing → one `note:` line, no overlay, no error
- [X] T021 [US2] Edit `lib/autonomous/pull_request.ex`: `open/2` passes `PublishAuth.command_env(publish_env, :gh, _)` env to `System.cmd("gh", …)`
- [X] T022 [US2] Implement `PublishAuth.mask_pairs/0` (cached read-once `gh auth token --hostname github.com` under `GH_CONFIG_DIR` name + captured token pairs) and wire it into `CredentialMask.pairs/1` default in `lib/autonomous/credential_mask.ex`

**Checkpoint**: US1 + US2 publish end to end with zero tokens (SC-001, SC-005).

---

## Phase 5: User Story 3 — Clear start-time diagnosis and refusal (P2)

**Goal**: One credential report at container start (warn only); every feature-starting entry refuses before any work when push or PR has no credential.

**Independent Test**: Start four ways (all present, no agent, agent with zero keys, no login and no token): report names each gap and remedy; `run`, `run_spec`, `resume`, `continue_run` are refused with zero store writes.

### Tests for User Story 3

- [X] T023 [P] [US3] Add failing tests in `test/autonomous/publish_auth_test.exs` for `facts/1` using injected command/socket seams (`ssh-add -l` exit 0/1/2, `gh auth token` exit and `hosts.yml` keyring detection, token presence, `git remote get-url` scheme)
- [X] T024 [P] [US3] Add failing tests in `test/autonomous/report_test.exs`: `Report.format_reason/1` strings for all six `{:publish_credential_missing, :push | :pr, cause}` terms (contracts/orchestrator.md table; the term stays a 3-tuple, text names `pr_remote`)
- [X] T025 [P] [US3] Add failing facade tests (inject `:publish_facts` seam) in `test/autonomous/autonomous_test.exs` (or the existing facade test file): `run/1`, `resume/2`, `run_spec/2` return `{:error, {:preflight, problems}}` including publish problems appended after pack problems; `continue_run/1` leaves a parked run `:parked` and byte-identical; no run record, worktree or cost entry created; test-mode seams skip the check

### Implementation for User Story 3

- [X] T026 [US3] Implement `PublishAuth.facts/1` and `preflight/2` in `lib/autonomous/publish_auth.ex` (local only: socket stat, `ssh-add -l` exit code, `gh auth token`, captured token, `git remote get-url <pr_remote>`; injectable via `:publish_facts` option/app env)
- [X] T027 [P] [US3] Add `Report.format_reason/1` clauses in `lib/autonomous/report.ex` per contracts/orchestrator.md
- [X] T028 [US3] Edit `lib/autonomous.ex`: call `PublishAuth.preflight/2` after `TargetPack.verify/2` in `verify_target(false)` and `spec_run_opts/4`, append problems to the `{:preflight, problems}` list before any store write
- [X] T029 [US3] Edit `scripts/container-entrypoint.sh`: replace step 4 with `publish_credentials` step — probes per contracts/entrypoint-step.md, exactly one `autonomous: publishing: ssh-agent=… keys=… github-host-key=pinned gh-login=… GH_TOKEN=…` line, warning lines from the contract table, `die` only when the socket exists and `ssh-add -l` exits 2 (names owner uid/mode); `ssh-agent=disabled` when `AUTONOMOUS_SSH_AGENT=0`; leave the four variables in place for the VM
- [X] T030 [US3] Add `publish-auth` subcommand to `scripts/container-smoke.sh` (FR-014): socket forwarded and `ssh-add -l` works; no private key file (`find` + `grep -rl 'PRIVATE KEY'`); `ssh-keygen -lf /etc/ssh/github_known_hosts` matches the pinned fingerprints; bogus known-host makes `ssh -T git@github.com` fail without prompting; empty `git config --global --get-regexp url`; `touch /run/autonomous/gh/x` fails; host `hosts.yml` mtime unchanged; `engine` service has no `/run/autonomous` mounts
- [X] T031 [US3] Update `scripts/container-smoke.sh` `secrets` and `conversation` steps: the session now proves `$GH_TOKEN` is empty (absence) instead of masked presence

**Checkpoint**: Misconfiguration is reported at start and refused before cost (SC-003).

---

## Phase 6: User Story 4 — Existing token setups keep working (P3)

**Goal**: `GH_TOKEN`-only operators see no outcome change; token plus agent pushes over SSH with token PR.

**Independent Test**: `GH_TOKEN` set, `--no-ssh-agent`: push over HTTPS with token, PR with token.

### Tests for User Story 4

- [X] T032 [P] [US4] Add tests in `test/autonomous/worktree_test.exs`: `:https_token` mode args include `-c url.https://github.com/.pushInsteadOf=git@github.com:`, `-c credential.helper=`, `-c credential.https://github.com.helper=!gh auth git-credential`, env `GH_TOKEN` from `gh_token` or `github_token`; `:ssh` + token keeps SSH push
- [X] T033 [P] [US4] Add `publish_auth_test.exs` cases: token-only (no agent, no login) → `assess/1` `:ok`, `push_mode/1` `:https_token`; https remote + token → `:https_token`; https remote, no token → `:https_remote_no_token`

### Implementation for User Story 4

- [X] T034 [US4] Verify `:https_token` branch of `PublishAuth.command_env/3` and `Worktree` wiring (T006, T014) satisfy T032/T033; fix any gap in `lib/autonomous/publish_auth.ex`
- [X] T035 [US4] Confirm entrypoint report for token-only start prints `no SSH agent; pushes fall back to HTTPS with GH_TOKEN` and no failing warning (`scripts/container-entrypoint.sh`)

**Checkpoint**: All four stories work independently.

---

## Phase 7: Polish & Cross-Cutting

- [X] T036 [P] Update `.env.example`: `GH_TOKEN` becomes optional fallback, describe SSH agent + host gh login as primary
- [X] T037 [P] Update `docs/container.md`, `docs/runbook.md`, `docs/enforcement.md` (overlays, `--no-ssh-agent`, report line, refusal, keyring-only case, session isolation, residual exposure)
- [X] T038 [P] Update `QUICKSTART.md`, `README.md` publishing setup to SSH-agent + host-login primary path (FR-013)
- [X] T039 [P] Add "Publishing credentials (feature 048)" section to `CLAUDE.md`; update the 041 inheritance note with the named exception
- [X] T040 Edit `.specify/memory/constitution.md` 7.3.0 → 7.3.1 PATCH: Principle III bullet (agent socket and read-only gh login mounted to agent services only, never engine sidecar, never key material; session launch envs carry no publishing credential) plus Sync Impact Report (research R10)
- [X] T041 Run `mise exec -- mix test` (full suite, no warnings) and fix regressions
- [X] T042 Run `quickstart.md` steps 1–8 against a sandbox target; record results in the PR description

---

## Dependencies & Execution Order

### Phase Dependencies

- Phase 1 (Setup): none
- Phase 2 (Foundational): after Phase 1 for T001/T002 only where Dockerfile uses them (T012); T003–T008 need no Phase 1
- Phases 3–6: after Phase 2
- Phase 7: after desired stories

### User Story Dependencies

- **US1 (P1)**: after Phase 2. Owns `scripts/autonomous` socket logic and `Worktree` wiring.
- **US2 (P1)**: after Phase 2. Shares `scripts/autonomous` with US1 (T013 → T020 sequential, same file).
- **US3 (P2)**: after Phase 2. `facts/1` (T026) needs US2's login probe shape only through the data model; independent. T029 same file as T015 (sequential).
- **US4 (P3)**: after Phase 2; verifies code from T006/T014 and T029.

### Within Each Story

- Failing tests first, then implementation, then checkpoint.
- Same-file tasks never marked [P]: `scripts/autonomous` (T013, T020), `scripts/container-entrypoint.sh` (T015, T029, T035), `lib/autonomous/publish_auth.ex` (T006, T022, T026, T034), `scripts/container-smoke.sh` (T030, T031), `test/autonomous/publish_auth_test.exs` (T004, T023, T033), `test/autonomous/worktree_test.exs` (T010, T032), `test/autonomous/publish_auth_compose_guard_test.exs` (T009, T016).

## Parallel Examples

```text
# Phase 2 tests together:
T003 publish_env_capture_test.exs | T004 publish_auth_test.exs | T007 session_env_inheritance_test.exs | T008 volumes.py

# US1 together:
T009 compose guard test | T010 worktree test | T011 compose.ssh-agent.yaml | T012 Dockerfile

# US2 together:
T016 guard test | T017 pull_request_test | T018 credential_mask_test | T019 compose.gh-login.yaml

# Polish docs together:
T036 .env.example | T037 docs/* | T038 QUICKSTART/README | T039 CLAUDE.md
```

## Implementation Strategy

### MVP (US1)

1. Phase 1 → Phase 2 → Phase 3.
2. Validate: push over SSH from the container with an empty `.env` token, no key on disk.
3. Note: without US2 a token is still needed for PRs; US1 + US2 together meet the request (SC-001).

### Incremental

Setup + Foundational → US1 → US2 (token-free publishing) → US3 (diagnosis, refusal) → US4 (regression proof) → Polish.

## Notes

- Capture in `runtime.exs` must stay outside the `:test` gate so the test VM also boots without the four variables.
- No store change (schema stays v9); no change to `Pipeline`, `Release`, or `{:publish_failed, kind, detail}`.
- Commit after each task or logical group.
