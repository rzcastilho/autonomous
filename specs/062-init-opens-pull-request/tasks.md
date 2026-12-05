---

description: "Task list for feature 062 — init opens a pull request"
---

# Tasks: Init opens a pull request

**Input**: Design documents from `specs/062-init-opens-pull-request/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R11), data-model.md, contracts/ (wrapper-init-cli, init-preflight, init-publish, init-pr-body), quickstart.md

**Tests**: Requested — plan.md Technical Context names every new and extended test file; quickstart.md runs them. Test tasks come before the implementation they cover inside each story.

**Organization**: Grouped by user story (spec.md US1–US4) so each story is a testable increment.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: can run in parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1–US4 from spec.md
- Run every Elixir command through mise: `mise exec -- mix test …` (`warnings_as_errors` is on)
- Spec 061 is the base: `Autonomous.Init.{Prepare,Cli,Session}`, `scripts/target_init.py`, `scripts/autonomous` `init)`, `test/autonomous/container_init_cli_test.exs` already exist

## Path Conventions

OTP app at repository root: `lib/autonomous/`, `priv/prompts/`, `scripts/`, `test/autonomous/`, `test/support/`, `.specify/memory/`, `docs/`.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: governance and test scaffolding every story leans on

- [X] T001 Amend `.specify/memory/constitution.md` to 15.0.0 (MAJOR) per research.md R10: Principle III limit (3) lets operator-invoked `init` push only `autonomous-init` (never force) and open one pull request from the orchestrator's publishing step, body = fixed text plus the agent's masked closing message, the agent's session never holding the publishing credential, and drops "(publishing it as a pull request is a later slice)"; limit (1) lets `init` read the proposed file from its own worktree to validate, build and describe it in the body. Update the version line, Sync Impact Report and amendment date (2026-11-26). **Lands first, before T003**, so no implement/analyze pass reads 14.0.0 against this design
- [X] T002 [P] Extend `test/support/stub_docker.ex`: record the third `init-session` run argv (`-e AUTONOMOUS_INIT_ATTEMPT=publish`, same overlays as attempts 1/2) and let a test script its exit code (0, 91, 130) and a callback that writes `publish.json` into the state dir; let the attempt-1 stub also return exit 90 and 92. Existing stub behaviour for every other command stays unchanged

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: primitives, reasons and wrapper plumbing used by more than one story

**⚠️ CRITICAL**: no user story work starts before this phase is complete

- [X] T003 [P] In `lib/autonomous/worktree.ex` add `push_new/3` (`git -C <repo> push <remote> refs/heads/<branch>:refs/heads/<branch>` with `PublishAuth.resolve_push_mode/2` + `network_invocation/4`, plus `-c core.hooksPath=/dev/null -c core.fsmonitor=false`; never `--force*` or `-u`; no retry; research.md R5) and `remote_branch?/3` (bounded `git ls-remote --exit-code --heads <remote> refs/heads/<branch>` through the same invocation as `bounded_fetch`: `PublishAuth.resolve_push_mode/2` + `network_invocation/4` with `PublishAuth.publish_env/0`, so SSH-agent and HTTPS-token remotes authenticate; exit 0 ⇒ `true`, exit 2 ⇒ `false`, other ⇒ `{:error, tail}`; research.md R3). `push/2` stays byte-identical
- [X] T004 [P] Extend `test/autonomous/worktree_test.exs` (temp repo + local bare remote): `push_new/3` creates a new remote branch; a remote `autonomous-init` with diverging history rejects the push and leaves the remote ref untouched; the recorded argv never contains `--force`, `--force-with-lease` or `-u`; `remote_branch?/3` present / absent / unreachable remote, and an HTTPS remote whose mode needs a token gets the same `network_invocation` env (credential rewrite) as `fetch_base`; existing `push/2` tests unchanged and green
- [X] T005 [P] In `lib/autonomous/report.ex` add `format_reason/1` clauses for `{:init_publish_credential, problems}`, `{:init_pr_open, urls}`, `{:init_lookup_failed, remote, :pull_request | :remote_branch, tail}` and `{:init_leftover, :remote_branch, %{ref, remote, repo, base}}` (data-model.md "Refusal reasons"; the map carries the `<repo>`, `<remote>`, `<base>` the line names), with the exact lines of contracts/init-preflight.md "Rendered lines" (each ends with the next action; `init_publish_credential` reuses the existing `{:publish_credential_missing, kind, cause}` text per problem). `{:publish_failed, …}` keeps its existing wording
- [X] T006 [P] Extend `test/autonomous/report_test.exs`: each new reason renders its contract line with real identifiers (remote, URL, repo path, base) and a next action; the existing `:publish_failed` and `:init_leftover` (`:branch`, `:worktree`) renderings are unchanged
- [X] T007 [P] In `lib/autonomous/init/session.ex` write `closing` into `attempt-<n>.session.json`: `PhaseResult.final_text` of the attempt's last session masked with `CredentialMask.mask(_, CredentialMask.pairs())`, `null` when no text (data-model.md `SessionRecord.closing`; additive, `version` stays 1). Extend `test/autonomous/init/session_test.exs`: closing stored masked (seeded token value absent), `null` when the session produced no text, readers still accept 061 records without the key
- [X] T008 [P] In `priv/prompts/init.md` replace the "Closing message" section per contracts/init-pr-body.md "Prompt change": one `## <key>` heading per declared section with keys exactly `image.manager` (one line per manager starting with its `name`), `image.apt`, `image.capabilities`, `image.setup`, `volume`, `registry`, `run`; repository files and lines that justify each entry; no heading for an undeclared section; no `## version`. Extend `test/autonomous/init/request_test.exs` to assert the headings are in the attempt-1 prompt. `init_schema.md` untouched (`init_schema_parity_test` stays green)
- [X] T009 [P] In `scripts/container-entrypoint.sh` accept `AUTONOMOUS_INIT_ATTEMPT` ∈ {`1`, `2`, `publish`} (anything else still exits 2; pre-VM steps unchanged). Extend `test/autonomous/container_init_session_step_test.exs`: `publish` accepted, other values still 2
- [X] T010 In `scripts/autonomous` `init)` (after T002): pass attempt-1 exits 90 and 92 through like 86/87/88, and on any of 86, 87, 88, 90, 92 remove this run's state directory before exiting with that code; `init.lock` and `<state_root>/init/<segment>/` stay (contracts/wrapper-init-cli.md step 10, contracts/init-preflight.md "Wrapper side"). Extend `test/autonomous/container_init_cli_test.exs`: 90 and 92 pass through; the run's state dir is gone after 86/87/88/90/92 and kept after 89; every other command's argv unchanged

