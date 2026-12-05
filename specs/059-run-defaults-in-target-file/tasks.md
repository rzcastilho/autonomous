---

description: "Task list for 059 run defaults in the target file"
---

# Tasks: Run defaults in the target file

**Input**: Design documents from `/specs/059-run-defaults-in-target-file/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R11), data-model.md, contracts/ (`target-file-run.md`, `run-defaults-json.md`, `store-schema-v11.md`, `console-sources.md`), quickstart.md

**Tests**: Included. The plan names the test files (parity, migration, CLI, inheritance guards) and the spec requires guard tests (FR-015, SC-002, SC-004).

**Organization**: By user story. Run every Elixir command through `mise exec -- mix …` (warnings are errors). Prefix git with `rtk`.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- **[Story]**: US1..US6 from spec.md

## Phase 1: Setup

**Purpose**: Confirm the stacked base is green before changing it.

- [X] T001 Run `mise exec -- mix compile` and `mise exec -- mix test test/autonomous/target_file_py_test.exs test/autonomous/container_target_file_cli_test.exs` on branch `059-run-defaults-in-target-file` to record the green baseline (no file change)

---

## Phase 2: Foundational (blocking prerequisites)

**Purpose**: Host validator, JSON v1 carrier, strict decoder and boot capture. Every story needs these.

**⚠️ CRITICAL**: No user story work starts until this phase is complete.

- [X] T002 Add `"run"` to `TOP_KEYS` and implement `validate_run()` in `scripts/target_file.py` per `contracts/target-file-run.md` and `data-model.md` §1 (dotted violation keys; unknown key/phase incl. `pr_base`/`pr_remote`; integer never accepts bool/float; severity spellings and critical synonyms mirrored from `Severity.parse/1`; policy case-insensitive; empty `[run]` = no table); violations join the existing single block, order after `[image]`/`[[volume]]`
- [X] T003 Add the `run-defaults --repo <target>` subcommand to `scripts/target_file.py`: re-validate, print nothing for no/empty `[run]`, else one-line sorted compact JSON v1 per `contracts/run-defaults-json.md`; reads only `.autonomous.toml`
- [X] T004 [P] Create `lib/autonomous/run_defaults.ex`: struct, `decode/1` (strict, collects all `{dotted_key, value, reason}`; reuses `Remediation.Settings.validate/1`, `InteractiveClarify.Settings.validate/1`, `Config.valid_models/0`, routed phases from `Config`; new rules for `plan_stack` and `limits` per R4), `keys/0`, `set?/2`, `app_env/1` (minutes → ms), `boot!/0`, `RunDefaults.InvalidError` per `data-model.md` §2
- [X] T005 [P] Add `format_reason({:run_defaults_invalid, violations})` in `lib/autonomous/report.ex` (message shape in `contracts/run-defaults-json.md` Boot) with a case in `test/autonomous/report_test.exs`
- [X] T006 In `config/runtime.exs` capture `AUTONOMOUS_RUN_DEFAULTS` into `:run_defaults_raw` and `System.delete_env/1` it, outside the `:test` gate (same pattern as the 054 declared-environment variable)
- [X] T007 Call `RunDefaults.boot!/0` before any child starts in `lib/autonomous/application.ex`
- [X] T008 [P] Add the `AUTONOMOUS_RUN_DEFAULTS:` name-only passthrough on `dev`, `console`, `release` next to `AUTONOMOUS_DECLARED_ENV` in `compose.target-image.yaml`
- [X] T009 In `scripts/autonomous` `target_file_check`, after `check` succeeds, call `target_file.py run-defaults` and export `AUTONOMOUS_RUN_DEFAULTS` only when the output is non-empty (`|| exit $?`); only `shell|console|release` reach this path
- [X] T010 [P] Unit tests for `RunDefaults.decode/1`, `keys/0`, `set?/2`, `app_env/1` (every key accepted/rejected, all-violations collection, unknown key, version ≠ 1, `nil`/`""`) in `test/autonomous/run_defaults_test.exs`
- [X] T011 [P] Extend `test/autonomous/target_file_py_test.exs` for `[run]` validation (grammar, dotted keys, unknown phase, `pr_base`, empty table, `run-defaults` output and empty output)

**Checkpoint**: A valid `[run]` reaches the container as validated JSON; an invalid one is refused on the host and at boot.

---

## Phase 3: User Story 1 - Declare a target's run defaults once (Priority: P1) 🎯 MVP

**Goal**: File values govern every run with no option typed; no `[run]` ⇒ byte-identical.

**Independent Test**: `run.models.implement = "opus"` with no model option ⇒ implement sessions use `opus`; Configuration shows source `file`.

- [X] T012 [US1] In `RunDefaults.boot!/0` (`lib/autonomous/run_defaults.ex`) write each `app_env/1` entry with `Application.put_env` (models merged per phase, minutes → ms, `:plan_stack`) and store the struct under `:run_defaults`; absent snapshot writes nothing (FR-010)
- [X] T013 [P] [US1] Test boot application per key (`Config.model_for/1`, `Config.plan_stack/0`, `Config.auto_remediation*`, clarify and limit accessors return the file value; no snapshot ⇒ app env untouched) in `test/autonomous/run_defaults_test.exs`
- [X] T014 [P] [US1] Add `AUTONOMOUS_RUN_DEFAULTS` to the names no session inherits in `test/autonomous/session_env_inheritance_test.exs`
- [X] T015 [P] [US1] Extend `test/autonomous/container_target_file_cli_test.exs`: with `[run]` the compose env carries `AUTONOMOUS_RUN_DEFAULTS`; with no `[run]` the `StubDocker` argv equals the 058 recording (FR-010, SC-006)
- [X] T016 [US1] Add a "run defaults" read-only group (plan_stack, analyze, clarify, limits rows, fixed at mount, note `values from <target>/.autonomous.toml at container start; edits apply after restart`) in `lib/autonomous/web/live/config_live.ex` per `contracts/console-sources.md`; values only (source labels arrive in US4)
- [X] T016a [US1] Keep `test/autonomous/declared_environment_test.exs` "nothing under lib/ reads .autonomous.toml" green (FR-013): the run-defaults group note in `lib/autonomous/web/live/config_live.ex` names the file as text only (string interpolation), never through `File.*`/`Path.join`/`Path.expand` on the same line

**Checkpoint**: US1 works end to end; MVP.

---

## Phase 4: User Story 2 - Precedence stays predictable (Priority: P1)

**Goal**: option → recorded → file → default; live model edit wins over file.

**Independent Test**: explicit threshold beats the file; a parked run keeps recorded `high` when the file says `critical`.

- [X] T017 [US2] Change `RunContext.merge/2` in `lib/autonomous/run_context.ex` to also return the keys taken from the record (needed by T024); keep value semantics byte-identical
- [X] T018 [P] [US2] Precedence tests: for each recorded setting every pair of disagreeing sources (option > recorded > file > default), recorded key left `nil` falls through to file then default, new run ignores the old run's record, in `test/autonomous/run_context_test.exs`
- [X] T019 [P] [US2] Test that on resume/continue, models follow live edit, then file snapshot, then default, and limits follow file snapshot, then default (clarification 3, FR-005) in `test/autonomous/run_defaults_test.exs`
- [X] T020 [P] [US2] Test that a `LiveConfig` model edit written after boot wins over the file for that phase only, other phases keep the file value, in `test/autonomous/live_config_test.exs`

**Checkpoint**: Precedence proven for every setting (SC-002).

---

## Phase 5: User Story 3 - An invalid value refuses the start (Priority: P1)

**Goal**: Invalid `[run]` refused on the host in one block with nothing created; host and orchestrator rules equal.

**Independent Test**: unknown phase under `run.models` ⇒ exit 2 naming `run.models.<phase>`, nothing built.

- [X] T021 [US3] Create `test/autonomous/run_defaults_parity_test.exs`: one case table per key of `RunDefaults.keys/0` (accepted/rejected incl. `true` for integer, `"2"` for 2, `0`, bounds, unknown phase, critical synonyms, mixed-case severities); each case runs `target_file.py check` and `RunDefaults.decode/1` and asserts the same verdict; fails when the table and `keys/0` differ (R6, FR-015)
- [X] T022 [P] [US3] Extend `test/autonomous/container_target_file_cli_test.exs`: invalid `[run]` ⇒ exit 2, all violations in one block with the 052 closing line `nothing was started; fix .autonomous.toml and retry`, no docker call, no image/volume/network created; `build|stop|port|viewer|remote|rpc|test|volumes|reset-cache` never call `run-defaults` (R11)
- [X] T023 [P] [US3] Test boot refusal: `RunDefaults.boot!/0` with an invalid snapshot raises `RunDefaults.InvalidError` naming every key (rule drift/corrupt data) in `test/autonomous/run_defaults_test.exs`

**Checkpoint**: SC-004 holds; host and orchestrator accept/reject the same values.

---

## Phase 6: User Story 4 - See where each setting came from (Priority: P2)

**Goal**: Configuration and Run Detail show value + source; run record stores the capture source (schema v11).

**Independent Test**: runs resolving one setting from each source show `run option`, `recorded`, `file`, `default`; edited model shows `live edit`.

- [X] T024 [P] [US4] Create `lib/autonomous/setting_source.ex` (pure): `capture_sources/3` and `config_source/2` per `data-model.md` §3 and R8; tests in `test/autonomous/setting_source_test.exs`
- [X] T025 [US4] Store v11: append `:sources` to `speckit_run_settings` in `lib/autonomous/store/schema.ex` and `lib/autonomous/store/records.ex`; `Migrations.current_version/0` → 11 with transform migration (v10 rows → `sources: nil`, pinned attribute list) in `lib/autonomous/store/migrations.ex`; `Store.Export` carries `sources`, v10 import maps to `nil` in `lib/autonomous/store/export.ex`
- [X] T026 [P] [US4] Migration test (v10 rows get `nil`, v11 untouched, ahead-of-v11 refused with `:schema_version_ahead`, export round trip) in `test/autonomous/store/migration_v11_test.exs`
- [X] T027 [US4] Add `Writer.record_resume_sources/2` and extend `Writer.open_run/2` with `sources` in `lib/autonomous/store/writer.ex` per `contracts/store-schema-v11.md` (never rewrites `settings`)
- [X] T028 [US4] In `lib/autonomous.ex` compute capture sources via `SettingSource.capture_sources/3` at `open_run` (`run/1`, `run_spec/2`) and call `Writer.record_resume_sources/2` on `resume/2`, `continue_run/1`, `resume_run/1` (after the atomic continue flip, feature 035 order kept; record-taken ⇒ `recorded`, fell-through ⇒ `file`/`default`)
- [X] T029 [P] [US4] Facade tests: fresh run stores `run_option|file|default`; resume/continue stores `recorded` only for record-taken keys, `settings` unchanged, explicit resume option leaves the stored entry as is, in the facade resume/continue test files under `test/autonomous/`
- [X] T030 [US4] `RunSettingsView.rows/2` adds the source per recorded key (`nil`/missing ⇒ `recorded`; `pr_base`/`pr_remote` no source) in `lib/autonomous/web/run_settings_view.ex`; render with `data-source` in `lib/autonomous/web/live/run_detail_live.ex`; tests in `test/autonomous/web/run_settings_view_test.exs`
- [X] T031 [US4] `LiveConfig.dispatch({:models, …})` adds edited phases to app env `:models_live_edited` in `lib/autonomous/live_config.ex`; `ConfigLive` shows source labels on the run-defaults group and a per-phase chip on the models fieldset (`live edit`/`file`/`default`, re-rendered after apply) in `lib/autonomous/web/live/config_live.ex`; tests in `test/autonomous/live_config_test.exs` and `test/autonomous/web/config_live_test.exs`
- [X] T032 [US4] Run `mise exec -- mix test test/autonomous/design_contract_test.exs` and fix any guard hit from the new markup (no new color/spacing literal)

**Checkpoint**: SC-005 holds.

---

## Phase 7: User Story 5 - The retired stack variable is refused (Priority: P2)

**Goal**: `AUTONOMOUS_PLAN_STACK` refused at boot naming `run.plan_stack`.

**Independent Test**: boot with the variable set ⇒ refusal naming both.

- [X] T033 [US5] Replace the `AUTONOMOUS_PLAN_STACK` case in `config/runtime.exs` with a refusal in the retired-variable block (any value, empty included; message per `contracts/run-defaults-json.md` Retired variable)
- [X] T034 [P] [US5] Test the refusal (set ⇒ raises naming variable and `run.plan_stack`; unset ⇒ boot unchanged) next to the existing retired-variable tests under `test/autonomous/`

**Checkpoint**: US5 done.

---

## Phase 8: User Story 6 - A run-defaults edit does not rebuild the image (Priority: P3)

**Goal**: `[run]`-only edits keep the image tag.

**Independent Test**: tag identical after a `[run]`-only edit.

- [X] T035 [US6] Add a test in `test/autonomous/container_target_image_cli_test.exs` asserting the tag is unchanged and no `building` line appears after a `[run]`-only edit (no code change expected; fix `scripts/target_image.py` only if the test fails)

---

## Phase 9: Polish & Cross-Cutting

- [X] T036 [P] Docs: `docs/runbook.md` (retired `AUTONOMOUS_PLAN_STACK` line, `[run]` restart rule, sources), `docs/container.md` (`AUTONOMOUS_RUN_DEFAULTS`, `run-defaults`)
- [X] T037 [P] Add a "Run defaults in the target file (feature 059)" section to `CLAUDE.md` and bump the store schema mentions to v11 and the constitution mention to 12.0.1 (Principle V: file-declared per-run settings are explicit choices)
- [X] T038 Run `mise exec -- mix format`, `mise exec -- mix compile`, then the full `mise exec -- mix test`
- [X] T039 Walk `quickstart.md` scenarios 2, 5, 6 and 7 that are hermetic (host validation refusal, retired variable, image reuse, no `[run]`) and record the result

---

## Dependencies & Execution Order

- **Phase 1** → **Phase 2** (blocks everything).
- **US1 (3)** needs Phase 2. **US2 (4)** needs Phase 2 and T012. **US3 (5)** needs Phase 2. **US5 (7)** and **US6 (8)** need only Phase 2 (T033 edits `config/runtime.exs`, same file as T006: do it after T006).
- **US4 (6)** needs T017 (merge keys), T012 (snapshot under `:run_defaults`) and T016 (group exists).
- Within phases: T002 → T003; T004 → T012; T025 → T027 → T028 → T029; T024 → T028.
- **Polish (9)** after all desired stories.

### Parallel opportunities

- Phase 2: T004, T005, T008 in parallel with T002/T003; T010, T011 once their targets exist.
- After Phase 2: US1, US3, US5, US6 can run in parallel (different files); US2 after T012.
- US4: T024, T026 in parallel; T029, T030, T031 after T028.

```text
# After Phase 2:
Task: T021 parity test (US3)      Task: T033 retired variable (US5)      Task: T035 image reuse (US6)
```

## Implementation Strategy

### MVP first

1. Phase 1 + Phase 2.
2. Phase 3 (US1): declared defaults govern runs. Validate with quickstart §3.
3. Phase 5 (US3) is also P1 and cheap once Phase 2 exists; ship it with the MVP so no unvalidated value runs.

### Incremental delivery

US2 (precedence proof) → US4 (sources, store v11) → US5 (retired variable) → US6 (image test) → Polish. Each phase leaves the suite green.

## Notes

- Constrained fields cite `data-model.md` §1 (`run.*` keys), §3 (setting source), §4 (`speckit_run_settings.sources`); no constraint prose is copied here.
- No new run setting (FR-011): T002/T004 map only the keys of FR-001.
- Never rewrite `speckit_run_settings.settings` (T027, T028).
