# Tasks: Drain is honoured at every retry

**Input**: Design documents from `/specs/069-drain-on-retry/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/, quickstart.md

**Tests**: Requested by the spec (SC-003, SC-004, FR-009); written before the code they cover.

**Organization**: By user story. US1 and US2 share `lib/autonomous/chunking.ex`, so they run in order.

## Phase 1: Setup

- [X] T001 Confirm the baseline: run `mise exec -- mix test test/autonomous/chunking_test.exs test/autonomous/phase_step_test.exs test/autonomous/analyze_runner_test.exs test/autonomous/chunk_runner_test.exs test/autonomous/feature_runner_test.exs test/autonomous/session_retry_test.exs test/autonomous/remediation_test.exs test/autonomous/supersession_drain_test.exs` and record the result

## Phase 2: Foundational

No blocking prerequisite: every signal and reason this feature uses exists already (data-model.md).

## Phase 3: User Story 1 — Superseding a run whose implement sessions keep timing out (P1) 🎯 MVP

**Goal**: With a drain pending, the chunk loop starts no session after an exhausted, transient-error or first-backgrounded session.

**Independent test**: `mise exec -- mix test test/autonomous/chunking_test.exs test/autonomous/chunk_runner_test.exs`

- [X] T002 [US1] Replace the test "does not fire mid-scope (an exhaustion continuation ignores it)" in `test/autonomous/chunking_test.exs` with halt tests per contracts/chunking-drain.md: `:exhausted` with progress, `:exhausted` without progress below the limit, transient `:error`, first backgrounding; each for `{:task_phase, _}`, `{:sweep, _}` and `:whole_list`; assert `{:halted, :superseded, s}` with `sessions_used`/`attempt` unchanged (data-model.md `ChunkState`)
- [X] T003 [US1] In `lib/autonomous/chunking.ex`, pass `drain?` into `continue/3` → `continue_dispatch/2` (order: ceiling, drain, dispatch) and into `background_retry/3` (order: already retried, ceiling, drain, dispatch); update the row comments and the row-7 comment in `decide_next/3`
- [X] T004 [US1] Add a `ChunkRunner` test in `test/autonomous/chunk_runner_test.exs`: a FakeAcp chunk session that ends exhausted while a drain is requested (`Workers` drain table for the runner process) is followed by no second session, and the step ends `terminal_reason: {:halted, :superseded}`
- [X] T005 [US1] Add a drain-bound test in `test/autonomous/supersession_drain_test.exs`: a worker whose current session ends exhausted with a drain pending lets `Workers.drain/1` return `:ok` within the bound (FR-008)

## Phase 4: User Story 2 — Real failures still win over the drain (P1)

**Goal**: Every named failure keeps its reason with a drain pending.

**Independent test**: `mise exec -- mix test test/autonomous/chunking_test.exs`

- [X] T006 [US2] Add failure-wins tests in `test/autonomous/chunking_test.exs` with `drain?: true`: branch drift, session death, missing dependency, second backgrounding, non-transient error, no-progress limit reached, ceiling reached on a continuation and on a background retry (SC-004)
- [X] T007 [US2] Add a no-drain parity test in `test/autonomous/chunking_test.exs`: a sweep over outcome × progress × transient × backgrounded × ceiling-reached × limit-reached where `drain?: false` gives the same decision as the key absent, and no `{:halted, _, _}` appears (FR-003)
- [X] T008 [US2] Fix `lib/autonomous/chunking.ex` if T006–T007 fail; otherwise no change

## Phase 5: User Story 3 — Resuming after the drain continues the interrupted work (P2)

**Goal**: A feature halted mid-task-phase resumes at that task phase.

**Independent test**: `mise exec -- mix test test/autonomous/chunk_runner_test.exs`

- [X] T009 [US3] Add a `ChunkRunner` resume test in `test/autonomous/chunk_runner_test.exs`: after a drain halt during task phase N (checkpoint without `implement_chunk`, research R5), a new run's first dispatch is `{:task_phase, N}`, and the tasks checked off before stay checked
- [X] T010 [US3] Fix `lib/autonomous/chunk_runner.ex` resume resolution only if T009 fails

## Phase 6: User Story 4 — Phase-level retries honour the drain too (P2)

**Goal**: No phase, analyze or pre-phase-remediation retry starts with a drain pending.

**Independent test**: `mise exec -- mix test test/autonomous/phase_step_test.exs test/autonomous/analyze_runner_test.exs test/autonomous/feature_runner_test.exs`

- [X] T011 [P] [US4] Add tests in `test/autonomous/phase_step_test.exs`: with a drain pending, a transient failure, a backgrounded command, outstanding work and an unfilled template each run one session only and return `terminal_reason: {:halted, :superseded}`; drift, missing dependency and death keep today's result and set no terminal reason (contracts/phase-retry-drain.md)
- [X] T012 [US4] In `lib/autonomous/phase_step.ex` `run_with_retry/11`, when `retry_reason/1` returns a reason and `Workers.drain_requested?/0` is true, log one info line and return the agent with `state.terminal_reason = {:halted, :superseded}`
- [X] T013 [P] [US4] Add tests in `test/autonomous/analyze_runner_test.exs`: an analyze run (first and re-analyze) halted by the drain in `PhaseStep` ends `{:halted, :superseded}` without calling the gate or a remediation
- [X] T014 [US4] In `lib/autonomous/analyze_runner.ex`, after each `PhaseStep.run/4` analyze call, pass a `{:halted, :superseded}` terminal reason straight to `halt/4` before `Remediation.next/2`
- [X] T015 [P] [US4] Add tests in `test/autonomous/feature_runner_test.exs`: a non-implement phase halted by the drain records the checkpoint at that phase and exits drained; a resume runs that phase again; a pre-phase remediation with a drain pending starts no transient retry and no target phase (FR-011); in each case the worker announces exactly one session (`Workers.session_started/1`), so the drain bound of that session holds (FR-008)
- [X] T016 [US4] In `lib/autonomous/feature_runner.ex`, gate the transient branch of `remediation_with_retry/8` on `not Workers.drain_requested?()`, and make `maybe_run_remediation/6` return a drain halt (success or suppressed transient retry) that the caller maps to `{:halted, :superseded, agent}`; missing dependency and genuine error keep `remediation_terminal/1`
- [X] T017 [P] [US4] Add pinning tests: `test/autonomous/session_retry_test.exs` (death + `drain?: true` ⇒ `:accept`) and `test/autonomous/remediation_test.exs` (`drain?: true` ⇒ `{:halted, :superseded, _}` after the error rows), only where not already asserted (FR-009)

## Phase 7: Polish & Cross-Cutting

- [X] T018 [P] Amend `specs/015-implement-phase-chunking/contracts/chunking.md` §2 notes and `specs/026-drain-superseded-runner/data-model.md` "Signal extensions" with the 069 drain rows (FR-010), pointing to `specs/069-drain-on-retry/contracts/chunking-drain.md`
- [X] T019 [P] Update the drain section of `docs/runbook.md`: a drain stops at the end of the current session, including a timed-out or retried one
- [X] T020 [P] Add a "Drain on every retry (feature 069)" section to `CLAUDE.md`
- [X] T021 Run `mise exec -- mix format --check-formatted` and `mise exec -- mix compile --warnings-as-errors`
- [X] T022 Run the full suite `mise exec -- mix test` and compare with T001

## Dependencies

- T001 first. US1 (T002–T005) → US2 (T006–T008), same file. US3 (T009–T010) after US1.
- US4 (T011–T017) is independent of US1–US3 (different files) and can run in parallel with them.
- Polish after all stories.

## Parallel examples

- After T001: T002 (US1) alongside T011, T013, T015, T017 (US4 tests, different files).
- Polish: T018, T019, T020 together.

## Implementation strategy

MVP = US1 (T002–T005): it closes the incident in issue #90. US2 proves it did not hide failures.
US3 and US4 complete the issue's acceptance list.