**Checkpoint**: push/lookup primitives, reasons, closing capture, prompt, entrypoint and refusal plumbing exist — stories can start

---

## Phase 3: User Story 1 — A proven file arrives as a reviewable pull request (Priority: P1) 🎯 MVP

**Goal**: after the 061 commit, `init` builds the body, runs the publish container (push, pull request), removes the worktree, and prints the URL.

**Independent Test**: scripted session + bare remote + `gh` seam: a pull request exists whose only changed file is `.autonomous.toml`, body has a rationale for the declared manager and names the proof tag, URL printed, worktree gone, checkout/base unchanged, exit 0.

### Tests for User Story 1 ⚠️ write first, expect failure

- [X] T011 [P] [US1] Extend `test/autonomous/target_init_py_test.exs` for `target_init.py body`: sections in the fixed order of data-model.md `PullRequestBody` (Managers, System packages, Capabilities, Setup steps, Volumes, Registries, Run defaults); undeclared section omitted and its closing text dropped; declared section with absent or empty heading ⇒ `no rationale given`; two declared managers with a line for only one ⇒ the agent's line kept and `- <other>: no rationale given` appended (contracts/init-pr-body.md per-manager rule; `- `/`* ` markers and backticks stripped before matching; a name that is only a prefix of another word does not match); file with only `version = 1` ⇒ the one-line "declares no image or run settings" text; registries table with `name`, `ecosystem`, `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` and never a token value; `Proof` carries the tag, no build output; `When it takes effect` outro; heading match exact on trimmed text; `pr-body.md` written 0600 atomic; unreadable input ⇒ exit 2
- [X] T012 [P] [US1] Extend `test/autonomous/target_init_py_test.exs` for the size rule (contracts/init-pr-body.md "Rules", research.md R8): body > 60,000 bytes UTF-8 cuts the longest section at a line boundary (repeat), ends it with `(cut at <n> lines; full text in <conversation path>)` and adds `Some sections were cut to fit the pull request size limit.` after the intro; and for `report --outcome published --url <url> [--worktree-kept "<git output>"]` writing `result.json` fields `outcome`, `pr_url`, `pushed`, `worktree_removed` per data-model.md `InitResult` (`outcome: "published"` replaces `"committed"`)
- [X] T013 [P] [US1] Create `test/autonomous/init/publish_test.exs` (temp repo, local bare remote, `gh` seam, state dir with `prepare.json` + `pr-body.md`): success pushes `autonomous-init` to the bare remote with exactly one commit touching only `.autonomous.toml`, calls `gh pr create --head autonomous-init --base <base>` with the contract title and the masked body, writes `publish.json` with `status: "published"`, `pushed: true`, `url` (data-model.md `PublishRecord`), exits 0; body rewritten masked (seeded token value absent) before `gh`; operator checkout HEAD, index and base ref byte-identical; no `Init.Runtime`/`jido_claude` started (FR-015)
- [X] T014 [P] [US1] Create `test/autonomous/init/cli_test.exs`: `Init.Cli.run(%{attempt: :publish})` dispatches to `Init.Publish.run/1` and starts no session runtime; exit 0 on published
- [X] T015 [US1] Extend `test/autonomous/container_init_cli_test.exs` (StubDocker, after T010): success path runs step 15a `target_init.py body --state <dir> --tag <tag>` then the publish container argv of contracts/init-publish.md, then hardened `git -C <repo> worktree remove <worktree>`, then `report --outcome published`; prints `pushed`, `pull request <url>`, `worktree removed … (branch autonomous-init kept: it is the pull request's head)`, conversations, proof, cost, `next` lines in contract order; worktree removal failure ⇒ `worktree kept …` line, still exit 0, outcome `published`, `worktree_removed: false`; no publish run when the attempt ends 89; `body` exit 2 ⇒ `report --outcome publish_failed --reason body`, exit 91, reason printed, commit kept, no publish container, and the `next` lines are `git -C <repo> push <remote> autonomous-init` plus `cd <repo> && gh pr create --head autonomous-init --base <base> --fill` (never `--body-file`, since `pr-body.md` does not exist)

