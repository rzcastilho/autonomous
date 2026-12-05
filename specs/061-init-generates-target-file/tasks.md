---

description: "Task list for feature 061 — init generates the target file"
---

# Tasks: Init generates the target file

**Input**: Design documents from `specs/061-init-generates-target-file/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/ (wrapper-init-cli, init-session, init-checks, init-prompt), quickstart.md

**Tests**: Requested — plan.md Technical Context names every new and extended test file; quickstart.md §1 runs them. Test tasks come before the implementation they cover inside each story.

**Organization**: Tasks are grouped by user story (spec.md US1–US6) so each story is a testable increment.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: can run in parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1–US6 from spec.md
- Run every Elixir command through mise: `mise exec -- mix test …` (`warnings_as_errors` is on)

## Path Conventions

OTP app at repository root: `lib/autonomous/`, `lib/mix/tasks/`, `priv/prompts/`, `config/`, `scripts/`, `test/autonomous/`, `test/support/`, `test/fixtures/`.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: governance and fixtures that every story leans on

- [X] T001 Amend `.specify/memory/constitution.md` to 14.0.0 (MAJOR) with the five changes of research.md R13: Principle III limit (1) lets `init` read the proposed `.autonomous.toml` and its manager `files` from its own dedicated worktree only to validate and build it; limit (2) names `init` as the one command that runs a session for a target without the file; limit (3) says `init` proposes the file as one commit on a dedicated branch, the pull request being a later slice; limit (8) accepts that `init`'s proof build hands declared registry tokens to agent-written, unreviewed build steps, with one printed line per variable; the Persistence conversation-file clause says an `init` session's conversation file has no Mnesia record and its printed path is the receipt (owner-only, under the transcript root). Update the version line, the Sync Impact Report and the amendment date (2026-11-25). **Lands first, before T004**, so no implement/analyze pass reads 13.0.0 against this design
- [X] T002 [P] Create fixture `test/fixtures/init_target/` with `mise.toml` (one pinned tool, e.g. `python = "3.12.7"`) and `.github/workflows/ci.yml` whose job runs `sudo apt-get install -y libpq-dev` (research.md R15; used by the smoke T061 and by hermetic CLI tests)
- [X] T003 [P] Extend `test/support/stub_docker.ex` so a test can script the `init-session` one-off container: record the full `docker compose … run --rm --no-deps -T -e AUTONOMOUS_INIT_STATE=… -e AUTONOMOUS_INIT_ATTEMPT=<n> <service> init-session` argv, and per attempt run a callback that writes a given `.autonomous.toml` (or other paths) into the worktree named by `prepare.json`, writes `attempt-<n>.session.json`, and returns a chosen exit code (0, 86, 87, 88, 89). Existing stub behaviour for every other command stays unchanged

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: session-stack and git primitives every story uses

**⚠️ CRITICAL**: no user story work starts before this phase is complete

- [X] T004 [P] In `lib/autonomous/config.ex` add `@default_init_model "opus"` and `@default_init_cost_estimate 0.60`; `model_for(:init)` returns `models()[:init]` when configured, else the default; `cost_estimate(:init)` returns the configured `cost_estimates[:init]`, else the default. Do **not** add `init` to `@default_models`, `@default_cost_estimates` or `config/config.exs`, so `Config.models()` and every recorded run setting stay unchanged; leave `RunDefaults` `@phases` and `Pipeline.phases/0` unchanged (research.md R12; data-model.md "Changed existing entities")
- [X] T005 [P] Extend `test/autonomous/config_test.exs`: `Config.model_for(:init)` returns `"opus"` by default and follows `config :autonomous, models: %{…, init: "sonnet"}`; `Config.cost_estimate(:init)` returns `0.60` by default and follows a configured value; `Config.models()` with default config has no `:init` key; `Cost.for_phase(:init, %PhaseResult{cost_usd: nil})` returns `{0.60, :estimate}`. Extend `test/autonomous/run_defaults_test.exs` (or `live_config_test.exs`): `RunDefaults.app_env/2` and a LiveConfig model edit produce a models map without `:init` (FR-020)
- [X] T006 [P] Add `:init` to `@kinds` in `lib/autonomous/conversation_identity.ex` so an identity `%{run_id: "init", feature_id: <stamp>, phase: :init, ordinal: n, kind: :init, transcript_root: "<state_root>/transcripts/<segment>/init"}` with `repo_id: nil` is valid (data-model.md "Changed existing entities"); extend `test/autonomous/conversation_identity_test.exs` for the `:init` kind and its file path under `conversations/init/<stamp>/`
- [X] T007 Add strict `Worktree.fetch_base/2` in `lib/autonomous/worktree.ex` returning `{:ok, "<remote>/<base>", sha} | {:error, {:fetch_failed, remote, output}} | {:error, {:base_missing, remote_ref}}`, sharing the existing `bounded_fetch/3` (`timeout -k 2 … git fetch`, `PublishAuth` mode/env, `Config.refresh_base_timeout_ms/0`); `refresh_base/2` stays byte-identical (research.md R6)
- [X] T008 Extend `test/autonomous/worktree_test.exs` (temp repo + local bare remote): `fetch_base/2` ok returns the fetched sha; unreachable remote ⇒ `{:fetch_failed, …}`; missing base branch ⇒ `{:base_missing, …}`; existing `refresh_base/2` tests unchanged and green
- [X] T009 [P] Create `lib/autonomous/init/runtime.ex`: a plain `Supervisor` starting exactly `Phoenix.PubSub` (`Autonomous.PubSub`), `Autonomous.ConversationRegistry`, `Autonomous.ConversationSup`, `Autonomous.SessionSup` — child specs copied from `Autonomous.Application`, no store, no endpoint, no Workers (research.md R2)
- [X] T010 [P] Add `PhaseRequest.build_init/1` in `lib/autonomous/phase_request.ex` per contracts/init-prompt.md: `model: Config.model_for(:init)`, shared `permissions/0` and `session_metadata/1`, no `:session_id`, no `max_turns`, prompt for attempt 1 = `Prompts.load("init") <> "\n\n---\n" <> Prompts.load("init_schema") <> headless_rule()`; no agent-root or container-engine note. Attempt-2 handling is added in T041. Create empty placeholder files `priv/prompts/init.md` and `priv/prompts/init_schema.md` so the loader compiles (content in T020/T021)
- [X] T011 Create `test/autonomous/init/request_test.exs`: `build_init(cwd: …, attempt: 1)` uses the `:init` model, equals the shared permission set and metadata of a phase request, carries no `session_id`/`max_turns`, and its prompt is exactly the concatenation above

**Checkpoint**: route, identity, strict fetch, runtime and request builder exist — stories can start

---

## Phase 3: User Story 1 — One command produces a proven first file (Priority: P1) 🎯 MVP

**Goal**: `scripts/autonomous init --target <repo>` on a target without the file runs one recorded session in `<state_root>/worktrees/<segment>/init` on branch `autonomous-init`, the three checks pass, and exactly `.autonomous.toml` is committed; the command prints branch, worktree, conversation path and cost.

**Independent Test**: `container_init_cli_test` happy path with a stubbed session writing a valid file: exit 0, one commit on `autonomous-init` adding only `.autonomous.toml`, operator checkout and base unchanged, success output of contracts/wrapper-init-cli.md. Real-agent proof is the smoke T061 (SC-001).

### Tests for User Story 1

- [X] T012 [P] [US1] Create `test/autonomous/init/prepare_test.exs` (temp repo + local bare remote) for the success path: `Init.Prepare.run/1` forks `autonomous-init` from the fetched sha (not the local base), adds the worktree at `<state_root>/worktrees/<segment>/init`, writes `prepare.json` with every field of data-model.md `PrepareRecord` (`version`, `repo`, `segment`, `remote`, `base`, `base_ref`, `fork`, `branch`, `worktree`), mode `0600`; the operator checkout, its current branch and the local base ref are unchanged (FR-003a, FR-015)
- [X] T013 [P] [US1] Create `test/autonomous/init/session_test.exs` with `FakeSdk`: `Init.Session.run/2` builds the request through `build_init/1`, opens a conversation with the `:init` identity, folds via `PhaseSession.reduce/2`, and writes `attempt-1.session.json` matching data-model.md `SessionRecord` (`status` ∈ `ok|failed`, `conversations`, `capture`, `cost_usd`, `cost_source` = `actual` when FakeSdk reports spend and `estimate` (0.60) when it does not, `model`)
- [X] T014 [P] [US1] Create `test/autonomous/target_init_py_test.exs` (temp git worktrees) for `scripts/target_init.py`: `snapshot` writes `attempt-1.gitdir.json` per data-model.md `GitdirSnapshot` (`config`, `hooks/*`, `info/attributes`, `worktrees/init/config.worktree` as `absent`); `scope` exits 0 with no output when only `.autonomous.toml` is new/modified and the snapshot matches; `commit` runs `git add -f`, commits with `--no-verify` and the fixed identity/message, and leaves `HEAD` with exactly `A\t.autonomous.toml` (also when the file is git-ignored); `report --outcome committed` writes `result.json` per data-model.md `InitResult` (incl. `cost_source`) and prints the success lines with `(reported)` or `(estimate)`; no subcommand ⇒ exit 2
- [X] T063 [P] [US1] Extend `test/autonomous/target_image_py_test.exs` (US1-AS3): `target_image.py` plan/tag computed for a worktree and for a checkout that hold byte-identical `.autonomous.toml` and manager `files`, on the same base image ID, give the same tag; a different base image ID gives a different tag
- [X] T015 [P] [US1] Create `test/autonomous/container_init_cli_test.exs` happy path with `StubDocker` (T003): argv order of contracts/wrapper-init-cli.md steps 1–15, compose project `autonomous-<segment>`, `run --rm --no-deps -T`, env `AUTONOMOUS_INIT_STATE`/`AUTONOMOUS_INIT_ATTEMPT=1`, service chosen by `identity_image`; state dir `<state_root>/init/<segment>/<stamp>/` is `0700`; `target_init.py snapshot` runs before the container; checks 2 and 3 invoke `target_file.py check --repo <worktree> --print-capabilities`, `target_file.py registries --repo <worktree>` and `target_image.py ensure --repo <worktree> --segment <segment> --base <base image> --state-root <state_root>`, plus `target_image.py engine` only when the file declares `docker = true`; every child of steps 11-14 sees `GIT_CONFIG_COUNT=2` with `core.fsmonitor=false` and `core.hooksPath=/dev/null`; a file with one `[[registry]]` prints the `hands $AUTONOMOUS_REGISTRY_TOKEN_<NAME>` line; check 2's capabilities line and differs-warning are not shown on a pass; stdout matches the success block line for line; exit 0
- [X] T016 [P] [US1] Extend the entrypoint step tests (`test/autonomous/container_trust_step_test.exs` or a new `test/autonomous/container_init_session_step_test.exs`): `dev:init-session` and `release:init-session` are accepted, run the pre-VM steps in order (`target_path_strip`, `account_identity`, identity, `publish_credentials`, `seed_cli_config`, `trust_workspaces`, `agent_root`, `container_engine` "not requested"), take no instance lock, write no `instance.json`, create no cookie, start no display; missing/invalid `AUTONOMOUS_INIT_STATE` or `AUTONOMOUS_INIT_ATTEMPT` ⇒ exit 2

### Implementation for User Story 1

- [X] T017 [US1] Create `lib/autonomous/init/prepare.ex` success path per contracts/init-session.md: `Worktree.fetch_base/2` with `Config.pr_base/0`/`Config.pr_remote/0`, then `git worktree add -b autonomous-init <path> <fork sha>` (no scaffold assertion), then atomic write (temp + rename, `0600`) of `prepare.json` with data-model.md `PrepareRecord` fields; errors `{:init_worktree_add, output}` and `{:init_state_write, reason}`. Refusal steps 2–4 are added in T031. Only git ref/object queries touch the target (FR-005)
- [X] T018 [US1] Create `lib/autonomous/init/session.ex` per contracts/init-session.md steps 1–5: `build_init/1` → `ConversationSite.open/2` → `Jido.Harness.run_request(:claude, request, [])` → `ConversationSite.reduce/2` around `PhaseSession.reduce/2` with `Config.phase_timeout/0`; one restart on `{:session_died, …}` via the `SessionRetry.once/2` rule as its own conversation; status `ok` ⇔ `PhaseResult` ok, no `outstanding_work?/1`, empty `stranded_background/1`; cost via `Cost.for_phase(:init, result)` (reported spend, else the `:init` estimate — Principle IV), summed per attempt with `cost_source`; atomic `attempt-<n>.session.json` with data-model.md `SessionRecord` fields (`status`, `reason` from `Report.format_reason/1`, `conversations`, `capture`, `cost_usd`, `cost_source`, `model`); print `autonomous: attempt <n>  session <ok|failed: reason>  (conversation <path>)` on stderr
- [X] T019 [US1] Create `lib/autonomous/init/cli.ex` `main/0`: read and validate `AUTONOMOUS_INIT_STATE` (absolute, existing dir whose parent is `<state_root>/init/<segment>` for the derived segment; `<stamp>` = its basename) and `AUTONOMOUS_INIT_ATTEMPT` (`1`|`2`, else halt 2), `ContainerGuard.check!/0`, `Application.ensure_all_started(:jido_claude)`, start `Init.Runtime`, attempt 1 = `Init.Prepare.run/1` then `Init.Session.run/2`, map outcome to `System.halt/1` (0 ok, 89 session failed or prepare 89 reasons); never start `:autonomous`, the store or the endpoint; all human lines on stderr with `autonomous: ` prefix
- [X] T020 [P] [US1] Write `priv/prompts/init.md` with the seven required statements of contracts/init-prompt.md (task and no-commit/no-branch-switch/no-push rule; what to read; state only what the repository states and take exact versions from repository files; prefer manager `files` over `setup`; omit a key without evidence, `version = 1` alone is valid; never write a credential, registries without token; closing message with one `## <section>` per table written plus `version`, naming the justifying files)
- [X] T021 [P] [US1] Write `priv/prompts/init_schema.md`: every key `scripts/target_file.py` accepts, grouped by table (`version`; `[image]` `apt`, `setup`; `[[image.manager]]` `name`, `install`, `run`, `files`, `path`, `env`; `[image.capabilities]` `web`, `desktop`, `android`, `docker`; `[[volume]]`; `[[registry]]` `name`, `ecosystem`, `url`, `scope`; `[run]` `plan_stack`, `models.<phase>`, `analyze.*`, `clarify.*`, `limits.*`) with type, rule and one example each; routed phases listed exactly as `RUN_PHASES` (no `init`)
- [X] T022 [US1] Create `lib/mix/tasks/autonomous.init.ex` (`@requirements ["app.config"]`, like `lib/mix/tasks/autonomous.instance.ex`) calling `Autonomous.Init.Cli.main/0`
- [X] T023 [US1] Add `init-session` to `scripts/container-entrypoint.sh` for both shapes per contracts/init-session.md: same pre-VM steps in existing order, skip instance lock / `instance.json` / cookie / display, release identity-lookup secret placeholder also applies; then dev `vm_exec mix autonomous.init`, release `exec "$RELEASE_BIN" eval 'Autonomous.Init.Cli.main()'`
- [X] T024 [US1] Create `scripts/target_init.py` (python >= 3.11 stdlib, `prepare.json` read from `--state <dir>`, no other target file read except through `git` and the git control files of research.md R16) with subcommands `snapshot --repo --state --attempt` (data-model.md `GitdirSnapshot`), `scope` (gitdir comparison first with no git call; then porcelain v1 `-z --untracked-files=all`; any path other than `.autonomous.toml` is stray; exit 0 clean / 1 stray / 2 usage or git failure — full stray classes in T035), `commit` (contracts/init-checks.md: `add -f`, `commit --no-verify`, fixed identity and message, post-commit `show --name-status` must be exactly `A\t.autonomous.toml`, else exit 1), `report --outcome committed|failed [--reason …] [--check <k>]` (atomic `result.json` `0600` with data-model.md `InitResult` fields `version`, `outcome` ∈ `committed|failed`, `reason`, `branch`, `worktree`, `commit`, `failed_check`, `attempts`, `conversations`, `cost_usd`/`cost_source` from the `SessionRecord` files; prints the closing lines incl. `cost … (reported)` or `(estimate)`)
- [X] T025 [US1] Add the `init` command to `scripts/autonomous` steps 1–11 and 14–15 of contracts/wrapper-init-cli.md: option parser accepts only `--target`, `--with-login`, `--no-ssh-agent` for `init` (others `unknown option`, 2); Compose v2 (3); `resolve_target` (4); `python3` >= 3.11 and `flock` checks (2, naming the tool); `identity_image` + `lookup_identity` (5/1); host `flock -n 8` on `<state_root>/init/<segment>/init.lock`; stamped state dir `0700`; SSH-agent/gh-login overlays as for `shell`; step 9a `target_init.py snapshot`; attempt-1 `docker compose -p autonomous-<segment> <files> run --rm --no-deps -T … init-session` (pass 86/87/88 through, other non-zero ⇒ 89); export the forced `GIT_CONFIG_*` for steps 11–14; checks 1–3 in order per contracts/init-checks.md output rules (check 2 output discarded on a pass, capabilities line kept; check 3 stderr shown; registry-token lines before `ensure`; `target_image.py engine` when `docker = true`) and the `check <k>  <name>  ok` lines; `target_init.py commit`; `target_init.py report`. Add the usage line and exit codes 86–89 to the header comment. Allow-list and overlay block change for `init` only (FR-020)
- [X] T026 [US1] Add `Report.format_reason/1` clauses in `lib/autonomous/report.ex` for `{:init_worktree_add, output}` and `{:init_state_write, reason}`, with the exact lines of the contracts/init-session.md rendered-lines table (FR-019); cover them in `test/autonomous/report_test.exs`

**Checkpoint**: happy path works end-to-end with a stubbed session; MVP deliverable

---

## Phase 4: User Story 2 — Refuse before any session when the file already exists (Priority: P1)

**Goal**: a file in the checkout (86, no docker call), a file on the fetched `<remote>/<base>` (86), an unfetchable remote or missing base (88), a leftover branch/worktree or a concurrent `init` (87) all refuse before any session, creating nothing.

**Independent Test**: file in checkout ⇒ 86 with zero `StubDocker` calls; file committed only on the bare remote's base ⇒ 86 naming `<remote>/<base>`; bad remote ⇒ 88; in each case no `autonomous-init` branch, no worktree, no image (SC-002).

### Tests for User Story 2

- [X] T027 [P] [US2] Extend `test/autonomous/init/prepare_test.exs` with refusals in order: fetch failure ⇒ `{:init_fetch_failed, remote, tail}`; missing remote base ⇒ `{:init_base_missing, "<remote>/<base>"}`; `.autonomous.toml` (file, symlink or directory entry) on `<remote>/<base>` only ⇒ `{:init_file_exists, "<remote>/<base>"}`; existing `refs/heads/autonomous-init` ⇒ `{:init_leftover, :branch, "autonomous-init"}`; existing worktree path or a `git worktree list` entry for it ⇒ `{:init_leftover, :worktree, path}`; after each, no branch, no worktree, no `prepare.json`, and the leftover is neither removed nor overwritten
- [X] T028 [P] [US2] Extend `test/autonomous/container_init_cli_test.exs` with refusals: `.autonomous.toml` (regular or dangling symlink) in the checkout ⇒ 86 with the exact contract text and no docker call; missing `flock` or `python3` < 3.11 ⇒ 2 naming the tool; no base image ⇒ 5 (unchanged text); lock busy (hold `init.lock` from the test) ⇒ 87 naming branch and worktree; stubbed container exit 86/87/88 passed through unchanged, no check or commit runs, no state beyond the stamp dir
- [X] T029 [P] [US2] Extend `test/autonomous/report_test.exs` for the five refusal reasons below, each equal to its line in the contracts/init-session.md rendered-lines table (where/what and the next action); extend T028 so the lock-busy 87 text ends with `wait for it to finish, then run init again`

### Implementation for User Story 2

- [X] T030 [US2] Add wrapper step 4 to `scripts/autonomous`: `[ -e "$repo/.autonomous.toml" ] || [ -L … ]` ⇒ exit 86 with the contract text, before `python3`/`flock`/`identity_image`/any docker call; add the busy-lock exit 87 text to step 7
- [X] T031 [US2] Add refusal steps to `lib/autonomous/init/prepare.ex` in contracts/init-session.md order before `git worktree add`: map `fetch_base` errors to `{:init_fetch_failed, …}` / `{:init_base_missing, …}`; `git cat-file -e <remote>/<base>:.autonomous.toml` ⇒ `{:init_file_exists, …}`; branch ref ⇒ `{:init_leftover, :branch, …}`; worktree path or `git worktree list --porcelain` entry ⇒ `{:init_leftover, :worktree, …}`
- [X] T032 [US2] Map prepare refusals to exit codes in `lib/autonomous/init/cli.ex` (88 fetch/base, 86 remote file, 87 leftover) and add the `Report.format_reason/1` clauses for `{:init_fetch_failed, …}`, `{:init_base_missing, …}`, `{:init_file_exists, …}`, `{:init_leftover, :branch, …}`, `{:init_leftover, :worktree, …}` in `lib/autonomous/report.ex` (FR-019)

**Checkpoint**: every pre-session refusal creates nothing

---

## Phase 5: User Story 3 — Deterministic checks gate the commit (Priority: P1)

**Goal**: checks run 1→2→3, stop at the first failure with the producer's own text, and nothing is committed unless all pass. (Before US4 lands, a first failure ends `init` with 89.)

**Independent Test**: stubbed session that also edits a source file ⇒ stray line shown, checks 2/3 not run, no commit; invalid file ⇒ validator text with closing line, no image build; build failure ⇒ 84 text; each saved to `attempt-1.check<k>.txt`.

### Tests for User Story 3

- [X] T064 [P] [US3] Extend `test/autonomous/target_init_py_test.exs` for host git hardening (FR-009a, research.md R16): a change to `<common>/config` (e.g. `core.fsmonitor` set to a script that writes a marker file), a new or changed file under `<common>/hooks/`, `<common>/info/attributes`, or a created `worktrees/init/config.worktree` ⇒ `scope` prints `gitdir <path>` lines and the closing line, exits 1, and the marker file does not exist (no git ran); with the forced `GIT_CONFIG_*` env and a `pre-commit` hook planted after the snapshot was refreshed, `commit` does not run the hook
- [X] T033 [P] [US3] Extend `test/autonomous/target_init_py_test.exs` for every stray class of data-model.md `StrayEntry`, in order gitdir, branch, commits, paths: modified, staged, deleted, created, untracked (`??`), rename/copy where either side is another path, a session commit (`commit <short sha> <subject>` per commit in `<fork>..HEAD`, oldest first), a branch switch and a detached `HEAD`; ignored paths are not stray; a missing `.autonomous.toml` alone is not a check 1 failure; the closing line `only .autonomous.toml may change; every other change is stray`
- [X] T034 [P] [US3] Extend `test/autonomous/container_init_cli_test.exs`: stray path ⇒ check 1 text shown and saved to `attempt-1.check1.txt`, no `target_file.py`/`target_image.py` call; validator failure ⇒ stderr verbatim incl. closing line in `attempt-1.check2.txt`, no `registries`/`ensure` call; manager `files` entry missing from the worktree ⇒ check 2 fails with the validator's `is not a regular file` text and no image build; unset registry token ⇒ 85 text as check 3 failure; build failure ⇒ 84 text in `attempt-1.check3.txt`; `docker = true` with a failing engine build ⇒ 84 as check 3 failure; no file written ⇒ validator's "not found" text; in every case no commit on `autonomous-init`

### Implementation for User Story 3

- [X] T035 [US3] Complete `scope` in `scripts/target_init.py` with the full data-model.md `StrayEntry` rules (gitdir comparison first by direct reads, stopping before any git call when it finds a change; `symbolic-ref -q HEAD` must be `refs/heads/autonomous-init`, `rev-list --reverse <fork>..HEAD` using `PrepareRecord.fork`, porcelain rename/copy both sides, ignored excluded) and the output order and closing line of contracts/init-checks.md
- [X] T036 [US3] In `scripts/autonomous`, capture each failing check's stderr/stdout verbatim to `attempt-<n>.check<k>.txt` (`0600`) while showing it on the terminal, stop at the first failure, and never call `target_init.py commit` unless all three passed (FR-008, FR-010, FR-011); until T043 a failure goes straight to `target_init.py report --outcome failed --check <k>` and exit 89

**Checkpoint**: no unverified commit is possible (SC-003)

---

## Phase 6: User Story 4 — One retry feeds the failure back to the agent (Priority: P2)

**Goal**: the first failing check's text becomes `attempt-1.feedback.txt`, a second session runs in the same worktree with it, checks rerun from 1; a second failure ⇒ 89, worktree kept, no third run; a failed session ⇒ 89 without spending the retry.

**Independent Test**: stubbed attempt 1 writes an unknown key, attempt 2 writes a valid file ⇒ feedback file holds the validator text, attempt-2 prompt embeds it, one commit (SC-005 mechanism); two failures at different checks ⇒ 89 with the second failure shown and exactly two container runs (SC-004).

### Tests for User Story 4

- [X] T037 [P] [US4] Extend `test/autonomous/target_init_py_test.exs` for `feedback --state <dir> --attempt 1 --check <k>`: writes `attempt-1.feedback.txt` atomically `0600` in the data-model.md `Feedback` format (`check <k> (<name>) failed:` then the check file verbatim), `<name>` from the fixed three
- [X] T038 [P] [US4] Extend `test/autonomous/init/request_test.exs`: `build_init(attempt: 2, fork: sha, feedback: text)` prompt = attempt-1 prompt `<> "\n\n---\n" <> init_retry` with `{{FORK}}` and `{{FEEDBACK}}` (fenced) substituted; these are the only differences between two attempt-2 prompts with different inputs; still no `session_id`
- [X] T039 [P] [US4] Extend `test/autonomous/init/session_test.exs`: attempt 2 reads `prepare.json` (no prepare rerun), runs a fresh session with the feedback, writes `attempt-2.session.json`; session death restarts once and records two conversations
- [X] T040 [P] [US4] Extend `test/autonomous/container_init_cli_test.exs`: unknown-key-then-valid flow (feedback file holds the validator text; attempt-2 container gets `AUTONOMOUS_INIT_ATTEMPT=2`; one commit adding only `.autonomous.toml`; `result.json` `attempts: 2`); fail-then-fail at different checks ⇒ 89, the second failure's text shown, failure block of the contract, worktree and branch kept, nothing committed, exactly two `init-session` runs; attempt-1 session failure (stub exit 89) ⇒ 89 with no checks and no attempt 2; interrupt (stub container exits 130, and separately SIGINT sent to the wrapper during a stubbed attempt) ⇒ 89, `result.json` `reason: interrupted`, no check, no commit, worktree kept, conversations recorded so far printed; attempt 2 runs `snapshot --attempt 2` before its container

### Implementation for User Story 4

- [X] T041 [US4] Write `priv/prompts/init_retry.md` per contracts/init-prompt.md (previous attempt failed the quoted check; branch must end at `{{FORK}}` with only `.autonomous.toml` changed; revert other paths, `git reset --mixed {{FORK}}` after a commit, switch back to `autonomous-init` after a branch change; fix the file; end with the per-section rationale; `{{FEEDBACK}}` in a fenced block) and add the attempt-2 branch to `PhaseRequest.build_init/1` in `lib/autonomous/phase_request.ex`
- [X] T042 [US4] Add the `feedback` subcommand to `scripts/target_init.py` and the attempt-2 path to `lib/autonomous/init/cli.ex` (read `prepare.json` via data-model.md `PrepareRecord.fork`/`worktree`, read `attempt-1.feedback.txt`, call `Init.Session.run/2` with it)
- [X] T043 [US4] In `scripts/autonomous`, replace the T036 first-failure exit with steps 12–13: `target_init.py feedback`, `snapshot --attempt 2`, attempt-2 container run, checks again from 1; second failure or failed session ⇒ `report --outcome failed --reason check_failed|session_failed [--check <k>]` and 89 with the contract's failure block; a failed attempt-1 session ⇒ 89 without checks or retry; never a third run (FR-012, FR-013); add the INT/TERM trap of contracts/wrapper-init-cli.md "Interrupt" (from step 8: stop the child, run no later step, `report --reason interrupted`, 89)

**Checkpoint**: one bounded retry per command

---

## Phase 7: User Story 5 — The agent decides; prompt and schema are its whole contract (Priority: P2)

**Goal**: guards prove the prompt carries the FR-006 instructions, the schema matches the validator, the `init` path contains no inference code, and `run.models.init` is refused on both sides.

**Independent Test**: the three guard tests and the parity extension are green and fail when their invariant breaks.

### Tests for User Story 5

- [X] T044 [P] [US5] Create `test/autonomous/init_schema_parity_test.exs`: every name in `target_file.py` `TOP_KEYS`, `IMAGE_KEYS`, `MANAGER_KEYS`, `REGISTRY_KEYS`, `RUN_KEYS`, `RUN_ANALYZE`, `RUN_CLARIFY`, `RUN_LIMITS`, `RUN_PHASES` and `capabilities.NAMES` appears in `priv/prompts/init_schema.md`; `init` is not among the listed routed phases (read the Python constants via `python3 -c`)
- [X] T045 [P] [US5] Create `test/autonomous/init_no_inference_guard_test.exs` (SC-006), mechanical rules: (a) `lib/autonomous/init/*.ex` calls no `File.read`/`File.stream!`/`File.ls`/`File.exists?`/`Path.wildcard` except `File.*` on a path built from the state-dir variable (`state_dir`/`Path.join(state_dir, …)`); (b) `scripts/target_init.py` contains no `os.walk`, `glob`, `os.listdir`, `os.scandir` or `pathlib` `iterdir`/`glob`/`rglob`, except one `os.listdir` of the `hooks` dir inside the gitdir-snapshot helper, and every `open(` takes a path from the `state_path(...)` helper or the gitdir-snapshot helper (asserted by AST walk with `python3 -c`); (c) target access otherwise is only `git` invocations; (d) `Autonomous.Init.*` never aliases or calls `Autonomous.Store`
- [X] T046 [P] [US5] Add a prompt-statement test in `test/autonomous/init/request_test.exs`: `priv/prompts/init.md` contains each FR-006 instruction (read sources list, state only what the repository states, exact versions from repository files, prefer manager files over setup, omit keys without evidence, no credentials, closing `## <section>` rationale per table)
- [X] T047 [P] [US5] Extend `test/autonomous/run_defaults_parity_test.exs`: `run.models.init` is refused by `target_file.py check` and by `RunDefaults.decode/1` with matching reasons (research.md R12)

### Implementation for User Story 5

- [X] T048 [US5] Fix whatever T044–T047 expose in `priv/prompts/init.md`, `priv/prompts/init_schema.md`, `lib/autonomous/init/*.ex` or `scripts/target_init.py` (no change to `RunDefaults`/`target_file.py` phases expected)

**Checkpoint**: FR-005/FR-006/FR-007 guarded

---

## Phase 8: User Story 6 — `init` leaves no run behind and its session is readable (Priority: P2)

**Goal**: no run record or feature ever; every attempt's conversation file (masked, owner-only) is printed at the end on success and failure.

**Independent Test**: after success and after a 89 failure, the printed conversation list names every attempt's file(s); in session tests no store module is started; coverage test sees the new site.

### Tests for User Story 6

- [X] T049 [P] [US6] Extend `test/autonomous/conversation_coverage_test.exs` so the `Jido.Harness.run_request` site in `lib/autonomous/init/session.ex` is recognised as wrapped by `ConversationSite`
- [X] T050 [P] [US6] Extend `test/autonomous/init/session_test.exs`: the conversation file lives under `<state_root>/transcripts/<segment>/init/…`, is mode `0600`, masks a credential emitted by `FakeSdk` (`CredentialMask`), and no `Autonomous.Store`/Mnesia process or table exists after `Init.Session.run/2` (FR-016, SC-007)
- [X] T051 [P] [US6] Extend `test/autonomous/container_init_cli_test.exs`: on success and on 89 the `conversations` block lists every path from every `attempt-<n>.session.json` in start order (two for a restarted session, attempt 2's included), and `result.json` `conversations` matches data-model.md `InitResult.conversations`

### Implementation for User Story 6

- [X] T052 [US6] Make `scripts/target_init.py report` read all `attempt-<n>.session.json` (data-model.md `SessionRecord.conversations`, `SessionRecord.cost_usd`) and print the conversation block and summed cost on both outcomes; make `scripts/autonomous` call `report` on every 89 path including a failed session (FR-017)
- [X] T053 [US6] Confirm `lib/autonomous/init/cli.ex` and `lib/autonomous/init/runtime.ex` start nothing from `Autonomous.Application`'s store/Workers/endpoint children; fix any gap T050 exposes

**Checkpoint**: SC-007 holds by construction and by test

---

## Phase 9: Polish & Cross-Cutting Concerns

- [X] T054 [P] Byte-identity check (FR-020, SC-008): run the existing CLI tests (`container_target_file_cli_test`, `container_target_image_cli_test`, `container_published_cli_test`, `container_remote_cli_test`, and other `container_*_cli_test.exs`) unchanged and green; fix any argv/output drift in `scripts/autonomous`
- [X] T055 [P] Document `init` in `docs/runbook.md` (operator flow, exit codes 86–89, reading conversations, cleanup commands of quickstart.md §4)
- [X] T056 [P] Document `init` in `docs/container.md` (command, `init-session` entrypoint, host `flock` requirement, base image choice, state dir layout)
- [X] T057 [P] Document the init session boundary in `docs/enforcement.md` (same permissions/container boundary, no publishing credential, writes only the one commit; constitution 14.0.0)
- [X] T058 [P] Add a "Init generates the target file (feature 061)" section to `CLAUDE.md` and update the 052 paragraph's "`init` ships in a later slice" wording
- [X] T059 Run `mise exec -- mix format` and `mise exec -- mix compile` (no warnings)
- [X] T060 Run the full suite `mise exec -- mix test` and the quickstart.md §1 focused command; all green
- [X] T061 Add the `init` step to `scripts/container-smoke.sh` per quickstart.md §3 (copy `test/fixtures/init_target/` into a temp repo with a bare remote, run `init`, assert exit 0, single-path commit over `<remote>/main`, manager `files = ["mise.toml"]` and `libpq-dev` in `apt`, no `[image.capabilities]`, `[[volume]]`, `[[registry]]` or `[run]` table (the fixture gives no evidence, US5-AS3), target image exists, a following `console` start on the same base image prints no `building` line (US1-AS3), checkout and `main` unchanged, no run record in the instance Mnesia dir, printed conversations exist `0600` with `##` sections, second `init` ⇒ 87); run it by hand for SC-001
- [X] T062 Walk quickstart.md §2 refusals by hand (86 without docker call, 88 without remote, no `autonomous-init` branch left)

---

## Dependencies & Execution Order

### Phase dependencies

- Setup (T001–T003): no dependency; T001 lands first, before any Foundational task (no implement/analyze pass may read 13.0.0 against this design)
- Foundational (T004–T011): after Setup; blocks every story
- US1 (Phase 3): after Foundational — MVP
- US2 (Phase 4): after US1's `prepare.ex`, `cli.ex` and wrapper `init` command exist (T017, T019, T025)
- US3 (Phase 5): after US1 (T024, T025)
- US4 (Phase 6): after US3 (replaces T036's first-failure exit)
- US5 (Phase 7): after US1 prompts (T020, T021); independent of US2–US4
- US6 (Phase 8): after US1; T051 extends US4's two-attempt flow, so run after US4
- Polish: after all stories

### Within each story

Tests first and failing, then implementation; `prepare.ex`/`session.ex` before `cli.ex`; Elixir side before wrapper steps that call it.

### Parallel opportunities

- Setup: T002, T003
- Foundational: T004/T005, T006, T009, T010 together; T007→T008 serial
- US1 tests T012–T016 and T063 together; US3 tests T033, T034, T064 together; prompts T020/T021 parallel with T017–T019
- US2 tests T027–T029 together
- US4 tests T037–T040 together
- US5 tests T044–T047 together; US5 can run beside US2–US4
- Docs T055–T058 together

---

## Parallel Example: User Story 1

```bash
# Tests together:
Task: "prepare_test.exs success path"            # T012
Task: "session_test.exs with FakeSdk"            # T013
Task: "target_init_py_test.exs scope/commit/report"  # T014
Task: "container_init_cli_test.exs happy path"   # T015
Task: "init-session entrypoint step test"        # T016

# Prompts beside the Elixir modules:
Task: "priv/prompts/init.md"                     # T020
Task: "priv/prompts/init_schema.md"              # T021
```

---

## Implementation Strategy

### MVP (US1 only)

1. Setup + Foundational
2. US1: stubbed-session happy path green, then one smoke run (T061) for a real agent
3. Stop and validate: committed single-path file, checkout untouched

### Incremental delivery

1. US2 — refusals (makes `init` safe to run on any target)
2. US3 — gate failures (makes commits trustworthy)
3. US4 — one retry
4. US5 + US6 — guards and readability
5. Polish — docs, byte-identity, constitution merged

### Notes

- No Mnesia/store change; schema stays v11
- Every refusal before `git worktree add` creates nothing (SC-002)
- Commit only after all three checks; one path (SC-003)
