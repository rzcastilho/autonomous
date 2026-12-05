---

description: "Task list for feature 063 — fixed environment and agent root removal"
---

# Tasks: Fixed environment and agent root removal

**Input**: Design documents from `/specs/063-fixed-environment-agent-root-removal/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R13), data-model.md, contracts/ (missing-dependency, session-prompt, pr-environment-note, wrapper-agent-root), quickstart.md

**Tests**: Included. The plan's Technical Context lists the test files per change, and the default suite must stay hermetic (FR-017). Write each test before its implementation and see it fail.

**Organization**: Grouped by user story. Run Elixir through `mise exec -- mix …`; `warnings_as_errors` is on, so delete callers in the same task as the code they call.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1–US5 from spec.md. Setup, Foundational and Polish tasks carry no label.
- All paths are relative to the repository root.

## Story order and why

| Story | Priority | Phase | Note |
|-------|----------|-------|------|
| US1 missing dependency ends the feature with its name | P1 | 3 | MVP: the replacement behavior |
| US4 agent root removed, flag refused | P1 | 4 | Removes `:agent_root` from `PhaseRequest` before US5 reuses that slot |
| US5 prompts state the environment is fixed | P1 | 5 | Needs US4's `PhaseRequest` cleanup |
| US2 operator fixes the file once and continues | P1 | 6 | Verification of the continue path; needs US1 + US5 |
| US3 PR says when an environment change takes effect | P2 | 7 | Independent of the others after Phase 2 |

---

## Phase 1: Setup

**Purpose**: Governance amendment that must land first (research R12).

- [X] T001 Amend `.specify/memory/constitution.md` to 16.0.0 (MAJOR) per research R12: Principle III bullet (no privilege escalation in an orchestrator-built image; a session's environment is exactly the operator's `.autonomous.toml` and its image; no way to install packages or toolchains; a change is made in the file and takes effect after merge and restart), Principle V (unresolved `## NEEDS HUMAN` in this feature's `spec.md` escalates after implement, converge and remediation sessions; orchestrator never edits or clears it; interactive clarify stays clarify-only), Principle II retired-settings example list gains "a build-time privilege option"; add the Sync Impact Report entry and bump the version line and date.

---

## Phase 2: Foundational (blocking prerequisites)

**Purpose**: Pure parsing, the scan edge, and rendering. Every story that touches the missing-dependency reason depends on these.

**⚠️ CRITICAL**: US1 cannot start until T002–T007 are done.

- [X] T002 [P] Add table-driven tests for `NeedsHuman.dependency_names/1` in `test/autonomous/needs_human_test.exs` covering every row of contracts/missing-dependency.md §2 (backtick span, `:` fallback, dedupe keeps order, prose-only → `[]`, 25 bullets → first 20, name cut to 100 chars, `nil` → `[]`, never raises).
- [X] T003 [P] Add tests for `Autonomous.NeedsHuman.Scan.missing_dependencies/2` in `test/autonomous/needs_human/scan_test.exs`: marker present returns names, no marker returns `nil`, absent `spec.md` returns `nil`, no worktree path returns `nil`, and a stacked worktree holding another feature's marker returns `nil` for this feature (spec dir via `SpecDir.file(path, feature, "spec.md")`).
- [X] T004 Implement `NeedsHuman.dependency_names/1` in `lib/autonomous/needs_human.ex` per contracts/missing-dependency.md §2 and the data-model.md "Dependency names" limits (≤ 20 entries, each ≤ 100 characters, ordered, deduplicated) (T002 must pass).
- [X] T005 Create `lib/autonomous/needs_human/scan.ex` with `missing_dependencies(worktree, feature) :: nil | [String.t()]` per contracts/missing-dependency.md §3, reading only this feature's `spec.md` (T003 must pass). Depends on T004.
- [X] T006 In `lib/autonomous/actions/run_feature_phase.ex`, replace the private `spec_has_needs_human?/2` with `NeedsHuman.Scan.missing_dependencies(...) != nil` for the clarify gate; clarify behavior must stay byte-identical (existing `run_feature_phase_test` clarify cases still pass). Depends on T005.
- [X] T007 [P] Add two `Report.format_reason/1` tests in `test/autonomous/report_test.exs` (`needs human — missing dependencies: libpq-dev, protoc` and the empty-list line `needs human — see ## NEEDS HUMAN in spec.md`), then add the two clauses in `lib/autonomous/report.ex`. Add a `test/autonomous/web/run_detail_live_test.exs` case asserting the reason renders through `Report.format_reason/1` (no `inspect/1`), then add the matching clause to `format_legacy_reason/1` in `lib/autonomous/web/live/run_detail_live.ex`.

