---

description: "Task list for 072 — Bugfix Attempt Outcome Routing"
---

# Tasks: Bugfix Attempt Outcome Routing

**Input**: Design documents from `/specs/072-bugfix-attempt-routing/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R11), data-model.md, contracts/ (`bugfix-transitions.md`, `test-report-markers.md`, `operator-interface.md`), quickstart.md

**Tests**: INCLUDED. The plan's Quality & Test Discipline row and `quickstart.md` §1–§9 require them (new pure modules >90% coverage, parity sweep SC-005/SC-006). Write each story's tests first and watch them fail.

**Organization**: grouped by user story (US1 P1, US2 P2, US3 P3, US4 P3). Every command runs through mise: `mise exec -- mix …`. `warnings_as_errors` is on.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- **[Story]**: US1–US4; Setup, Foundational and Polish carry none
- Data-model citations are `data-model.md` + `Entity.field`; the canonical constraint lives there, not here

## Path Conventions

Single Elixir app: `lib/autonomous/…`, `test/autonomous/…`, `priv/prompts/`, `scripts/target_file.py`, `docs/`. Paths are repo-root relative.

---

## Phase 1: Setup

**Purpose**: baseline and shared test fixtures

- [X] T001 Run the 070/071 bugfix baseline and confirm green before any edit: `mise exec -- mix test test/autonomous/bugfix_test.exs test/autonomous/bug_report_test.exs test/autonomous/bugfix_outcome_test.exs test/autonomous/bugfix_note_test.exs test/autonomous/feature_runner_bugfix_test.exs test/autonomous/run_feature_phase_bugfix_test.exs`
- [X] T002 [P] Add re-fix report fixtures to `test/fixtures/bug_reports/` per `contracts/test-report-markers.md`: `test_only_new_test.md` (the r000020/105 replay example), `test_only_no_reassess_field.md`, `test_only_reassess_yes.md`, `test_only_regression_failed.md`, `test_only_unmarked_extra.md`, `test_only_missing_regression.md` (no regression row ⇒ not test-only)
- [X] T003 [P] Add deferral report fixtures to `test/fixtures/bug_reports/` per `contracts/test-report-markers.md`: `test_deferred_ci.md` (the r000021/106 replay example), `test_deferred_environment_docker.md` (multi-word subject `docker compose`), `test_deferred_environment_postgres.md` (the r000021 database case), `test_deferred_environment_lockfile.md`, `test_deferred_unknown_category.md`, `test_deferred_malformed.md`, `test_deferred_reproduction.md`, `test_only_and_deferred.md`

---

## Phase 2: Foundational (blocking prerequisites)

**Purpose**: store v14, the single cause wording, the report reader, and the two settings — every story needs these.

**⚠️ CRITICAL**: no story work starts before this phase is complete.

### Store v14 (FR-001, FR-020, FR-025)

- [X] T004 Store schema v13→v14 in `lib/autonomous/store/migrations.ex` (`current_version/0` → 14, `add_bugfix_routing_fields/0`: append `bugfix_outcomes`, `verify_after_merge` to `:speckit_feature_run` and `bugfix_refix` to `:speckit_checkpoint`, all `nil`), plus `lib/autonomous/store/schema.ex` and `lib/autonomous/store/records.ex` field additions per `data-model.md` (Attempt outcome.attempt/refix/route/cause/at, Re-fix count, Verify-after-merge annotation)
- [X] T005 [P] Migration test `test/autonomous/store/migration_v14_test.exs` (modelled on `migration_v13_test.exs`): v13 store migrates; `bugfix_outcomes: nil` reads `[]`, `verify_after_merge: nil`, checkpoint `bugfix_refix: nil` reads 0 (quickstart §5)
- [X] T006 `lib/autonomous/store/writer.ex` and `lib/autonomous/store/export.ex`: `record_phase_attempt/2` accepts optional `:bugfix_outcome` and `:verify_after_merge` payload keys written in the same transaction as the attempt row and checkpoint (as 021's `:advanced_with_findings`), checkpoint carries `bugfix_refix`; outcomes dedupe on `{attempt, refix}` per `data-model.md` Attempt outcome (Uniqueness); export emits the three fields and reads their absence from older exports. Depends on T004
- [X] T007 [P] Writer/export tests `test/autonomous/store/writer_bugfix_outcomes_test.exs` and additions to `test/autonomous/store/export_test.exs`: same-transaction write, replace-not-duplicate on re-written boundary, old-export import

### One wording (FR-002)

- [X] T008 `lib/autonomous/bugfix_outcome.ex` + `lib/autonomous/bugfix.ex` (type only): make `cause_text/1` public; render the new terms `{:test, result, unconfirmed, notes}` (notes `:not_owned`, `:refused`, `:refix_spent`) and `{:test_only, checks}` per `data-model.md` Cause terms; add `verify_after_merge_text/1`; a v13 3-tuple renders byte-identically; extend `Bugfix.cause()`
- [X] T009 [P] `test/autonomous/bugfix_outcome_test.exs`: every cause term text, 3-tuple unchanged, notes joined with `; `, `verify_after_merge_text/1`

### Report reader (FR-008, FR-015)

- [X] T010 `lib/autonomous/bug_report.ex` `parse_test/1`: add `verification.reassess` (`:yes | :no | :unknown`), per-check `fix_tests`, `deferral` (`nil | %{category, subject, reason} | {:malformed, raw}`) and `kind` per `data-model.md` Test report reading and the grammar in `contracts/test-report-markers.md`; deferral subject may contain spaces (trimmed, whitespace collapsed); absent/unreadable ⇒ absent; second deferral on a row ⇒ `{:malformed, _}`; `unconfirmed` computed exactly as 070
- [X] T011 [P] `test/autonomous/bug_report_test.exs`: parse every T002/T003 fixture; every 070 fixture still parses to the same 070 fields (regression guard)

### Settings plumbing (FR-010, FR-014)

- [X] T012 [P] `scripts/target_file.py`: `run.bugfix.max_refixes` (int 0–3) and `run.bugfix.accept_deferred` (bool), key-named violations, in `check` and `run-defaults` output; types and ranges per `data-model.md` Bugfix settings
- [X] T013 `lib/autonomous/bugfix.ex` (`default_max_refixes/0` = 1, `valid_max_refixes?/1`), `lib/autonomous/config.ex`, `lib/autonomous/run_defaults.ex`, `lib/autonomous/run_context.ex`, `lib/autonomous/setting_source.ex`: `bugfix_max_refixes` / `bugfix_accept_deferred` with the same precedence and source keys as `bugfix_max_attempts` (run option > checkpoint/record > file > default). Depends on T008 (same file `bugfix.ex`)
- [X] T014 `lib/autonomous.ex` and `lib/autonomous/report.ex`: accept `bugfix_max_refixes:` / `bugfix_accept_deferred:` on `run/1`, `run_spec/2`; record on a run holding a bugfix feature; refuse out-of-range at start as `{:preflight, [{:invalid_bugfix_max_refixes, v}]}` / `{:invalid_bugfix_accept_deferred, v}` rendered by `Report.format_reason/1`. Depends on T013
- [X] T015 [P] Settings surfaces: `lib/autonomous/web/run_defaults_view.ex`, `lib/autonomous/web/run_settings_view.ex` (both keys with `data-source`, only for a run holding a bugfix feature), `lib/autonomous/web/live/trigger_live.ex` ("Kind of work: bug fix" exposes both under their real names)
- [X] T016 [P] Settings tests: extend `test/autonomous/run_defaults_parity_test.exs` and `test/autonomous/target_file_py_test.exs` (`max_refixes = 4` and `accept_deferred = "yes"` refused by both validators with the same key-named reason, quickstart §7); preflight/render test in `test/autonomous/report_test.exs`; view tests under `test/autonomous/web/`

### Constitution (FR-024) — before any behaviour it permits

- [X] T053 [P] Constitution 19.0.0 in `.specify/memory/constitution.md`: Principle V bugfix paragraph — amend bullet 2's test-result clause and replace bullet 4 (of four), text drafted in `plan.md` Complexity Tracking — plus the Development Workflow gate bullet, version bump and Sync Impact note. Kept its ID; moved here from Polish so no US2/US3 commit contradicts a MUST in force

**Checkpoint**: v14 store, single wording, report reader, settings and constitution 19.0.0 exist; 070 behaviour unchanged. Stories can start.

---

## Phase 3: User Story 1 — See why each bugfix attempt ended (Priority: P1) 🎯 MVP

**Goal**: every ended attempt's cause is recorded durably and shown on the console, status report, log and PR body, using 070's routing unchanged.

**Independent Test**: bug fix whose attempt 1 review rejects and attempt 2 finishes: Run Detail, drawer, Mission Control show `attempt 2 · attempt 1 ended: review rejected the assessment: …`; `bugfix:` report line, one log line and the PR body list it; still shown after a store-backed console rebuild; a v13 record renders as before.

### Tests for User Story 1

- [X] T017 [P] [US1] Runner test `test/autonomous/feature_runner_bugfix_outcomes_test.exs`: review-reject, fix-reassess and test-partial boundaries each write one outcome (`route: :reassess`, exhausted ⇒ `:exhausted`) in the same transaction as the checkpoint; the log line is emitted once per transition via `ExUnit.CaptureLog` (FR-001, FR-005)
- [X] T018 [P] [US1] `test/autonomous/bugfix_note_test.exs` and `test/autonomous/report_test.exs`: PR `Earlier attempts:` list, `bugfix:` line with ` · attempt 1 ended: …` per outcome, exhausted lists every attempt (FR-004, FR-006, US1 AS5/AS6)
- [X] T019 [P] [US1] Console tests `test/autonomous/web/run_detail_bugfix_outcomes_test.exs`, `test/autonomous/web/mission_control_bugfix_test.exs`, plus a `ConsoleHydration` rebuild case (cause survives restart, US1 AS3) and a v13-fixture case rendering byte-identically (FR-007)

### Implementation for User Story 1

- [X] T020 [US1] `lib/autonomous/feature_runner.ex`: in the existing `reassess/6` / exhausted handling write `%{attempt, refix: 0, route, cause, at}` into the boundary transaction (via T006 payload), reset `bugfix_refix: 0` on the next attempt checkpoint, and `Logger.info("bugfix #{id}: attempt #{n} ended (#{route}): #{BugfixOutcome.cause_text(cause)}")` after the write (R11)
- [X] T021 [P] [US1] `lib/autonomous/bugfix_note.ex`: PR `Earlier attempts:` list and `report_line/2` with outcomes, text only via `BugfixOutcome.cause_text/1`
- [X] T022 [US1] `lib/autonomous/report.ex` (`bugfix:` line extended per `contracts/operator-interface.md`) and `lib/autonomous.ex` (pass outcomes into the `bugfix_note` context). Depends on T021
- [X] T023 [P] [US1] `lib/autonomous/console_hydration.ex` and `lib/autonomous/console_read_model.ex`: carry `bugfix_outcomes` and `bugfix_refix` from the store; pre-v14 `nil` ⇒ `[]`
- [X] T024 [US1] Console rendering, one wording: `lib/autonomous/web/components/core_components.ex` (`bugfix_sublabel` latest `refix == 0` cause, `.cell-truncate`), `lib/autonomous/web/components/feature_drawer.ex`, `lib/autonomous/web/live/mission_control_live.ex`, `lib/autonomous/web/live/run_detail_live.ex` (`data-bugfix-outcomes` list, one `<li data-attempt data-refix data-route>` per outcome). Mono for checks/paths, sans for cause; no new token. Depends on T023
- [X] T025 [US1] Run `mix test test/autonomous/design_contract_test.exs` — no literal, token or inline-style violation from T024

**Checkpoint**: US1 works alone (MVP). 070 routing untouched.

---

## Phase 4: User Story 2 — Failure in the fix's own new test goes back to fix (Priority: P2)

**Goal**: a test report whose only non-passing checks are tests the fix added or changed, confirmed from git, with `Reassess: no`, re-runs `fix` in the same attempt with no revert, bounded by `run.bugfix.max_refixes`.

**Independent Test**: scripted run `assess → review → fix → test(test_only_new_test) → fix → test(verified)`: fifth session is `fix`, no revert commit, `test.refix-1.md` committed, feature `:done` in attempt 1 (quickstart §2).

### Tests for User Story 2

- [X] T026 [P] [US2] `test/autonomous/bugfix_route_test.exs`: `test_only?/2` with `deferred = []` (conditions 1–4 of `contracts/bugfix-transitions.md`; a missing reproduction or regression row ⇒ false, `test_only_missing_regression.md`), `owned/2` ok/not_owned/no-file, `failing_checks/1`
- [X] T027 [P] [US2] `test/autonomous/bugfix_test.exs`: row 10a, row 11 notes (`not_owned`, `refix_spent`), parity sweep — `max_refixes: 0, accept_deferred: false` equals 070 for every 070 fixture **and every 072 marker fixture**, row 11 cause the 070 3-tuple with no `refix_spent` note (SC-005, FR-010); property: re-fixes of one attempt never exceed the bound
- [X] T028 [P] [US2] `test/autonomous/feature_runner_bugfix_refix_test.exs` with FakeAcp scripts from quickstart §2: happy path (SC-002), file not in changes ⇒ 070 routing + `not_owned` note, `max_refixes: 0` ⇒ 070, second test-only with bound 1 ⇒ reassess with `refix_spent`, drain at the re-fix boundary ⇒ `{:halted, :superseded}` with no counter consumed, resume at the re-fix `fix` with `max_refixes − k` left (FR-012)
- [X] T029 [P] [US2] `test/autonomous/bug_dir_test.exs` (`archive_names/3`), `test/autonomous/run_feature_phase_bugfix_test.exs` (re-fix evidence block, `clear_reports` still clears the canonical names), `test/autonomous/prompts_test.exs` (new fragments present only when `max_refixes > 0`; byte-identical to 071 at `0`; sdd unchanged)

### Implementation for User Story 2

- [X] T030 [P] [US2] `lib/autonomous/bugfix_route.ex` (pure `test_only?/2` taking the report and the `deferred` list — `[]` until US3 — `owned/2`, `failing_checks/1`) per R3 and `contracts/bugfix-transitions.md`
- [X] T031 [P] [US2] `lib/autonomous/bugfix_route/scan.ex` (edge): attempt change set = `Worktree.changed_paths(repo, branch, fork_point)` minus kept prefixes (`.specify/bugs/`, bug report file, attachments dir)
- [X] T032 [US2] `lib/autonomous/bugfix.ex`: row 10a `{:refix, {:test_only, checks}}` ahead of row 11 using `signals.bugfix_route.refix_left` and `owned`; row 11 notes (`refix_spent` only when `max_refixes > 0`); `bugfix_route` carries `max_refixes`; absent signals ⇒ `%{refix_left: 0, max_refixes: 0, accept_deferred: false}` (R1). Depends on T030
- [X] T033 [P] [US2] `lib/autonomous/bug_dir.ex`: `archive_names/3` → `fix.refix-<k>.md`, `test.refix-<k>.md` (R5); `clear_from/3` unchanged
- [X] T034 [P] [US2] Prompt fragments `priv/prompts/bug_test_markers.md`, `priv/prompts/bug_fix_tests.md`, `priv/prompts/bug_refix.md` (wording matches the grammar in `contracts/test-report-markers.md`; FR-013), placed before `session_budget.md`
- [X] T035 [US2] `lib/autonomous/phase_request.ex`: append the T034 fragments — `bug_test_markers` to `test` and `bug_fix_tests` to `fix` when `max_refixes > 0`, `bug_refix` to a `fix` with `bugfix_refix > 0`; nothing when the bound is 0. Depends on T034
- [X] T036 [US2] Thread `bugfix_refix`: `lib/autonomous/feature_agent.ex` schema, `lib/autonomous/actions/init_feature.ex`, `lib/autonomous/actions/run_feature_phase.ex` (`"phase.run"` params, `step_opts`, `owned` signal via T031 (skipped when `max_refixes == 0`), re-fix evidence naming `test.refix-<k>.md`)
- [X] T037 [US2] `lib/autonomous/feature_runner.ex` `{:refix, cause}` handling per `contracts/bugfix-transitions.md`: boundary commit, archive + commit (`{:failed, {:commit_failed, _}}` on git failure), no revert, one-transaction outcome `route: :refix` + checkpoint `{phase: :fix, bugfix_attempt: n, bugfix_refix: k}`, log line, `Workers.drain_requested?/0` ⇒ `{:halted, :superseded}`, recurse at `:fix`. Build `bugfix_route` from `step_opts`. Depends on T032, T033, T036, T020
- [X] T038 [US2] `lib/autonomous.ex`: resume / `continue_run/1` restart at the re-fix `fix` from the checkpoint's `bugfix_refix`; a re-fix cause text appears in Run Detail through T024 (US2 AS5) — add one case to `test/autonomous/web/run_detail_bugfix_outcomes_test.exs`

**Checkpoint**: US1 + US2 work; SC-002 holds.

---

## Phase 5: User Story 3 — Verify after merge (Priority: P3)

**Goal**: opt-in (`run.bugfix.accept_deferred`, default off): reproduction and regression pass in session, every other non-passing check is an accepted deferral ⇒ `:done` with a verify-after-merge annotation.

**Independent Test**: setting on + `test_deferred_ci.md` ⇒ `:done`, reason `{:done, :verify_after_merge}`, checklist in report, Run Detail, PR body; setting off ⇒ exactly 070 (quickstart §3).

### Tests for User Story 3

- [X] T039 [P] [US3] `test/autonomous/deferral_guard_test.exs`: categories, `docker` on ⇒ every `environment` deferral refused `{:declared_capability, :docker}` (`postgres`, `docker compose`), `Capability.match/2` refusal for another declared capability that is on, multi-word alias match, dependency refusal, `:no_subject`, `:unknown_category`; zero acceptance of a provided environment (SC-004)
- [X] T040 [P] [US3] `test/autonomous/bugfix_test.exs` (extend): row 10b with `deferrable?` conditions 1–3, a deferral on reproduction/regression counts as not run, row precedence 10a before 10b (clarify Q4), only rows 10 and 10b return `{:done, _}`, off ⇒ 070
- [X] T041 [P] [US3] `test/autonomous/feature_runner_bugfix_deferred_test.exs` (quickstart §3): done + annotation, default off ⇒ 070 outcome, docker-declared refusal for `test_deferred_environment_docker.md` and `test_deferred_environment_postgres.md` (test seam `:capabilities`; postgres accepted with docker off), committed `poetry.lock` refusal, `test_only_and_deferred.md` re-fixes first
- [X] T042 [P] [US3] `test/autonomous/bugfix_note_test.exs` / `test/autonomous/report_test.exs` / `test/autonomous/web/run_detail_bugfix_outcomes_test.exs`: `### Verify after merge` PR checklist, `done — verify after merge (<n> checks)`, `data-verify-after-merge` block, status stays `done`; prompts test for `bug_test_deferred.md` only when `accept_deferred` is on

