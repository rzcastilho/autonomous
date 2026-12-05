# Tasks: Declared environment in the console

**Input**: Design documents from `/specs/054-declared-environment-in-console/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/ (declared-environment.md, wrapper-cli.md, configuration-group.md), quickstart.md

**Tests**: Included. The plan lists a test file per touched module and the repo's convention is hermetic guard tests; every test task names its file.

**Organization**: Grouped by user story. Foundational phase builds the delivery chain (producer → wrapper → overlay → boot capture → decoder) that every story reads.

**Toolchain**: run all Elixir commands as `mise exec -- mix …`. `warnings_as_errors` is on.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- **[Story]**: US1, US2, US3 (maps to spec.md)

---

## Phase 1: Setup

**Purpose**: Test-support change that Foundational tests depend on.

- [X] T001 Extend `test/support/stub_docker.ex` so the recorded compose `env` log line includes `DECLARED=[${AUTONOMOUS_DECLARED_ENV:-}]` (contracts/wrapper-cli.md, Tests). Confirm existing `container_*_cli_test` assertions still pass (`mise exec -- mix test test/autonomous/container_target_image_cli_test.exs`).

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Producer, delivery, boot capture and pure decoder. No story can render or verify anything before these exist.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete.

- [X] T002 [P] Add `--declared-out <file>` to `ensure` in `scripts/target_image.py`: from the same `Plan` that yields the tag, write the JSON v1 object of contracts/declared-environment.md (keys `version`, `tag`, `apt`, `managers[].name|files|path|env` as `[[name, value], …]`, `setup_count`) on the reuse path and after a successful build, before printing the tag; atomic rename, file mode 0600, parent 0700; every key always emitted (empty lists / `0`); never emit `install`, `run` or `setup` text; on any non-zero exit write nothing and remove an existing file at that path; without the option behaviour is byte-identical to 053.
- [X] T003 [P] Create `lib/autonomous/declared_environment.ex`: `Autonomous.DeclaredEnvironment` struct (fields per data-model.md `DeclaredEnvironment.tag`, `DeclaredEnvironment.packages`, `DeclaredEnvironment.managers`, `DeclaredEnvironment.setup_count`) and nested `Manager` struct (data-model.md `Manager.name`, `Manager.files`, `Manager.path`, `Manager.env`); `parse/1 :: {:ok, t} | {:error, reason}` and `current/0` (reads `Application.get_env(:autonomous, :declared_environment)`) with `@spec`s. Use `Jason`; never raise; never return a partial struct; ignore unknown keys; keep delivered order and duplicates; `files`/`path`/`env` default to `[]` when absent and are errors when wrongly typed; reason strings exactly as the contracts/declared-environment.md table (1-based `managers[<n>]` paths, `(non-scalar)` for non-scalar versions).
- [X] T004 Add the capture to `config/runtime.exs` at top level beside the 048 `publish_env` capture and outside the `:test` gate: read `AUTONOMOUS_DECLARED_ENV`, `System.delete_env/1` it, `config :autonomous, :declared_environment, value` with `nil` for unset or `""`.
- [X] T005 Wire the wrapper in `scripts/autonomous` `target_image_ensure`: pass `--declared-out "$state_root/target-images/$segment/declared.json"` to `target_image.py ensure`; on success `AUTONOMOUS_DECLARED_ENV="$(cat <file>)"; export AUTONOMOUS_DECLARED_ENV`; missing file → exit 1 with `could not read the declared environment for <target>`; non-zero exits (84 etc.) propagate and export nothing. No other command touches the variable (FR-019).
- [X] T006 [P] Add `AUTONOMOUS_DECLARED_ENV:` (null value, name-only passthrough, no interpolation) to the existing `environment` map of `dev`, `console` and `release` in `compose.target-image.yaml` (contracts/wrapper-cli.md).
- [X] T007 [P] Extend `test/autonomous/target_image_py_test.exs`: `--declared-out` on the reuse path and the build path writes a file whose `tag` equals stdout, mode 0600, `setup_count` equals the number of `[image] setup` entries, no `install`/`run`/`setup` text, empty lists/`0` for a file declaring only `version = 1`; a failed build writes nothing and removes a stale file; without the option no file and stdout unchanged.
- [X] T008 [P] Create `test/autonomous/declared_environment_test.exs`: valid decode with unknown keys dropped at every level; order and duplicates kept; optional manager lists default to `[]`; every unavailable case with its exact reason (`nil`, `""`, invalid JSON, non-object, missing version, `unsupported version 2`, `(non-scalar)` version, missing/malformed `tag`, `apt`, `managers`, `setup_count`, `managers[2].name`, `.files`, `.path`, `.env`); empty `tag` and negative `setup_count` rejected; `current/0` reads the app env.
- [X] T009 [P] Extend `test/autonomous/publish_env_capture_test.exs`: `AUTONOMOUS_DECLARED_ENV` is captured into `:declared_environment` and deleted from the OS env; unset and `""` give `nil`.
- [X] T010 [P] Extend `test/autonomous/container_target_image_cli_test.exs`: `console`/`release`/`shell` start records the JSON whose `tag` equals the printed tag; `stop`, `rpc` and `volumes` record an empty value; a failed build (exit 84) runs no compose call and leaves no `declared.json`.

**Checkpoint**: Producer → wrapper → overlay → boot capture → decoder is complete and tested; `DeclaredEnvironment.current/0` returns the start configuration.

---

## Phase 3: User Story 1 - The Configuration page shows what the container was built from (Priority: P1) 🎯 MVP

**Goal**: Configuration page "declared environment" group lists tag, packages, managers (files, path dirs, masked variables) and setup step count.

**Independent Test**: With a decoded environment of two packages and one `mise` manager with `files = ["mise.toml"]`, open Configuration; group shows both packages, manager, `mise.toml`, setup count and tag.

### Tests for User Story 1

- [X] T011 [P] [US1] Create `test/autonomous/web/declared_environment_view_test.exs`: `state/2` rows keep delivered order; `env_labels` are `NAME=masked value` with a known credential value masked via explicit `CredentialMask` pairs and the name never masked; `nothing_declared?` true only when `files`, `path` and `env` are all empty; empty packages/managers and `setup_count` 0 preserved; `{:error, r}` → `{:unavailable, r}` with no rows.
- [X] T012 [P] [US1] Create `test/autonomous/web/config_live_declared_env_test.exs` (pattern of `config_live_volumes_test.exs`): with the app env set to a valid JSON, assert hooks of contracts/configuration-group.md (`data-declared-env="available"`, `data-declared-env-tag`, `data-declared-env-packages`, `data-declared-env-setup`, `tr[data-declared-env-manager]`); manager with path+env shows them; setup commands never rendered; `version = 1`-only data shows tag, `no packages declared`, `no managers declared`, setup `0`; manager with nothing declared shows `no files, path or variables declared`; the group is read-only (FR-015): no `phx-*` attribute and no `input`, `select`, `textarea`, `button` or `form` inside `[data-declared-env]`; all other groups render identically to a page without the group.

### Implementation for User Story 1

- [X] T013 [US1] Create `lib/autonomous/web/declared_environment_view.ex`: pure `state(decoded, mask_pairs)` per data-model.md (view state shape, `env_labels` through `CredentialMask.mask/2`, `nothing_declared?`); `@spec`; no I/O.
- [X] T014 [US1] In `lib/autonomous/web/live/config_live.ex` assign `declared_environment` once in `mount/3` as `DeclaredEnvironmentView.state(DeclaredEnvironment.current(), CredentialMask.pairs())`, never refreshed by `refresh/1`/PubSub/async, and add private component `declared_environment_group/1` rendered directly before the declared-volumes group, following contracts/configuration-group.md markup (rows state), existing classes only (`form-panel`, `record-block-fields`, `backlog-table`, `config-instance-id`, `config-toggle-sub`), no inline style, no `inspect/1`, no truncation.
- [X] T015 [US1] Run `mise exec -- mix test test/autonomous/web/declared_environment_view_test.exs test/autonomous/web/config_live_declared_env_test.exs test/autonomous/design_contract_test.exs` and fix until green with no new design-contract exception (FR-017, SC-005).

**Checkpoint**: US1 works and is testable on its own (MVP).

---

## Phase 4: User Story 2 - A start outside the wrapper degrades, never breaks (Priority: P1)

**Goal**: Absent, malformed or unknown-version data renders "unavailable" with a reason; console and Configuration page still load.

**Independent Test**: Mount Configuration with the app env unset, with `{not json`, and with `{"version":2}`; page loads each time and group says unavailable.

### Tests for User Story 2

- [X] T016 [P] [US2] Extend `test/autonomous/web/config_live_declared_env_test.exs`: app env `nil`, malformed JSON, `{"version":2}` and a missing `tag` each render `data-declared-env="unavailable"` with `[data-declared-env-unavailable]` carrying the exact reason, no partial rows, no manager table; Configuration and at least one other console page load.

### Implementation for User Story 2

- [X] T017 [US2] In `declared_environment_group/1` in `lib/autonomous/web/live/config_live.ex` render the `{:unavailable, reason}` branch per contracts/configuration-group.md (status line `config-toggle-sub` + reason in `config-instance-id`, no other child, not a `form_refusal`). Re-run T016 until green.

**Checkpoint**: US1 and US2 both work; a start without the wrapper never breaks the console.

---

## Phase 5: User Story 3 - The page keeps showing the configuration the container started with (Priority: P2)

**Goal**: Group is fixed at VM boot; edits to `.autonomous.toml` and run-time paths never change it; no session sees it.

**Independent Test**: After mount, change the app env and re-render the same LiveView; group unchanged. Session launch env never carries the variable.

### Tests for User Story 3

- [X] T018 [P] [US3] Extend `test/autonomous/web/config_live_declared_env_test.exs`: after mount, changing `:declared_environment` in app env and triggering the page's refresh/PubSub paths leaves the group unchanged; a fresh mount reflects the new value.
- [X] T019 [P] [US3] Extend `test/autonomous/session_env_inheritance_test.exs`: no session launch env (phase, chunk, remediation, describe) contains `AUTONOMOUS_DECLARED_ENV` or any part of the declaration, and the OS env of the VM does not hold it after the capture (FR-007, SC-006).
- [X] T020 [P] [US3] Add a guard assertion (in `test/autonomous/declared_environment_test.exs`) that nothing under `lib/` reads `.autonomous.toml`, so `continue_run/1` and `resume/2` cannot use an edited file (FR-005). Scan source lines for a file-access call (`File.read`, `File.read!`, `File.stream!`, `File.open`, `File.exists?`, `Path.join`, `Path.expand`) on the same line as `autonomous.toml`; do not fail on the bare string, because the group's prose sub line in `lib/autonomous/web/live/config_live.ex` names `.autonomous.toml` (contracts/configuration-group.md).

**Checkpoint**: All three stories are independently testable.

---

## Phase 6: Polish & Cross-Cutting Concerns

- [X] T021 [P] Extend `scripts/container-smoke.sh` `target-image` section: variable visible to the VM boot capture and not to a session; manager `env` value with `$HOME` reaches the page literally; edit-after-start leaves the group unchanged, restart shows the new tag (quickstart §3–§5).
- [X] T022 [P] Add one paragraph each on the declared environment (variable, producer option, boot capture, group, schema stays v10) to `docs/container.md`, `docs/runbook.md` and `CLAUDE.md` (section "Declared environment (feature 054)").
- [X] T023 Run `mise exec -- mix format --check-formatted`, `mise exec -- mix compile`, and the full `mise exec -- mix test`; fix failures.
- [X] T024 Run quickstart.md §1 and §2 by hand; run §3–§5 via `scripts/container-smoke.sh target-image` when a Docker engine is available, and record the Compose null-map-value check (research R3 fallback: list syntax) in the result.

---

## Dependencies & Execution Order

### Phase Dependencies

- Phase 1 (T001) → Phase 2 tests T010.
- Phase 2 BLOCKS all stories. Inside it: T002, T003, T004, T006 are independent and parallel; T005 needs T002; T007 needs T002; T008 needs T003; T009 needs T004; T010 needs T001, T005, T006.
- US1 (Phase 3) needs T003 (decoder) only; its tests set `:declared_environment` in app env directly. US2 (Phase 4) needs US1's T014 (shared group component). US3 (Phase 5): T018 needs T014; T019 needs T004; T020 needs T003 (its test file).
- Polish needs all stories.

### Within Each Story

Tests first (expect failures), then view module, then `ConfigLive`.

### Parallel Opportunities

- Phase 2: T002, T003, T004, T006 (distinct files); then T007, T008, T009, T010.
- US1: T011, T012 in parallel; T013 before T014.
- US3: T018, T019, T020 in parallel.
- Polish: T021, T022 in parallel.

## Parallel Example: Phase 2

```text
Task: "T002 --declared-out in scripts/target_image.py"
Task: "T003 DeclaredEnvironment decoder in lib/autonomous/declared_environment.ex"
Task: "T006 passthrough in compose.target-image.yaml"
```

## Implementation Strategy

### MVP First (US1)

1. T001, then Phase 2 (delivery chain + decoder).
2. Phase 3 (US1): view + group. Validate with T015.
3. STOP and validate: operator answers "is Go in this image, and from which file?" from the page.

### Incremental Delivery

1. Foundation → US1 (MVP) → US2 (degraded states) → US3 (fixed-for-life proof) → Polish.
2. No store change (schema stays v10); no new dependency; no new design literal.