**Checkpoint**: Names parse, the scan reads, the reason renders.

---

## Phase 3: User Story 1 — A missing dependency ends the feature with its name (Priority: P1) 🎯 MVP

**Goal**: A session that states a missing dependency in `spec.md` ends the feature `:escalated` with the names; a backlog run parks naming the feature; nothing retries it.

**Independent Test**: Drive `FeatureRunner` with a stub session that appends a `## NEEDS HUMAN` bullet `libpq-dev` during implement; check the terminal is `{:escalated, {:needs_human, {:missing_dependencies, ["libpq-dev"]}}}`, the report and Run Detail show the name, and a backlog run parks with `stopped_by` set and releases no later feature.

### Tests for User Story 1 ⚠️ (write first, must fail)

- [X] T008 [P] [US1] `test/autonomous/pipeline_test.exs`: `next/3` returns the escalated reason for `:implement` and `:converge` with `%{missing_dependencies: names}` under both `:ok` and `:error` outcomes (including `[]`), ignores it for other phases, and leaves the clarify `:needs_human` gate unchanged.
- [X] T009 [P] [US1] `test/autonomous/chunking_test.exs`: row M returns `{:escalated, reason, state}` and wins over background (B) and incomplete-session (2) rows, but loses to branch drift and session death (D).
- [X] T010 [P] [US1] `test/autonomous/chunk_runner_test.exs`: the signal is lifted from the session and the agent ends with `terminal_reason: {:escalated, reason}` and no further chunk starts.
- [X] T011 [P] [US1] `test/autonomous/analyze_runner_test.exs`: a hit after an auto-remediation session patches `terminal_reason: {:escalated, reason}` and `analyze_attempt_recorded?: true`, and analyze is not re-run.
- [X] T012 [P] [US1] `test/autonomous/feature_runner_test.exs`: pre-phase remediation hit ends `{:escalated, reason}` (not `:remediation_failed`); `terminal_override/1` accepts `{:escalated, _}`; a backlog run parks with `stopped_by` = the feature; an ad-hoc run follows the existing non-done handling; worktree kept.
- [X] T013 [P] [US1] `test/autonomous/phase_step_test.exs`: `retry_reason/1` is `nil` for signals carrying `:missing_dependencies` (no retry even on an `:error` outcome).
- [X] T014 [P] [US1] `test/autonomous/actions/run_feature_phase_test.exs` (implement whole-list, scoped chunk, converge), `test/autonomous/actions/run_remediation_test.exs` and `test/autonomous/actions/run_auto_remediation_test.exs`: classification order is drift > session died > missing dependencies > background wait > incomplete session > artifact/not-ready; a hit returns the session's own outcome with only `%{missing_dependencies: names}`.

### Implementation for User Story 1

- [X] T015 [US1] Add the `next/3` clause for `phase in [:implement, :converge]` at the top of `lib/autonomous/pipeline.ex` (contracts/missing-dependency.md §5).
- [X] T016 [US1] Add row M and the `{:escalated, reason, state}` decision variant to `lib/autonomous/chunking.ex`, right after row D and before row B.
- [X] T017 [US1] In `lib/autonomous/chunk_runner.ex`, lift `missing_dependencies` from the session result (as `branch_drift` is lifted) and set `terminal_reason: {:escalated, reason}` on the new decision. Depends on T016.
- [X] T018 [US1] In `lib/autonomous/actions/run_feature_phase.ex`, add the scan after drift and session death for `:implement` (all scopes) and `:converge`, returning `{outcome_of(r), %{missing_dependencies: names}}`. Depends on T005, T006.
- [X] T019 [P] [US1] In `lib/autonomous/actions/run_remediation.ex`, add the same scan and signal after drift and session death.
- [X] T020 [P] [US1] In `lib/autonomous/actions/run_auto_remediation.ex`, add the same scan and signal after drift and session death.
- [X] T021 [US1] Add `escalate/4` (same shape as `halt/4`) to `lib/autonomous/analyze_runner.ex` and call it after a remediation session that returned the signal. Depends on T020.
- [X] T022 [US1] In `lib/autonomous/feature_runner.ex`, add `%{terminal_reason: {:escalated, _} = t} -> t` to `terminal_override/1` and make pre-phase remediation end `{:escalated, reason}` on the signal. Depends on T019.
- [X] T023 [US1] In `lib/autonomous/phase_step.ex`, short-circuit `retry_reason/1` to `nil` for signals with `:missing_dependencies` (next to the `branch_drift` clause).
- [X] T024 [US1] Run the T008–T014 test files and `mise exec -- mix compile`; fix until green.