### Implementation for User Story 1

- [X] T016 [US1] In `scripts/target_init.py` add the `body` subcommand per contracts/init-pr-body.md: read `prepare.json`, the committed `.autonomous.toml` via `tomllib` from the worktree, the `closing` of the last `attempt-<n>.session.json` and its conversation paths; assemble the Markdown (fixed intro, declared sections only with exact-heading closing text or `no rationale given`, the per-manager `- <name>: no rationale given` lines for uncovered managers, registries table, `Proof` with `--tag`, outro), apply the 60,000-byte cut rule, write `pr-body.md` 0600 atomically under the hardened git env. Never infer or improve rationale (FR-005; `init_no_inference_guard_test` stays green). Covers T011, T012
- [X] T017 [US1] In `scripts/target_init.py` extend `report` with `--outcome published|publish_failed`, `--url`, `--worktree-kept`, `--reason` and the `pr_url`, `pushed`, `worktree_removed` fields of data-model.md `InitResult`; `published` and `publish_failed` replace `committed` as the end of a run whose checks passed; `failed` unchanged (same file as T016, sequential)
- [X] T018 [US1] Create `lib/autonomous/init/publish.ex` `Autonomous.Init.Publish.run/1` per contracts/init-publish.md steps 1–6 for the success path: read `prepare.json` and `pr-body.md`, mask the body with `CredentialMask.mask(_, CredentialMask.pairs())` and atomically rewrite it (0600), `Worktree.push_new/3`, `PullRequest.open/2` with `head: "autonomous-init"`, `base: Config.pr_base/0`, title `chore: add .autonomous.toml (scripts/autonomous init)` and the body, write `publish.json` (`PublishRecord.status` = `published`, `branch`, `remote`, `base`, `pushed`, `url`, `failure: null`), `System.halt(0)`. The failure branches are T027. Test seam: `:gh` option / `:init_gh` app env `(args, opts) -> {output, exit}`, passed to pull-request creation through a new `PullRequest.open/3` in `lib/autonomous/pull_request.ex` (`:gh` runner option, default `System.cmd("gh", …)`; `open/2` calls `open/3` with `[]` and stays byte-identical, contracts/init-publish.md step 4). Extend `test/autonomous/pull_request_test.exs`: the runner receives the same args `build_args/1` produces, `{:ok, url}` / `{:error, {:gh_failed, code, out}}` mapping, and `open/2` argv unchanged
- [X] T019 [US1] In `lib/autonomous/init/cli.ex` dispatch `%{attempt: :publish}` to `Init.Publish.run/1` without starting `Init.Runtime` or `jido_claude`; parse `AUTONOMOUS_INIT_ATTEMPT=publish`; update the `@moduledoc` of `lib/mix/tasks/autonomous.init.ex` (doc only)
- [X] T020 [US1] In `scripts/autonomous` `init)` add step 15a (`target_init.py body --state <dir> --tag <tag>`, non-zero ⇒ `report --outcome publish_failed --reason body`, the failure block with the push line and the `gh pr create … --fill` line, no publish container, exit 91; contracts/init-publish.md), step 16 (publish container with the same overlays as steps 10/12), step 17 (hardened `git -C <repo> worktree remove <worktree>` on container exit 0), and step 18 (`report --outcome published` replacing `--outcome committed`); success output lines per contracts/init-publish.md; update the usage line and the header comment (exit codes 90–92, contracts/wrapper-init-cli.md). Every other command's code path and output byte-identical (FR-018)