### Implementation for User Story 3

- [X] T043 [P] [US3] `lib/autonomous/deferral_guard.ex` (pure `accept/3`: `docker` on ⇒ refuse every `environment` deferral first; then `Capability.match/2`; then dependency hits — capability knowledge only through the 067 `Capabilities`/`Capability` modules, no second list — FR-017, R4)
- [X] T044 [P] [US3] `lib/autonomous/deferral_guard/scan.ex` (edge): tracked manifest/lockfile subject search over declared manager `files` (`DeclaredEnvironment.Manager.files`) and the fixed manifest-name list in R4; case-insensitive whole-word match; reads tracked files only
- [X] T045 [US3] `lib/autonomous/bugfix.ex`: row 10b `{:done, {:verify_after_merge, accepted}}` between 10a and 11, `deferrable?`, row 11 `refused` notes; pass the `deferred` signal into `BugfixRoute.test_only?/2` so accepted deferrals are subtracted (clarify Q4, `test_only_and_deferred.md`) — extend `test/autonomous/bugfix_route_test.exs` with a non-empty `deferred` case. Depends on T043, T032 (same file) and T030
- [X] T046 [P] [US3] `priv/prompts/bug_test_deferred.md` (categories, `[deferred: …]`, use declared capabilities and install from the committed lockfile before deferring, reproduction/regression never deferred, and with the container engine on an `environment` deferral is never accepted — bring the service up through the engine) and `lib/autonomous/phase_request.ex` append to `test` only when `accept_deferred` is on and list the capabilities that are on via the existing capability note (FR-018). Depends on T035 (same file)
- [X] T047 [US3] `lib/autonomous/actions/run_feature_phase.ex`: build the `deferred` signal via T043/T044 using the declared capabilities (067) when `accept_deferred`. Depends on T036
- [X] T048 [US3] `lib/autonomous/feature_runner.ex`: `{:done, {:verify_after_merge, accepted}}` as the done path plus the `verify_after_merge` annotation `%{attempt, checks, at}` in the boundary transaction, terminal reason `{:done, :verify_after_merge}`, status `:done`. Depends on T045, T037
- [X] T049 [US3] Surfaces: `lib/autonomous/bugfix_note.ex` (`### Verify after merge` checklist), `lib/autonomous/report.ex` (terminal reason and `bugfix:` line `done, verify after merge: …`), `lib/autonomous/web/live/run_detail_live.ex` (`data-verify-after-merge`: check mono, category mono, reason sans), `lib/autonomous/console_hydration.ex` / `console_read_model.ex` carry `verify_after_merge`; wording via `BugfixOutcome.verify_after_merge_text/1`. Depends on T048
- [X] T050 [US3] Re-run `mix test test/autonomous/design_contract_test.exs` after T049