**Checkpoint**: US1 works end to end with the stub session. A missing dependency is one named, non-retried `:escalated` terminal.

---

## Phase 4: User Story 4 — Agent root is gone, and the old flag says where to go (Priority: P1)

**Goal**: Nothing of agent root remains in the wrapper, image, entrypoint, `lib/`, prompts or Configuration page. `--agent-root` exits 2 on every command with the file-key message and creates nothing.

**Independent Test**: `scripts/autonomous build --agent-root` exits 2 naming `image.apt` and `image.setup` with no docker call; the built image has no `sudo`; `/config` has no "agent root" row; a pre-063 conversation fixture still renders.

### Tests for User Story 4 ⚠️ (write first, must fail)

- [X] T025 [P] [US4] `test/autonomous/container_build_options_test.exs`: `build|shell|console|release --agent-root`, `init --target R --agent-root` and `stop --agent-root` each exit 2 with the contracts/wrapper-agent-root.md §1 message and `StubDocker` records no call; an earlier invalid option keeps its own error; `--apt`, `--web`, `--desktop`, `--android`, `--docker` argv byte-identical. Add a hermetic text guard (SC-004) that `Dockerfile` and `compose.yaml` contain no `WITH_AGENT_ROOT`, `sudoers.d` or `99autonomous-no-remove`.
- [X] T026 [P] [US4] `test/autonomous/container_published_cli_test.exs`: `release --published edge --agent-root` exits 2 with the same message, no pull, and not 79; `--apt` under `--published` still defers to 79.
- [X] T027 [P] [US4] `test/autonomous/web/config_live_test.exs`: Configuration renders no "agent root" row in any state.
- [X] T028 [P] [US4] `test/autonomous/phase_request_test.exs` and `test/autonomous/session_env_inheritance_test.exs`: no built request (any phase) carries an `:agent_root` option, `AUTONOMOUS_AGENT_ROOT` or `AUTONOMOUS_CONTAINER` marker, or the text `agent root`; `test/autonomous/init/request_test.exs` and `test/autonomous/init/session_test.exs`: no `agent_root` pass-through.
- [X] T029 [P] [US4] FR-006 non-regression: add a pre-063 conversation fixture whose prompt holds the old agent-root note under `test/fixtures/` and assert `ConversationRows`/Transcripts render it; add a pre-063 run record case through `Store` that renders without error (research R11).

### Implementation for User Story 4

