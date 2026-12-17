---

description: "Task list for feature 068: session environment isolation"
---

# Tasks: Session environment isolation

**Input**: Design documents from `/specs/068-session-env-isolation/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/session-launch-env.md, quickstart.md

**Tests**: Requested. FR-008 and US3 require a guard in the default suite, and SC-005 requires a regression proof. Test tasks come before implementation inside each story.

**Organization**: Grouped by user story. Run tests with `mise exec -- mix test ...` (never plain `mix`).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1, US2, US3 (maps to spec.md)

## Phase 1: Setup

**Purpose**: Confirm the baseline before any change.

- [X] T001 Run `mise exec -- mix test` on branch `068-session-env-isolation` and record that the suite is green (baseline for SC-004)
- [X] T002 [P] Re-read `lib/autonomous/phase_request.ex` (`session_env/1`, `put_path/1`, `build/3`, `build_remediation/3`, `build_init/1`) and `lib/autonomous/session_request.ex` to confirm the single build site (research R5)

---

## Phase 2: Foundational (blocking prerequisites)

**Purpose**: The pure list and overlay that every story reads.

**⚠️ CRITICAL**: No user story work starts until this phase is complete.

- [X] T003 [P] Write unit tests in `test/autonomous/session_env_test.exs`: `names/0` and `prefixes/0` content per `data-model.md` `OrchestratorEnv list.names/0` and `OrchestratorEnv list.prefixes/0`; `orchestrator_only?/1`; `overlay/2` maps each list name to `false`, keeps a declared value, keeps a declared empty string as `""`, also removes extra `RELEASE_*` names given in `vm_names`; invariants (list disjoint from `MIX_HOME`, `HEX_HOME`, `PATH`, `MISE_*`, every `Autonomous.Capability` variable, the `AUTONOMOUS_REGISTRY_TOKEN_` prefix, `HarnessCatalog` credential names, `ShellTimeouts` names; every name matches `^[A-Z_][A-Z0-9_]*$`). Tests must fail first.
- [X] T004 Create `lib/autonomous/session_env.ex`: pure module with `names/0`, `prefixes/0`, `orchestrator_only?/1` and `overlay/2` as specified in `data-model.md` (`OrchestratorEnv list`, `Isolation overlay`); add `declared/0` edge reader (manager `env` from `DeclaredEnvironment.current/0` plus volume `env` from `AppliedVolumes.current/0`; an error from either source gives `[]`, research R3). Make T003 pass.
- [X] T005 [P] Change the type of `SessionRequest.env` (`data-model.md` `Session launch environment`) from `%{String.t() => String.t()}` to `%{String.t() => String.t() | false}` in `lib/autonomous/session_request.ex`, including any validation and typespec; confirm `lib/autonomous/harness.ex` `v3_request/1` passes the map through unchanged and still sends `env_mode: :overlay` (contract C3)

**Checkpoint**: `SessionEnv` exists and is tested; `SessionRequest.env` accepts `false`.

---

## Phase 3: User Story 1 - Target sessions run in the target's own build environment (Priority: P1) 🎯 MVP

**Goal**: No session kind receives an orchestrator-only variable when the target declares none.

**Independent Test**: With `FakeAcp.last_env/0`, every session kind's received environment lacks `MIX_ENV`, `MIX_ARCHIVES`, `PHX_SERVER`, `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME` and `RELEASE_*` (quickstart §1, §3).

### Tests for User Story 1

- [X] T006 [US1] Write the isolation guard `test/autonomous/session_env_isolation_test.exs` (`async: false`): take the baseline from a raw `SessionRequest.new!(env: %{}, …)` through `PhaseSession.run/3` and record `FakeAcp.last_env/0` (research R6); assert the baseline holds `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME` (no vacuous pass); for each kind (`build(:plan)`, `build(:implement)` with chunk options, `build_remediation` for remediation and auto-remediation, `build(:describe)`, `build_init`) assert no baseline name on the list is received. Pin `:repo` and `cwd` to `tmp_dir`. Failure message names variable and kind, as in contract C6 (`MIX_ENV reached the :remediation session (not declared by the fixture)`). Add one case for `RELEASE_*`, which the host baseline does not hold: build each kind with a fixture `RELEASE_*` name in the VM-name input (the `vm_names` seam of `SessionEnv.overlay/2`, exposed for tests through the `PhaseRequest` option `:vm_env_names`, see T007) and assert the request `env` maps it to `false` (US1 scenario 2, SC-002). Tests must fail first.

### Implementation for User Story 1

- [X] T007 [US1] In `lib/autonomous/phase_request.ex` `session_env/1`, merge `SessionEnv.overlay(Map.keys(System.get_env()), declared)` after `put_path/1`; read `declared` from the new `:declared_env` option, defaulting to `SessionEnv.declared/0`, and the VM names from the new `:vm_env_names` option, defaulting to `Map.keys(System.get_env())` (test seam for T006's `RELEASE_*` case); update the moduledoc sentence about `SessionRequest.env` with the 068 exclusion (plan note 2). Makes T006 pass.
- [X] T008 [US1] Re-check existing assertions that may depend on the exact env map: `test/autonomous/phase_request_test.exs` (around line 446, `off.env == base.env`), `test/autonomous/harness_request_test.exs` (around line 43), and any test asserting an exact env key set; add the overlay keys where needed without changing intent (plan note 3)
- [X] T009 [US1] Run `mise exec -- mix test test/autonomous/session_env_test.exs test/autonomous/session_env_isolation_test.exs test/autonomous/phase_request_test.exs test/autonomous/harness_request_test.exs` and fix failures

**Checkpoint**: US1 works alone. Orchestrator-only variables no longer reach any session kind.

---

## Phase 4: User Story 2 - What the target declares still wins (Priority: P1)

**Goal**: A declared `MIX_ENV` (or other declarable list name) arrives with the declared value; everything else is inherited unchanged.

**Independent Test**: With `declared_env: [{"MIX_ENV", "test"}]` every session kind receives `MIX_ENV=test`; `target_file.py check` accepts `MIX_ENV` in a manager and a volume `env` (quickstart §1, §5).

### Tests for User Story 2

- [X] T010 [P] [US2] Update `test/autonomous/volumes_py_test.exs` "reserved variables, every class": drop `MIX_ENV` from the refused set, add a positive `MIX_ENV` case, keep `RELEASE_COOKIE` and `PHX_SERVER` refused with the same reason text (contract C5). Must fail first.
- [X] T011 [P] [US2] Add to `test/autonomous/target_file_py_test.exs` a case where a manager `env` and a `[[volume]]` `env` declare `MIX_ENV` and `check` passes; `RELEASE_*` and `PHX_SERVER` still refused. Must fail first.
- [X] T012 [US2] Extend `test/autonomous/session_env_isolation_test.exs` with the declared case: `declared_env: [{"MIX_ENV", "test"}]` gives `MIX_ENV=test` in every kind; a declared `""` arrives as `""`; a non-list inherited variable (`HOME`) and the shell limits and prefixed `PATH` stay unchanged (FR-003, FR-004, contract C2)

### Implementation for User Story 2

- [X] T013 [US2] Remove `MIX_ENV` from `RESERVED_VARIABLES` in `scripts/volumes.py`; keep the `RELEASE_` prefix and `PHX_SERVER` reserved (research R4). Makes T010 and T011 pass.
- [X] T014 [US2] Run `mise exec -- mix test test/autonomous/volumes_py_test.exs test/autonomous/target_file_py_test.exs test/autonomous/session_env_isolation_test.exs`

**Checkpoint**: US1 and US2 both work. Declared values win; reserved names stay refused.

---

## Phase 5: User Story 3 - A regression is caught before release (Priority: P2)

**Goal**: A reintroduced leak fails the default suite and names variable and kind.

**Independent Test**: Make `SessionEnv.overlay/2` return `%{}`; the guard fails naming `ROOTDIR` (or `MIX_ENV` in the container) and the kind (quickstart §2).

- [X] T015 [US3] Update the moduledoc of `test/autonomous/session_env_inheritance_test.exs` to note 068 (container env is inherited except the `SessionEnv` list); keep every expectation unchanged (SC-004)
- [X] T016 [US3] Prove the guard (SC-005): temporarily make `SessionEnv.overlay/2` return `%{}`, run `mise exec -- mix test test/autonomous/session_env_isolation_test.exs`, confirm the failure names variable and session kind, then revert the change
- [X] T017 [US3] Confirm the guard also covers `MIX_ENV`, `MIX_ARCHIVES` and `PHX_SERVER` in the `dev:test` container: run `scripts/autonomous test` (quickstart §1 last paragraph; US1 scenario 4). If docker is unavailable, record that this step was skipped.

**Checkpoint**: All stories work. The guard is proven to catch a leak.

---

## Phase 6: Polish & Cross-Cutting Concerns

- [X] T018 [P] Document in `docs/container.md`: sessions do not inherit the orchestrator's runtime variables, the list (`MIX_ENV`, `MIX_ARCHIVES`, `PHX_SERVER`, `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME`, `RELEASE_*`), and how a target declares one (manager or volume `env`; `RELEASE_*` and `PHX_SERVER` stay reserved) (FR-009)
- [X] T019 [P] Document the same exclusion in `docs/enforcement.md` and `docs/runbook.md` (FR-009); note the `AUTONOMOUS_*` and toolchain-default follow-up as out of scope
- [X] T020 [P] Add a "Session environment isolation (feature 068)" section to `CLAUDE.md` (list, overlay via `false`, `PhaseRequest.session_env/1` single site, `MIX_ENV` un-reserved, guard test, schema stays v12) update the `Harness boundary` env note if it says sessions inherit everything, and fix the feature 041 section sentence "Sessions inherit the container env untouched, except the four publishing variables" (CLAUDE.md:160) so it names the 068 exclusion
- [X] T021 Amend `.specify/memory/constitution.md` to 18.3.0 (MINOR): Principle III fixed-environment bullet names the exclusion of orchestrator runtime variables; update the Sync Impact Report
- [X] T022 [P] Note in `docs/harness-contract.md` that a `false` value in `SessionRequest.env` unsets the variable under `env_mode: :overlay` (research R1)
- [X] T023 Run the full suite `mise exec -- mix compile --warnings-as-errors` then `mise exec -- mix test` and `mise exec -- mix format --check-formatted`; all green (SC-004)
- [X] T024 Run the quickstart live checks if a container is available (§3 dev console, §4 release incl. `rpc`, §5 declared value); otherwise state in the final report that they were not run (Ran §4 release and §5 declared value on a fixture via a stub agent that dumps its environ; §3 dev console not run.)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (1)**: none
- **Foundational (2)**: after Setup; blocks all stories
- **US1 (3)**: after Foundational
- **US2 (4)**: after Foundational; T012 extends the file created in T006, so run it after US1 (T013 is independent of US1)
- **US3 (5)**: after US1 (needs the guard and the overlay)
- **Polish (6)**: after all stories

### Within each story

- Tests first, confirm failure, then implement.
- T004 before T007; T005 before T007; T007 before T008.

### Parallel Opportunities

- T002 with T001
- T003 with T005 (T004 follows T003)
- T010 with T011; T013 can run in parallel with US1 work
- T018, T019, T020, T022 together

## Parallel Example: Foundational

```text
Task: "Unit tests in test/autonomous/session_env_test.exs"          (T003)
Task: "SessionRequest.env type change in lib/autonomous/session_request.ex"  (T005)
```

## Implementation Strategy

### MVP First (US1 only)

1. Phase 1 and Phase 2
2. Phase 3 (US1): the leak is closed for every session kind
3. Stop and validate: T009 green, quickstart §3 if a container is available

### Incremental Delivery

1. Add US2: declared values and the `volumes.py` rule change
2. Add US3: regression proof and inheritance-test note
3. Polish: docs, constitution 18.3.0, full suite

## Notes

- No store change, schema stays v12. No console change.
- Out of scope: `AUTONOMOUS_*` variables, toolchain defaults (`MIX_HOME`, `HEX_HOME`, `MISE_*`), helper commands (git, `gh`, `target_*` scripts).
- Do not commit without being asked.