**Checkpoint**: US1–US3 work; SC-003 and SC-004 hold.

---

## Phase 6: User Story 4 — Predictable guidance scoping (Priority: P3)

**Goal**: guidance reaches only the resumed phase's sessions in the resumed attempt (plus that attempt's re-fix `fix` when resumed at `test`); never a later attempt.

**Independent Test**: resume at `test` of attempt 1 with `:prompt`; attempt 1 `test` and re-fix `fix` get it, no attempt-2 session does (quickstart §6).

- [X] T051 [P] [US4] `test/autonomous/run_feature_phase_bugfix_test.exs` (guidance scoping cases: resumed at `test`, resumed at `fix`, attempt 2 sessions receive nothing) and confirm existing sdd resume tests unchanged
- [X] T052 [US4] `lib/autonomous/feature_agent.ex`, `lib/autonomous/actions/init_feature.ex`, `lib/autonomous/actions/run_feature_phase.ex`: `resume_attempt` agent state from the resumed checkpoint's `bugfix_attempt` (nil for sdd); `resume_prompt_for/3` delivers iff `attempt == resume_attempt` and (`phase == resume_phase` or `resume_phase == :test and phase == :fix and bugfix_refix > 0`) (R7, FR-022). Depends on T036

**Checkpoint**: all four stories complete.