**Checkpoint**: US1 independently testable — a proven file becomes an open pull request

---

## Phase 4: User Story 2 — A missing publishing credential refuses `init` before any session cost (Priority: P1)

**Goal**: attempt-1 container runs the feature-run credential assessment first; missing push or PR credential ⇒ exit 90, nothing created.

**Independent Test**: `:publish_facts` with no push credential, then with no PR credential: each exits 90 naming what is missing; no worktree, branch, `prepare.json`, session, image, conversation file; wrapper removed the state dir.

### Tests for User Story 2 ⚠️ write first, expect failure

- [X] T021 [P] [US2] Extend `test/autonomous/init/prepare_test.exs` (step 0, `:publish_facts` seam): no push credential ⇒ `{:init_publish_credential, [problem]}` naming push and the cause; push ok + no PR credential ⇒ naming the PR credential; both present ⇒ step 0 passes; step 0 runs before the fetch (an unreachable remote with missing credential still yields 90, not 88); on refusal no worktree, branch, `prepare.json` or conversation file exists
- [X] T022 [P] [US2] Extend `test/autonomous/init/cli_test.exs`: a step-0 refusal exits 90 with the rendered `Report.format_reason/1` lines (one per problem, then `init needs both credentials to open its pull request; nothing was started`)

### Implementation for User Story 2

