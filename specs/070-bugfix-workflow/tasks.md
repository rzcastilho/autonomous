# Tasks: Bugfix workflow

**Input**: Design documents from `/specs/070-bugfix-workflow/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R12), data-model.md, contracts/, quickstart.md

**Tests**: Requested by the spec (SC-001 to SC-008) and by the constitution's test discipline; each test task comes before the code it covers.

**Organization**: By user story. All Elixir commands run through `mise exec --`. US1 builds the end-to-end path; US2 and US3 add the gates and the loop on top of it, so US1 → US2 → US3 run in order. US4 and US5 can follow in either order.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependency on an incomplete task)
- Constrained fields cite `data-model.md` and their `Entity.field`; the constraint text is not repeated.

## Phase 1: Setup

- [X] T001 Confirm the baseline: run `mise exec -- mix compile --warnings-as-errors` and `mise exec -- mix test`, and record the result (pass count) at the top of this file's PR description
- [X] T002 [P] Create `test/fixtures/bug_reports/` with verbatim upstream-format files from `contracts/bug-reports.md`: one `assessment.md` per verdict (valid, needs-reproduction, invalid, with open `[NEEDS CLARIFICATION]`), `review.md` approve/reject, `fix.md` applied/partial/not-applied/deviation-recommends-reassess, `test.md` verified/partial/failed/verified-with-skipped-regression, plus malformed cases (upstream skeleton, missing outcome field, unknown value, CRLF, BOM)

## Phase 2: Foundational (blocks every user story)

**Purpose**: the pure core, the storage field, the harness keys and the worktree revert. No behaviour changes for an sdd run.

- [X] T003 [P] Write `test/autonomous/pipeline_test.exs` additions: a parity sweep proving `Pipeline.next/3` returns the same transition as before for every phase × outcome × signals combination already in the table (capture the expected values from the current table), and tests for `Pipeline.session_gate/3` (research R3)
- [X] T004 Extract the shared session gates from `Pipeline.next/3` into `Pipeline.session_gate/3` in `lib/autonomous/pipeline.ex`, rows 1–7 in the existing order (missing dependencies, branch drift, session death, backgrounded, outstanding work, `:error`, missing artifact), and call it first from `next/3`; add `phases/1`, `first/1`, `phase?/2`, `parse/2`, `step_of/2` taking a workflow (`:sdd | :bugfix`, bugfix list `[:assess, :review, :fix, :test]`) with the arity-0/1 forms staying sdd (data-model.md workflow phase lists)
- [X] T005 [P] Write `test/autonomous/bug_dir_test.exs` for `BugDir.slug/2`, `path/2`, `file/3`, `evidence/2`, `latest_attempt/2`, `keep_prefix/0` per data-model.md "Bug report directory"
- [X] T006 [P] Implement `lib/autonomous/bug_dir.ex` (pure) to pass T005
- [X] T007 [P] Write `test/autonomous/bug_report_test.exs` over `test/fixtures/bug_reports/` for `parse_assessment/1`, `parse_review/1`, `parse_fix/1`, `parse_test/1` including `unconfirmed` (FR-013a) and `:unfilled` cases, per `contracts/bug-reports.md`
- [X] T008 [P] Implement `lib/autonomous/bug_report.ex` (pure; the only module that knows the upstream report wording) to pass T007
- [X] T009 Write `test/autonomous/bugfix_test.exs`: one test per row of `contracts/bugfix-transitions.md`, the four invariants, and row-0 delegation to `Pipeline.session_gate/3`
- [X] T010 Implement `lib/autonomous/bugfix.ex` (pure `next/3`, returns `{:reassess, cause}` per `contracts/bugfix-transitions.md`) to pass T009
- [X] T011 [P] Add `workflow` (`:sdd` default) to `lib/autonomous/feature.ex` struct, type and moduledoc; cite data-model.md `Feature.workflow`; add `workflow:` to `SingleSpec.build/3` in `lib/autonomous/single_spec.ex`
- [X] T012 [P] Write `test/autonomous/store/migration_v13_test.exs` (template `migration_v12_test.exs`): v12 rows gain `workflow` on `speckit_feature_run`, `bugfix_attempt` on `speckit_phase_attempt` and `speckit_checkpoint`, all `nil`; update `test/autonomous/store/migrations_test.exs` (version 13, `all/0`, `VERSION_AFTER`), `schema_shape_test.exs`, `records_test.exs`, `export_test.exs`
- [X] T013 Implement schema v13: append the three attributes in `lib/autonomous/store/schema.ex`, struct fields and types in `store/records.ex`, `@..._v13_attributes` plus `add_bugfix_fields/1` and the `{13, …}` entry in `store/migrations.ex`, `workflow`/`bugfix_attempt` in `store/writer.ex` (`open_run`, `add_features`, `record_phase_attempt`, `record_checkpoint`), `store/query.ex` (`feature_detail/1`), and `store/export.ex` (emit only when `:bugfix` / non-nil); cite data-model.md `speckit_feature_run.workflow`, `speckit_phase_attempt.bugfix_attempt`, `speckit_checkpoint.bugfix_attempt`
- [X] T014 Carry `workflow` through the rebuild sites: `store_features/1` and `checkpoint_identity/2` in `lib/autonomous.ex`, `Recovery.to_feature/1` in `lib/autonomous/recovery.ex` (`nil` reads `:sdd`); grep `%Feature{` in `lib/` for any other rebuild and cover each with a test
- [X] T015 [P] Count bugfix report directories as taken spec numbers (FR-006a, research R8a): test in `test/autonomous/worktree_test.exs` (a base with `.specify/bugs/071-login-timeout/` and `071-login-timeout-2/` makes the next allocation 072; `{:spec_dir_exists, _}` covers a bugs entry), then extend `Worktree.spec_dirs/2` in `lib/autonomous/worktree.ex` to also list `.specify/bugs/` on the base
- [X] T016 [P] Write `test/autonomous/worktree_revert_test.exs` against a scratch git repo: reverts modified and added files outside `.specify/bugs/`, keeps every file under it, restores a deleted file, one commit, `:noop` when nothing changed, and returns `{:error, detail}` with the stderr when a git command fails (injected git runner or an unrestorable path, research R5)
- [X] T017 Implement `Worktree.revert_attempt/4` in `lib/autonomous/worktree.ex` per research R5, to pass T016
- [X] T018 [P] Add the harness description field `skill_dir` (`"speckit-{command}"`) and the four `models.defaults` (`assess: opus, review: opus, fix: sonnet, test: sonnet`) in `priv/harnesses/claude.json` and `test/support/harnesses/stub.json`; read them in `lib/autonomous/harness_description.ex` (`@default_keys`, `@default_atoms`, accessor `skill_dir/2`) and `scripts/target_file.py` (`HARNESS_DEFAULT_KEYS`, skill_dir reader); run `test/autonomous/harness_catalog_parity_test.exs` and fix until equal
- [X] T019 [P] Add `:assess, :review, :fix, :test` to `Config @routed_phases` in `lib/autonomous/config.ex`, `HarnessRoute @routable` in `lib/autonomous/harness_route.ex` and `HARNESS_ROUTE_KEYS`/`RUN_PHASES` in `scripts/target_file.py`; extend `test/autonomous/harness_route_test.exs` and `config_test.exs`
- [X] T020 [P] Write the four prompts `priv/prompts/bug_assess.md`, `bug_review.md`, `bug_fix.md`, `bug_test.md` and `priv/prompts/fixed_environment_bugfix.md` per `contracts/bug-reports.md` and research R6 (explicit slug, headless, third-party-data framing for the report, evidence paths for attempt > 1, review rejects per FR-011, needs-human file in the report directory); register the names in `lib/autonomous/prompts.ex`

**Checkpoint**: sdd run is unchanged (T003 parity sweep green); the pure core, storage and revert exist.

## Phase 3: User Story 1 — Fix a reported bug end to end (P1) 🎯 MVP

**Goal**: A bugfix run from pasted text or an issue goes assess → review → fix → test on attempt 1 and ends done with a PR linking the reports.

**Independent test**: `mise exec -- mix test test/autonomous/feature_runner_bugfix_test.exs test/autonomous/run_spec_workflow_test.exs`

- [X] T021 [P] [US1] Write `test/autonomous/run_spec_workflow_test.exs`: `workflow: :bugfix` and `"bugfix"` start a bugfix feature (also with `issue:`, 051 reader seam); `:sdd`/absent is byte-identical; unknown value ⇒ `{:invalid_workflow, v}`; `run/1`, `continue_run/1`, `resume/2`, `resume_run/1` ⇒ `{:unsupported_option, :workflow}`; nothing created on refusal (FR-002, `contracts/operator-interface.md`)
- [X] T022 [US1] Implement the option in `lib/autonomous.ex`: pop and validate `:workflow` in `run_spec/2` before `run/1`, set it on the feature in `run_spec_text/2` and `run_spec_issue/3`, add `reject_workflow_opt/1` beside `reject_issue_opt/1` at the four call sites, and `Report.format_reason/1` clauses for `{:invalid_workflow, _}` and `{:unsupported_option, :workflow}` in `lib/autonomous/report.ex`
- [X] T023 [P] [US1] Write preflight tests in `test/autonomous/target_preflight_test.exs`: `workflow: :bugfix` with all three `speckit-bug-*` skill folders ⇒ `:ok`; missing ones ⇒ one `{:bugfix_skills_missing, harness, dir, names}` naming every missing command; sdd on the same target unchanged; per routed harness for assess, fix, test (FR-021, SC-007)
- [X] T024 [US1] Implement the check in `lib/autonomous/target_preflight.ex` (`workflow:` option, skill folder from the harness `skill_dir`, install hint `specify extension add bug`), pass the workflow from `spec_run_opts/4` in `lib/autonomous.ex`, and render the problem in `Report.format_reason/1`
- [X] T025 [P] [US1] Write `PhaseRequest` tests in `test/autonomous/phase_request_test.exs` for the four bugfix phases: slug and report directory for the attempt, invoke names `bug-assess|fix|test` through the harness invocation, the review prompt, the issue block (051) as the report, bugfix fixed-environment note; sdd prompts byte-identical
- [X] T026 [US1] Add `prompt/4` clauses for `:assess, :review, :fix, :test` in `lib/autonomous/phase_request.ex` (use `BugDir`, take `bugfix_attempt` from the request), choosing the bugfix fixed-environment variant; pass `bugfix_attempt` through the `"phase.run"` signal in `lib/autonomous/phase_step.ex` and `lib/autonomous/actions/run_feature_phase.ex`
- [X] T027 [P] [US1] Write `classify_gate` tests in `test/autonomous/actions/run_feature_phase_test.exs`: each bugfix phase reads its attempt's report into `signals.bug`; a missing file ⇒ `missing_artifact`; a skeleton ⇒ `unfilled_artifact?` + `missing_artifact "<file> (unfilled template)"`; missing dependencies read from `needs-human.md` (research R6)
- [X] T028 [US1] Implement the `classify_gate/4` clauses and the needs-human file argument in `lib/autonomous/actions/run_feature_phase.ex` and `lib/autonomous/needs_human/scan.ex` (`missing_dependencies/2` takes the file)
- [X] T029 [US1] Clear report files before every bugfix session (FR-020a, research R6a): add `BugDir.clear_from/3` (+ test in `test/autonomous/bug_dir_test.exs`) and call it in `lib/autonomous/actions/run_feature_phase.ex` just before the session starts; test in `test/autonomous/actions/run_feature_phase_test.exs` that a retry after an unfilled `assessment.md` and a resume at fix of the same attempt start with no `fix.md`/`test.md` of that attempt in the tree, and that earlier phases' reports are kept
- [X] T030 [US1] Detect source changes by assess and review (FR-009a, research R6b): in `lib/autonomous/actions/run_feature_phase.ex` record HEAD before the session and set `signals.out_of_scope` to the changed and untracked paths outside `.specify/bugs/` after it (via `Worktree.changed_paths/3`); test both phases with and without a stray edit
- [X] T031 [P] [US1] Write `test/autonomous/feature_runner_bugfix_test.exs` (FakeAcp scenario with `write_file` steps for the report files, `Autonomous.FakeAcp` rules per phase): attempt 1 ends done; four phase attempts recorded with `bugfix_attempt: 1`, models from the routed defaults, costs summed; one squash commit; no spec-driven phase ran
- [X] T032 [P] [US1] Add cross-cutting gate cases to `test/autonomous/feature_runner_bugfix_test.exs` (FR-017): a bugfix session that ends off the branch ⇒ the branch-drift terminal with no further session; session death retried once then the 034 reason; a backgrounded command and work still outstanding ⇒ their existing reasons; a missing dependency in `needs-human.md` after fix ⇒ `{:escalated, {:needs_human, {:missing_dependencies, names}}}`
- [X] T033 [US1] Make `FeatureRunner` workflow-aware in `lib/autonomous/feature_runner.ex`: start phase `Pipeline.first(workflow)`, step numbers from `Pipeline.step_of/2`, `Bugfix.next/3` instead of `Pipeline.next/3` for `:bugfix`, no implement/analyze special cases, record `bugfix_attempt` on every phase attempt and checkpoint (`checkpoint_for/3`), `{:done, :done}` only from the test row, and until T044 any `{:reassess, cause}` ends `{:escalated, {:bugfix_exhausted, attempt, cause}}`; the loop state carries `bugfix_attempt` (data-model.md `speckit_phase_attempt.bugfix_attempt`)
- [X] T034 [P] [US1] Write `test/autonomous/bugfix_note_test.exs` and `bugfix_outcome_test.exs`: `BugfixNote.pr_note/1` is `""` for sdd and the `## Bug fix` block of `contracts/operator-interface.md` for bugfix; `report_line/2`; `BugfixOutcome.describe/1` for each term in data-model.md "Reason terms" and `nil` for others
- [X] T035 [US1] Implement `lib/autonomous/bugfix_note.ex` and `lib/autonomous/bugfix_outcome.ex` (pure); insert the note before `Issue.pr_note/2` in `lib/autonomous/pr_text.ex` and build its context in `pr_text/3` of `lib/autonomous.ex` (best-effort store read like `store_harness_note/1`); chain `BugfixOutcome.describe/1` into `Report.format_reason/1`'s catch-all
- [X] T036 [P] [US1] Write console tests: `phase_strip` with `workflow: :bugfix` renders four cells and `attempt k/n` under assess, with no attrs it is byte-identical (`test/autonomous/web/core_components_test.exs`); `TriggerLive` single-spec "Kind of work" option group passes `workflow: :bugfix` only when chosen (`test/autonomous/web/trigger_live_test.exs`); Run Detail chip and `phase #NN · attempt k` rows; Mission Control and drawer use the workflow's phases
- [X] T037 [US1] Implement the surfaces: `CoreComponents.phase_strip/1` and `phase_position/1` (optional `workflow`, `attempt`), `FeatureDrawer` timeline, `ConsoleReadModel`/`ConsoleHydration`/`ConsoleHistory` (workflow and attempt in the feature slice, phase lists from `Pipeline.phases/1`), `MissionControlLive`, `PipelineDagLive`, `RunDetailLive` (chip, attempt rows), `TriggerLive` option group (`fieldset.option-group`, no new literals); keep `Report.format_status/1`'s new `bugfix:` line and `Coordinator.build_report/2` `bugfix` key nil-when-empty; run `design_contract_test.exs`

**Checkpoint**: a bugfix run ends done on attempt 1; every sdd surface is unchanged.

## Phase 4: User Story 2 — Reject a report that is not a real bug, without touching code (P1)

**Goal**: Invalid, open-question and reviewer-rejected assessments stop before fix; a reject on the last attempt escalates (the reassess path of a reject is US3).

**Independent test**: `mise exec -- mix test test/autonomous/feature_runner_bugfix_test.exs --only us2`

- [X] T038 [P] [US2] Add `@tag :us2` tests in `test/autonomous/feature_runner_bugfix_test.exs`: invalid ⇒ `{:escalated, {:bugfix_invalid, why}}`, reviewer and fix never run, diff against base only under `.specify/bugs/`; open `[NEEDS CLARIFICATION]` ⇒ `{:escalated, {:needs_human, {:bugfix_questions, qs}}}`; reject with `bugfix_max_attempts: 1` ⇒ `{:escalated, {:bugfix_exhausted, 1, {:rejected, reasons}}}`; missing `assessment.md` ⇒ failed naming it; skeleton assessment retried once; an assess or review session that edits a source file ⇒ `{:failed, {:bugfix_scope, phase, paths}}`, fix never runs (FR-009a) (SC-003)
- [X] T039 [US2] Make T038 pass: handle `{:reassess, _}` at the limit in `FeatureRunner` (the limit branch of `contracts/bugfix-transitions.md` step 2, shared with US3); render the four reasons for Escalations in `lib/autonomous/web/live/escalations_live.ex` (`reason_text/1` through `BugfixOutcome.describe/1`) and Run Detail; escalation lists each question
- [X] T040 [P] [US2] Add Escalations tests in `test/autonomous/web/escalations_live_test.exs`: plain-language reason for each bugfix reason, resume `<select>` and `default_phase/1` list the bugfix phases for a bugfix feature and the sdd phases otherwise
- [X] T041 [US2] Use `Pipeline.phases(workflow)` in `escalations_live.ex` (`default_phase/1`, the resume select) to pass T040

## Phase 5: User Story 3 — A fix that does not hold is reassessed, within a bound (P1)

**Goal**: failed/partial/unconfirmed test, a fix recommending reassessment, or a rejected review starts the next attempt at assess, within the attempt limit, with the failed attempt's source reverted.

**Independent test**: `mise exec -- mix test test/autonomous/feature_runner_bugfix_test.exs --only us3`

- [X] T042 [P] [US3] Add `@tag :us3` tests: test `failed` on attempt 1 then `verified` on 2 ⇒ done after two attempts, a `speckit: <id> revert bugfix attempt 1` commit between them, attempt 1's reports still on the branch, the squashed diff equals attempt 2's change only (SC-008); evidence paths in attempt 2's assess prompt; reports in `…-2/`
- [X] T043 [P] [US3] Add `@tag :us3` tests: every fix fails with `bugfix_max_attempts` 1, 2 and 5 ⇒ exactly that many attempts, then `{:escalated, {:bugfix_exhausted, n, cause}}`, never done (SC-004); a reject on attempt 1 then approve ⇒ no revert commit; fix deviation recommending reassessment ⇒ test skipped, next attempt; `verified` with regression `skipped` ⇒ next attempt naming the check (FR-013a); a failing git command during the revert ⇒ `{:failed, {:bugfix_revert_failed, _}}` and no further session; every session recorded with its cost and attempt (FR-016)
- [X] T044 [US3] Implement the `{:reassess, cause}` handling in `lib/autonomous/feature_runner.ex` per `contracts/bugfix-transitions.md` steps 1–7: boundary commit, limit check, `Worktree.revert_attempt/4` with base `Worktree.fork_point/2` (skipped for `{:rejected, _}`), checkpoint `%{phase: :assess, bugfix_attempt: n + 1}`, drain check, recurse at `:assess`; `BugDir.evidence/2` into the next prompt
- [X] T045 [P] [US3] Add `Coordinator` and `Report` tests: the run report has `bugfix: %{id => %{attempts: n}}` only for bugfix features and `bugfix: 003 attempts=2` lines only then; an sdd-only run's `format_status/1` is byte-identical (`test/autonomous/coordinator_test.exs`, `report_test.exs`)
- [X] T046 [US3] Implement `Coordinator.build_report/2` `bugfix` key and `Report.format_status/1` `bugfix_lines/1` in `lib/autonomous/coordinator.ex` and `lib/autonomous/report.ex`

## Phase 6: User Story 4 — Configure and route the bugfix workflow like the existing one (P2)

**Goal**: `run.models.assess|review|fix|test`, `run.bugfix.max_attempts` and `run.harness.<bugfix phase>` work like every other run default, validated identically by both validators.

**Independent test**: `mise exec -- mix test test/autonomous/run_defaults_parity_test.exs test/autonomous/run_context_test.exs`

- [X] T047 [P] [US4] Extend `test/autonomous/run_defaults_parity_test.exs` `@cases` with `run.bugfix.max_attempts` (`IntCases.build({1, 5})`) so the keys equal `RunDefaults.keys()`, plus unknown `run.bugfix.*` keys in `@unknown`; add `RunContext`, `SettingSource` and `RunDefaults.app_env/2` tests for `bugfix_max_attempts` (default 2; precedence run option > checkpoint > file > default)
- [X] T048 [US4] Implement: `@phases` and the `group in ~w(analyze clarify limits bugfix)` guard, `@bugfix`, `check/3`, `keys/0`, `set?/2` and `app_env/2` in `lib/autonomous/run_defaults.ex`; `bugfix_max_attempts` in `lib/autonomous/run_context.ex` (defstruct, `@keys`, `capture/1`, `to_map/from_map`) and `lib/autonomous/setting_source.ex` (`@file_keys`); a `Config.bugfix_max_attempts/0`; `RUN_KEYS`/`RUN_BUGFIX` validation in `scripts/target_file.py` and the `[run.bugfix]` entry in `priv/prompts/init_schema.md` (`init_schema_parity_test`); cite data-model.md `RunContext.bugfix_max_attempts` for the 1–5 range
- [X] T049 [P] [US4] Add run-option tests in `test/autonomous/run_spec_workflow_test.exs`: `bugfix_max_attempts:` outside 1..5 refused, a routed harness for `review` is used and recorded on the attempt (`harness`), a model declared for a bugfix phase is validated against its routed harness (FR-022, FR-023)
- [X] T050 [US4] Wire the run option and per-phase harness routing in `lib/autonomous.ex` (option parsing next to the other limits) and `lib/autonomous/harness_route.ex`; make Configuration show a "bugfix phases" model group from `Pipeline.phases(:bugfix)` in `lib/autonomous/web/live/config_live.ex` (rows, per-phase source chip) with a test in `test/autonomous/web/config_live_test.exs`

## Phase 7: User Story 5 — Interrupted bugfix runs resume where they stopped (P2)

**Goal**: drain at any bugfix boundary, and resume/continue at the checkpointed phase and attempt.

**Independent test**: `mise exec -- mix test test/autonomous/feature_runner_bugfix_test.exs --only us5 test/autonomous/recovery`

- [X] T051 [P] [US5] Add `@tag :us5` tests: drain during fix of attempt 2 ⇒ `{:halted, :superseded}` and `resume/2` restarts at fix/2 keeping attempt 1's records; drain at the reassess boundary halts after the revert and resume starts at assess/(n+1) without reverting again; no session starts after a drain at any phase or retry (SC-006); `resume/2` with `from:` `:review` and a `prompt:` appends the guidance; `from: :plan` ⇒ `{:error, {:unknown_phase, :plan}}` naming the bugfix phases
- [X] T052 [P] [US5] Add recovery tests in `test/autonomous/recovery/reconcile_test.exs` and `evidence_test.exs`: boundaries `[:assess, :review, :fix]` for bugfix (test is the done signal), `phase_after`/`resume_phase` through `Bugfix.next/3`, git-trail recovery with no store checkpoint recovers the attempt via `BugDir.latest_attempt/2`
- [X] T053 [US5] Implement workflow-aware recovery: `Reconcile` (`@resumable_boundaries` per workflow, `predecessor`, `rank`, `phase_after`, `resume_phase`), `Evidence` (`Pipeline.parse/2`, the checkpoint-subject regex covers the bugfix phases), `validate_phase`/`resolve_start_phase` in `lib/autonomous.ex` (`Pipeline.phase?/2`), and restore `bugfix_attempt` from the checkpoint into the loop in `FeatureRunner.run/2`

## Phase 8: Polish & cross-cutting

- [ ] T054 [P] Add an opt-in integration test `test/integration/bugfix_contract_test.exs` (`--include integration`) that runs the three real `speckit-bug-*` skills on a seeded fixture target and asserts every report parses; record the observed fields in `docs/harness-contract.md` (new "bug extension" section)
- [X] T055 [P] (Done during analyze remediation, before implementation.) Amend `.specify/memory/constitution.md` to 18.4.0: Principle V (bugfix gates, reassessment bounded below the review gate, never done without confirmed `verified`, `needs-human.md` for bugfix sessions) and the Development Workflow bullets (research R12), with the version line and the sync-impact comment in the file's existing style
- [X] T056 [P] Document: `docs/runbook.md` (starting a bugfix run, reading the four reports, reassessment and escalation reasons, resuming), `docs/workflow.md` (bugfix diagram), `docs/container.md` and `docs/enforcement.md` only where they name the phase list; add a "Bugfix workflow (feature 070)" section to `CLAUDE.md` in the file's existing style and update its schema note to v13 and "latest 070"
- [ ] T057 Run the full gate: `mise exec -- mix format --check-formatted`, `mise exec -- mix compile --warnings-as-errors`, `mise exec -- mix test`, then `mise exec -- mix test --cover` and confirm the pure modules (`Pipeline`, `Bugfix`, `BugReport`, `BugDir`, `BugfixOutcome`, `BugfixNote`) are above 90%
- [ ] T058 Walk `quickstart.md` sections 1 and 3 against a scratch target with the `bug` extension installed; record which scenarios passed, and any that could not be run, in the PR description

## Dependencies & execution order

- Phase 1 → Phase 2 → US1 → US2 → US3. US2 and US3 extend the runner code from US1 and T039/T044 share the `{:reassess, _}` handling, so keep that order.
- US4 needs only Phase 2 (T018, T019) and T033's option wiring; US5 needs US3 (it resumes a reassess boundary). US4 and US5 can proceed in parallel after US3.
- Inside Phase 2: T003 before T004; T005/T007/T009/T012/T016 (tests) before their implementations T006/T008/T010/T013/T017; T008 before T010; T011, T015, T018, T019, T020 are independent of each other.
- Polish after all stories.

## Parallel opportunities

- Phase 2 tests T003, T005, T007, T012, T016 and the independent edits T011, T015, T018, T019, T020 touch different files.
- In US1: T021, T023, T025, T027, T031, T032, T034, T036 are test files that can be written together; implementations T022/T024/T026/T028/T029/T030/T033/T035/T037 then follow in that order (T029 and T030 extend T028; T033 needs T026, T028, T029 and T030).
- US4 (T047–T050) and US5 (T051–T053) after US3.
- Polish T054 and T056 together (T055, the constitution amendment, is already done).

## Implementation strategy

- **MVP**: Phases 1–3 (US1). A bugfix run reaches done on attempt 1 and sdd is unchanged. Stop and validate with the parity sweep (T003) and quickstart section 1 before US2.
- **Safe to ship**: at every phase the workflow cannot end done without confirmed verification (SC-004). Until T044 a reassess escalates instead of looping, so US1–US2 are safe but not useful for a fix that needs a second attempt; release at US3 at the earliest (SC-008 needs the revert).
- **Then**: US4 and US5 in either order, then polish. The constitution is already at 18.4.0 (T055), so implementation does not conflict with it.