---

## Phase 7: Polish & Cross-Cutting

- [X] T054 [P] `docs/runbook.md` (re-fix, verify after merge, the FR-022 guidance rule text from `contracts/operator-interface.md`, settings) and `docs/workflow.md` (transition rows 10a/10b)
- [X] T055 [P] `CLAUDE.md`: add a "Bugfix attempt routing (feature 072)" section after 071 (schema **v14**, constitution 19.0.0, new modules, settings, guards); update the schema note near the top
- [X] T056 [P] `test/integration/bugfix_contract_test.exs`: opt-in probe that a real `test` session writes `Reassess` and `[fix-test: …]` in parseable form (quickstart §9)
- [X] T057 Parity sweep SC-006: spec-driven transitions, prompts, records and surfaces byte-identical (`test/autonomous/prompts_test.exs`, `conversation_golden_071_test`, pipeline tests), pre-v14 records render unchanged
- [X] T058 `mise exec -- mix format --check-formatted` and `mise exec -- mix compile --warnings-as-errors`
- [X] T059 Full suite `mise exec -- mix test` and walk `quickstart.md` §1–§8; fix regressions

---

## Dependencies & Execution Order

### Phase dependencies

- **Setup (1)** → **Foundational (2)** → stories. Foundational blocks everything, including T053 (constitution 19.0.0), which must land before US2/US3 code.
- **US1** needs T004–T009 and T013. **US2** needs Foundational and T020 (outcome writes) but not the console from T023/T024 beyond T038's one test case. **US3** needs Foundational and shares `bugfix.ex`, `phase_request.ex`, `run_feature_phase.ex`, `feature_runner.ex` with US2, so run US3 after US2. **US4** needs T036.
- **Polish** last.