- [X] T023 [US2] In `lib/autonomous/init/prepare.ex` add step 0: `PublishAuth.preflight(repo, remote)`; problems ⇒ `{:error, {:init_publish_credential, problems}}` before the 061 fetch; steps 1–8 keep their order and text (contracts/init-preflight.md)
- [X] T024 [US2] In `lib/autonomous/init/cli.ex` map `{:init_publish_credential, _}` to exit 90 and print it through `Report.format_reason/1` (same file as T019, sequential); extend `test/autonomous/container_init_cli_test.exs` with the end-to-end StubDocker case: exit 90 ⇒ no second attempt and no publish run (pass-through and state-dir removal are already T010's)

**Checkpoint**: US1 and US2 work independently

---

## Phase 5: User Story 3 — A failed publish keeps the work and says how to finish by hand (Priority: P1)

**Goal**: a rejected push or failed PR creation exits 91, keeps branch and worktree, prints the existing `PublishOutcome` text and working hand-publish commands.

**Independent Test**: remote with diverging `autonomous-init` ⇒ `push_failed`; `gh` exit 1 after a good push ⇒ `pr_failed`; both keep branch/worktree, commit unchanged, no `--force` anywhere, printed commands run as printed.

### Tests for User Story 3 ⚠️ write first, expect failure

- [X] T025 [P] [US3] Extend `test/autonomous/init/publish_test.exs`: diverging remote branch ⇒ `{:publish_failed, :push_failed, …}`, `publish.json` `status: "push_failed"`, `pushed: false`, no `gh` call, exit 91; `gh` exit 1 after a good push ⇒ `status: "pr_failed"`, `pushed: true`, exit 91; missing/unreadable `prepare.json` or `pr-body.md` ⇒ exit 91 with `push_failed`; no retry (one push argv, one `gh` call); output printed with `PublishOutcome.describe/1` and already masked; committed file and commit unchanged
- [X] T026 [US3] Extend `test/autonomous/container_init_cli_test.exs`: publish container exit 91 ⇒ `report --outcome publish_failed`, exit 91, lines `committed`, `publish failed; branch autonomous-init and worktree <worktree> kept, the commit is unchanged`, conversations, proof, cost, then `next` lines: `git -C <repo> push <remote> autonomous-init` only when `publish.json.pushed` is false, always `cd <repo> && gh pr create --head autonomous-init --base <base> --title '…' --body-file <dir>/pr-body.md`; exit 130/143 or SIGINT/SIGTERM during step 16 ⇒ `--reason interrupted`, exit 91; other container exit ⇒ `--reason publish_container`, exit 91; worktree not removed on any 91

### Implementation for User Story 3

- [X] T027 [US3] In `lib/autonomous/init/publish.ex` add the failure branches (same file as T018): push failure ⇒ `{:publish_failed, :push_failed, %{branch, remote, output}}`; `PullRequest.open/2` failure ⇒ `{:publish_failed, :pr_failed, %{branch, base, exit, output}}`; missing inputs ⇒ `push_failed`; write `publish.json` (`PublishRecord.status` `push_failed | pr_failed`, `pushed`, `failure` = `PublishOutcome.describe/1` text, masked); print `autonomous: ` + that text to stderr; `System.halt(91)`. Never force, never retry (FR-011)
- [X] T028 [US3] In `scripts/autonomous` `init)` add the exit-91 handling of contracts/init-publish.md "Wrapper after the publish container": the failure output block, the two `next` lines gated on `publish.json` (push line printed unless `publish.json` exists with `pushed: true`; `--body-file` only when `pr-body.md` exists, else `--fill`), interrupt handling after step 14 (stop child, `report --outcome publish_failed --reason interrupted`, exit 91), `--reason publish_container` for other exits; `proof` and `conversations` printed on every outcome after check 3 passed (FR-014). Same file as T020, sequential

**Checkpoint**: US1–US3 work independently

---

## Phase 6: User Story 4 — Running `init` again reports the open pull request (Priority: P2)

**Goal**: pre-session lookups: an open pull request from `autonomous-init` ⇒ 92; remote branch with no open PR ⇒ 87; failed lookup ⇒ 88; nothing created or changed.

**Independent Test**: `gh` seam returning one PR ⇒ 92 with the URL, refs unchanged, no session; remote branch present and no PR ⇒ 87 naming `<remote>/autonomous-init` and the delete command; `gh` exit 1 or unreachable remote ⇒ 88.

### Tests for User Story 4 ⚠️ write first, expect failure

- [X] T029 [P] [US4] Extend `test/autonomous/init/prepare_test.exs` (steps 3 and 4, bare remote with and without `autonomous-init`, `:gh` seam): one open PR ⇒ `{:init_pr_open, [url]}` (several ⇒ one line per URL), no refs, worktree or branch touched; open PR takes precedence over a present remote branch (FR-020); remote branch present, no open PR ⇒ `{:init_leftover, :remote_branch, %{ref: "<remote>/autonomous-init", remote, repo, base}}`; `gh` non-zero or bad JSON ⇒ `{:init_lookup_failed, remote, :pull_request, tail}`; `ls-remote` failure other than exit 2 ⇒ `{:init_lookup_failed, remote, :remote_branch, tail}`; step order 0, 1, 2, 3, 4, then the 061 local-branch and worktree checks; stale local remote-tracking ref alone does not trigger 87 (research.md R3)
- [X] T030 [P] [US4] Extend `test/autonomous/init/cli_test.exs` and `test/autonomous/container_init_cli_test.exs`: 92 prints `pull request <url> from autonomous-init is still open; review or close it, then run init again`; 87 (remote) prints the `gh pr create` and `push <remote> --delete autonomous-init` commands; 88 (lookup) names the remote and the failure; state dir removed for 87/88/92, no session, no publish run

### Implementation for User Story 4

- [X] T031 [US4] In `lib/autonomous/init/prepare.ex` add step 3 (`gh pr list --head autonomous-init --state open --json url,number --limit 10`, `cd: repo`, `PullRequest.gh_env/1`, `timeout -k 2 <Config.refresh_base_timeout_ms/0 in s>`, `:gh` option / `:init_gh` app env seam) and step 4 (`Worktree.remote_branch?/3`), placed after the 061 file-on-base check and before the local-branch check (contracts/init-preflight.md); results map to `{:init_pr_open, urls}`, `{:init_leftover, :remote_branch, %{ref, remote, repo, base}}`, `{:init_lookup_failed, …}`. A failed lookup refuses; it never assumes none (FR-013)
- [X] T032 [US4] In `lib/autonomous/init/cli.ex` map `{:init_pr_open, _}` ⇒ exit 92, `{:init_lookup_failed, …}` ⇒ 88, `{:init_leftover, :remote_branch, _}` ⇒ 87, each through `Report.format_reason/1` (same file as T019/T024, sequential)

**Checkpoint**: all four stories work independently

---

## Phase 7: Polish & Cross-Cutting Concerns

- [X] T033 [P] Update `docs/runbook.md` (init section: pull request, exits 90–92, hand-publish commands, re-run behaviour, closed-unmerged cleanup), `docs/container.md` (init steps 15a–18, third container run, state dir removal on refusals) and `docs/enforcement.md` (Principle III 15.0.0, credential never reaches a session)
- [X] T034 [P] Update `CLAUDE.md`: extend the "Init generates the target file (feature 061)" section with feature 062 (publish step, exits 90–92, `Init.Publish`, `Worktree.push_new/3`/`remote_branch?/3`, constitution 15.0.0, schema stays v11) and fix "the pull request being a later slice" wording
- [X] T035 [P] Add `init-pr` to `scripts/container-smoke.sh` per quickstart.md "Hand smoke": skips when `AUTONOMOUS_INIT_PR_SMOKE_REPO` is unset; run 1 exits 0 with a pull request whose only file is `.autonomous.toml`, body has `Managers` and `Proof`; run 2 exits 92 naming the same URL; close PR unmerged and delete the local branch, run 3 exits 87 naming `origin/autonomous-init`; clean up remote branch and target images. Add it to the usage line
- [X] T036 Run `mise exec -- mix test` (full suite) and confirm unchanged guards stay green: `session_env_inheritance_test`, `init_no_inference_guard_test`, `init_schema_parity_test`, plus `mise exec -- mix format --check-formatted`; every other command's `StubDocker` argv byte-identical (FR-018, SC-007)
- [X] T037 Validate quickstart.md: run its default-suite commands and walk the scenario table (US1-1..US4-4, FR-013, FR-015, SC-001..SC-007); fix gaps found. The hand smoke (T035) is by hand and not part of the suite

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (1)**: T001 first; T002 parallel to it
- **Foundational (2)**: after T001. T003–T009 parallel (different files; T004/T006/T007/T008/T009 carry their own tests). T010 needs T002
- **US1 (3)**: after Phase 2. Tests T011–T014 parallel, T015 after T010. T016 → T017 (same file); T018 needs T003, T005; T019 needs T018; T020 needs T016, T017, T019
- **US2 (4)**: after Phase 2; independent of US1 except sharing `cli.ex` (T024 after T019) and `scripts/autonomous` test file (T024 after T015)
- **US3 (5)**: after US1 (extends `publish.ex` T027 after T018, `scripts/autonomous` T028 after T020)
- **US4 (6)**: after Phase 2; T032 after T024 (same file)
- **Polish (7)**: after the stories wanted

### Within Each Story

Tests first and failing, then helpers/scripts, then Elixir, then wrapper wiring.

### Parallel Opportunities

- Phase 2: T003, T005, T007, T008, T009 touch distinct files; each pairs with its test task
- US1 tests T011–T014 in parallel
- US2 and US4 prepare-step work (T021–T023, T029–T031) can proceed together once `prepare.ex` edits are sequenced; keep CLI mapping tasks T024 → T032 sequential
- Polish T033–T035 in parallel

### Parallel Example: Foundational

```bash
Task: "T003 Worktree.push_new/3 + remote_branch?/3 in lib/autonomous/worktree.ex"
Task: "T005 Report clauses in lib/autonomous/report.ex"
Task: "T007 closing in lib/autonomous/init/session.ex"
Task: "T008 closing headings in priv/prompts/init.md"
Task: "T009 entrypoint accepts publish in scripts/container-entrypoint.sh"
```

---

## Implementation Strategy

### MVP First (US1 + US2 + US3)

All three P1 stories ship together: publishing without the credential gate (US2) or the failure path (US3) leaves a costly dead end. Order: Phase 1 → Phase 2 → US1 → US2 → US3, validating each checkpoint. US4 (P2) follows and can ship separately.

### Incremental Delivery

1. Constitution 15.0.0, primitives, reasons, closing capture, prompt, entrypoint, refusal plumbing
2. US1 → proven file becomes a pull request
3. US2 → refuse before spending
4. US3 → failure keeps the work
5. US4 → re-run points at the open pull request
6. Docs, smoke, full suite

---

## Notes

- Constrained fields are defined in `data-model.md`: `SessionRecord.closing` (T007), `PublishRecord.status|pushed|url|failure` (T013, T018, T027), `InitResult.outcome|pr_url|pushed|worktree_removed` (T012, T017), `PullRequestBody` section order and 60,000-byte limit (T011, T012, T016). Tasks cite them; they do not restate unchanged rules
- An interrupt after the host commit exits 91 (not 89), reason `interrupted` (spec.md FR-019, data-model.md `InitResult.outcome`)
- Commit after each task or logical group