- [X] T030 [US4] `scripts/autonomous`: in the option loop make `--agent-root` (any command, any position) `die 2` with the contracts/wrapper-agent-root.md §1 message; remove `with_agent_root`, the `WITH_AGENT_ROOT` export, the 049 deferral-to-79 path for this flag, and the usage and header lines. Keep `--apt` deferral as is.
- [X] T031 [P] [US4] `Dockerfile` and `compose.yaml`: remove `ARG WITH_AGENT_ROOT`, the sudo install block, `/etc/sudoers.d/autonomous-agent-root`, `/etc/apt/apt.conf.d/99autonomous-no-remove`, and both `WITH_AGENT_ROOT` build args; in `docker-bake.hcl` drop the name from the comment only (`ci_bake_guard_test` keeps refusing it).
- [X] T032 [P] [US4] `scripts/container-entrypoint.sh`: delete `agent_root()`, its call in the instance start (old step 4d) and in `init-session`, and the `agent-root` smoke hook; `AUTONOMOUS_AGENT_ROOT` is neither set nor unset.
- [X] T033 [P] [US4] `scripts/container-smoke.sh` `sysdeps`: drop the `sudo -n true`, advertisement, `sudo apt-get install` and no-remove checks; keep `--apt` and base-package checks; add a check that `command -v sudo` finds nothing in the dev image.
- [X] T034 [US4] Delete `lib/autonomous/agent_root.ex`, `lib/autonomous/web/agent_root_view.ex`, `priv/prompts/agent_root.md`, and the tests `test/autonomous/agent_root_test.exs`, `test/autonomous/actions/agent_root_logging_test.exs`, `test/autonomous/web/agent_root_view_test.exs`, `test/autonomous/container_agent_root_step_test.exs`. Remove every caller in the same task so the build stays clean: `append_agent_root/3` and the `:agent_root` option in `lib/autonomous/phase_request.ex` (all three builders, plus the launch-env marker pair in `session_metadata/1`), the `Prompts` whitelist entry in `lib/autonomous/prompts.ex`, the pass-through in `lib/autonomous/init/session.ex`, `AgentRoot.log_installs/3` calls and aliases in `lib/autonomous/actions/run_feature_phase.ex`, `run_remediation.ex` and `run_auto_remediation.ex`, and the `AgentRootView`/`AgentRoot` aliases, row and assign in `lib/autonomous/web/live/config_live.ex`. Use `rtk git grep -n "AgentRoot\|agent_root\|AGENT_ROOT"` to find them all.
- [X] T035 [US4] Run T025–T029 test files, `mise exec -- mix compile` (no warnings) and `mise exec -- mix test`; fix until green. Confirm `rtk git grep -n "AgentRoot\|agent_root\|AGENT_ROOT" -- lib scripts Dockerfile compose.yaml priv` finds nothing.

**Checkpoint**: Agent root is gone from code, image and scripts; the flag is refused everywhere.

---

## Phase 5: User Story 5 — Session prompts state that the environment is fixed (Priority: P1)

**Goal**: Implement, converge and both remediation prompts carry the fixed-environment note in the slot agent root used.

**Independent Test**: Build each of the three prompt kinds and check the four statements are present, none mentions installing packages, and other phases' prompts are byte-identical to before.

### Tests for User Story 5 ⚠️ (write first, must fail)

- [X] T036 [US5] `test/autonomous/phase_request_test.exs`: `:implement` (whole-list and scoped chunk), `:converge`, `build_remediation/3` (pre-phase and auto-remediation) each contain the four statements of contracts/session-prompt.md §3; each also contains the resume rule (check every name of an existing `## NEEDS HUMAN` section, delete it only when all are present) and "do not stop for a dependency your own task adds"; specify, clarify, plan, tasks, analyze, describe and init prompts are byte-identical to pre-063 (compare against stored expectations); no prompt contains `sudo apt-get install`, `agent root` or `AUTONOMOUS_AGENT_ROOT`; the note is unconditional (no option, no env read).

### Implementation for User Story 5

- [X] T037 [US5] Create `priv/prompts/fixed_environment.md` with the content of contracts/session-prompt.md §2 (all five statements, including the resume rule and "do not stop for a dependency your own task adds").
- [X] T038 [US5] In `lib/autonomous/prompts.ex` whitelist `fixed_environment`; in `lib/autonomous/phase_request.ex` append `"\n\n" <> Prompts.load("fixed_environment")` for `:implement` and `:converge` (after scope/headless rule, before the container-engine note) and in `build_remediation/3` (after the remediation prompt, before attachments/issue blocks). Depends on T034, T037.
- [X] T039 [US5] Run `test/autonomous/phase_request_test.exs`; fix until green.

**Checkpoint**: Sessions learn the rule from their prompt; the old install note is gone.

---

## Phase 6: User Story 2 — The operator fixes the file once and continues (Priority: P1)

**Goal**: After the operator edits `.autonomous.toml`, restarts and continues, the feature resumes through the existing continue path and the resumed session clears the section only when every dependency is present.