### Within foundational

T004 → T006; T008 → T013 → T014; T010 independent of T008.

### Story order

P1 US1 → P2 US2 → P3 US3 → P3 US4 (US4 can start once T036 lands, in parallel with US3's non-shared files).

### Parallel opportunities

- T002, T003 together. T005, T007, T009, T011, T012, T015, T016, T053 each [P] once their sources exist.
- US1 tests T017–T019 together; T021 and T023 together.
- US2 tests T026–T029 together; T030, T031, T033, T034 together.
- US3 tests T039–T042 together; T043, T044, T046 together.
- Polish T054–T056 together.

### Parallel example: User Story 2

```bash
Task: "test/autonomous/bugfix_route_test.exs — test_only?/owned/failing_checks"
Task: "test/autonomous/feature_runner_bugfix_refix_test.exs — quickstart §2 scenarios"
Task: "lib/autonomous/bugfix_route.ex — pure re-fix signal"
Task: "lib/autonomous/bug_dir.ex — archive_names/3"
Task: "priv/prompts/bug_refix.md, bug_fix_tests.md, bug_test_markers.md"
```

---

## Implementation Strategy

### MVP first (US1 only)

1. Phase 1 → Phase 2 (store v14, wording, reader, settings, constitution 19.0.0).
2. Phase 3 (US1). **Stop and validate** quickstart §4–§5: every cause visible, survives restart, pre-v14 unchanged. Shippable alone — 070 routing is untouched.

### Incremental delivery

1. + US2 (re-fix) → quickstart §2. Cheapest observed failure removed.
2. + US3 (opt-in verify after merge) → quickstart §3. Ships default-off.
3. + US4 (guidance rule) → quickstart §6.
4. Polish: docs, parity sweep, full suite (constitution 19.0.0 already landed in Foundational).

### Notes

- Re-fix bound 0 and `accept_deferred` false must reproduce 070 for every report, prompt and record; guard it in T027, T029, T057.
- Never infer a marker from prose; absent means absent (Principle II).
- Commit after each task or logical group; `rtk git …` per the global convention.