**Independent Test**: From the parked state of US1, add the dependency, restart, `Autonomous.continue_run/1`; the feature resumes at its checkpointed phase. Without a restart the feature re-escalates with the same names. This slice adds no new resume route.

### Tests for User Story 2 ⚠️

- [X] T040 [US2] `test/autonomous/feature_runner_test.exs` (or the existing continue/resume test file for `Autonomous.continue_run/1`): a run parked by a missing-dependency escalation continues at the checkpointed phase via the existing path; the orchestrator never writes `spec.md` (assert the file is untouched by the continue itself); a stub resumed session that leaves the section in place re-escalates with the same names; one that deletes it proceeds without re-escalating; the resumed prompt carries the resume rule from T037 (`:from` earlier phase too). Add a case whose checkpoint is `:analyze` (escalated by an auto-remediation session): the resumed analyze session gets no fixed-environment note, the section stays in `spec.md`, and the first later implement, converge or remediation session is the one whose prompt carries the rule and whose scan decides (FR-013).

### Implementation for User Story 2

- [X] T041 [US2] Make T040 pass. Expected change is none beyond US1 and US5; if a gap shows (checkpoint or resume path dropping the reason), fix it in `lib/autonomous.ex` or `lib/autonomous/recovery*.ex` without adding a route or a store field (schema stays v11).

**Checkpoint**: Fix-once-and-continue works; re-escalation names the same dependencies when the restart was skipped.

---

## Phase 7: User Story 3 — A feature that changes the environment says when it takes effect (Priority: P2)

**Goal**: A PR whose change set touches `.autonomous.toml` or a declared manager file carries the merge-and-restart note; otherwise no note.

**Independent Test**: Table cases of contracts/pr-environment-note.md §5 pass; a temp-repo test of `Worktree.changed_paths/3` returns the PR's own paths only.

### Tests for User Story 3 ⚠️ (write first, must fail)

- [X] T042 [P] [US3] `test/autonomous/environment_change_test.exs`: every row of contracts/pr-environment-note.md §5, including `./` stripping, `{:error, _}` declared data (only `.autonomous.toml` triggers), order of `changed`, and exact note text with the matched paths named.
- [X] T043 [P] [US3] `test/autonomous/pr_text_test.exs`: `:environment_note` context key (default `""`); note order is `Remediation.pr_note`, `Attachments.pr_note`, environment note, `Issue.pr_note` (so `Closes #N` stays last); applies to the described body and the fallback body.
- [X] T044 [P] [US3] `test/autonomous/worktree_test.exs`: `changed_paths/3` on a temp repo returns `git diff --name-only <base>...<branch>`, a stacked branch counts only its own commits, and a git failure returns `{:error, _}`.
- [X] T045 [P] [US3] `test/autonomous/declared_environment_test.exs`: pin that `managers[].files` decodes into `DeclaredEnvironment.Manager.files` (research R6) so a later edit cannot drop it; add a `scripts/target_image.py` assertion in `test/autonomous/target_image_py_test.exs` that the JSON writes `files` per manager.

### Implementation for User Story 3

- [X] T046 [P] [US3] Create `lib/autonomous/environment_change.ex` with pure `pr_note(changed_paths, declared) :: String.t()` per contracts/pr-environment-note.md §2–§3.
- [X] T047 [P] [US3] Add `Worktree.changed_paths(repo, branch, base)` in `lib/autonomous/worktree.ex` (`git -C <repo> diff --name-only <base>...<branch>`, `{:ok, [path]} | {:error, reason}`, hardened like the other git calls).
- [X] T048 [US3] Add the `:environment_note` context key to `lib/autonomous/pr_text.ex` in the order of T043. Depends on T046.
- [X] T049 [US3] In `lib/autonomous.ex` `pr_text/2`, compute `changed` via `Worktree.changed_paths/3` (warn and use `[]` on error) and `declared` via `DeclaredEnvironment.current/0`, then pass the note into the context. Never read a worktree file. Depends on T047, T048.
- [X] T050 [US3] Run T042–T045 test files; fix until green.

**Checkpoint**: PRs say when an environment change takes effect, and only then.

---

## Phase 8: Polish & cross-cutting concerns

**Purpose**: Documentation (FR-015, SC-007), final guards, quickstart validation.

- [X] T051 [P] Update `docs/runbook.md`, `docs/container.md`, `docs/enforcement.md`, `QUICKSTART.md` and `CLAUDE.md`: remove agent-root descriptions (feature 037 section, console row, entrypoint step, `--agent-root` option), keep one retired-surface note pointing to `image.apt` and `image.setup`, document the missing-dependency escalation and the PR environment note, and mention the constitution 16.0.0 line.
- [X] T052 [P] Verify FR-016/FR-017: `rtk git grep -n -i "agent.root\|AGENT_ROOT\|sudo"` over `docs`, `CLAUDE.md`, `QUICKSTART.md`, `.specify/memory/constitution.md`, `lib`, `scripts`, `test`, `priv` finds agent root only in retired-surface notes, history entries, or absence guards (`image-runtime-check.sh minimal` `absent sudo`, `ci_bake_guard_test`).
- [X] T053 Run `mise exec -- mix compile && mise exec -- mix format --check-formatted && mise exec -- mix test` for the whole suite; fix any failure.
- [ ] T054 Run quickstart.md §2–§4 by hand (refusal, image without sudo, `container-smoke.sh sysdeps`, `/config` page) and record the result. §5–§6 (live missing dependency, PR note) are run on a disposable target when available.
  - Run 2026-11-26: §2 pass (both refusals exit 2, message names `image.apt`/`image.setup`, container and image counts unchanged 19/42). §3 pass (`scripts/autonomous build` ok; no `sudo`, no `/etc/sudoers.d`; `container-smoke.sh sysdeps` all checks passed). Not run: §4 `/config` page by hand (covered by `config_live_test`), §5–§6 live runs (need a disposable target). Task stays open.

---

## Dependencies & Execution Order

### Phase dependencies

- **Setup (Phase 1)**: none.
- **Foundational (Phase 2)**: after Setup (T001 first by convention; Phase 2 code does not depend on it but governance lands first).
- **US1 (Phase 3)**: after Phase 2.
- **US4 (Phase 4)**: after Phase 2. Independent of US1 except for shared files (`run_feature_phase.ex`, `run_remediation.ex`, `run_auto_remediation.ex`); do US1 first, or serialize those edits.
- **US5 (Phase 5)**: after US4 (T038 needs T034).
- **US2 (Phase 6)**: after US1 and US5.
- **US3 (Phase 7)**: after Phase 2; independent of US1, US4 and US5. Touches `lib/autonomous.ex`, which US2 may also touch: serialize those.
- **Polish (Phase 8)**: after all desired stories.

### Within a story

Tests first and failing → pure modules → edge/action wiring → run the story's tests.

### Parallel opportunities

- Phase 2: T002, T003, T007 together; T004 → T005 → T006 serial.
- US1 tests T008–T014 all parallel; T019 and T020 parallel; T015, T016 parallel.
- US4 tests T025–T029 parallel; T031, T032, T033 parallel (different files).
- US3 tests T042–T045 parallel; T046, T047 parallel. US3 can run beside US4/US5 with a second implementer.

### Parallel example: User Story 1 tests

```text
Task: "pipeline_test: escalated clause for implement/converge" (T008)
Task: "chunking_test: row M precedence" (T009)
Task: "phase_step_test: no retry on :missing_dependencies" (T013)
```

---

## Implementation Strategy

### MVP first

1. T001 constitution, Phase 2 foundation.
2. US1: a missing dependency escalates with names. Stop and validate with the stub-session tests.
3. Note: US1 alone leaves agent root in place and sessions not yet told the rule; ship US1 + US4 + US5 together for a coherent release (Phase 3–5 are all P1).

### Incremental delivery

1. Setup + Foundational → names parse, reason renders.
2. US1 → escalation works.
3. US4 → agent root removed, flag refused.
4. US5 → prompts carry the rule.
5. US2 → continue path proven.
6. US3 → PR note (P2, can ship last or in parallel).

### Notes

- A deleted module's callers must go in the same task (T034) or `warnings_as_errors` fails the build.
- Prefix git commands with `rtk`. One commit per task or logical group.
- No store change (schema stays v11); no file written into a target or worktree; no new gate, marker or terminal status.
