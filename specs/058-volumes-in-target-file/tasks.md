# Tasks: Volumes in the target file

**Input**: Design documents from `/specs/058-volumes-in-target-file/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/, quickstart.md

**Tests**: Included. The repo guards every host-script behaviour with hermetic ExUnit tests (plan Technical Context), and the plan lists the test files to change. Write each story's tests first and confirm they fail.

**Organization**: Grouped by user story. Run Elixir through `mise exec -- mix test <file>`; `warnings_as_errors` is on. Script paths are relative to the repo root.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1..US5 from spec.md
- Constraint citations: `data-model.md` `Volume entry.<field>` is the canonical definition; tasks cite it instead of restating the rule.

## Phase 1: Setup

**Purpose**: Confirm baseline before moving code.

- [X] T001 Run `mise exec -- mix test test/autonomous/target_file_py_test.exs test/autonomous/volumes_py_test.exs test/autonomous/container_volumes_cli_test.exs test/autonomous/container_target_file_cli_test.exs test/autonomous/container_target_image_cli_test.exs test/autonomous/web/config_live_volumes_test.exs` and record that the baseline is green (no file change).
- [X] T002 [P] Read `scripts/volumes.py`, `scripts/target_file.py` and the volume functions of `scripts/autonomous` (`volumes_declaration_path`, `volumes_context`, `volumes_prepare`, `volumes_apply`, `reset-cache`, `volumes` branches) so later tasks edit the right spots (no file change).

---

## Phase 2: Foundational (blocking)

**Purpose**: `volumes.py` becomes a library with index-keyed validation and the cross-table context; test support writes volumes into the target file. Blocks every story.

**⚠️ CRITICAL**: No story work starts until this phase is complete.

- [X] T003 Refactor `validate` in `scripts/volumes.py` per `contracts/target-file-py.md` and `contracts/target-file-volumes.md`: report violations as `(key, reason)` with 1-based index keys `volume[n].name|path|env.<VAR>|path_dirs[k]|<unknown>` and `volume`; keep every 041 rule of `data-model.md` `Volume entry.name`, `Volume entry.path`, `Volume entry.env` and `Volume entry.path_dirs` unchanged in meaning; add one new rule for `Volume entry.env` (FR-003): a variable already set by an earlier volume is reported on the later one as `<VAR> is already set by volume[m]` (041 has no such check; it applies with an empty context too, so `volumes plan|show|select` enforce it); report a rule between two entries once, on the later one, naming the earlier (`volume[m]`); accept optional ctx fields `setters` (`{VAR: "image.manager[m]"}`) and `manager_paths` (`[(key, path)]`) and apply them as specified in research R7 (no effect when absent). Omit `worktree_root` from the protected list (research R3).
- [X] T004 In `scripts/volumes.py` remove `parse`, `render_violations`, `entry_label`, `starter`, the argparse CLI and `main`; make running the module exit 2 with `autonomous: volumes.py is a library; use target_file.py volumes`. Keep constants, `volume_name`, `volume_labels`, `protected_labelled`, `check_python`, `path_problem`, `reserved_reason`, `inside`, `NAME_RE`, `VAR_RE`, `NAME_MAX`, `plan`, `overlay`, `write_private`, `select`. Change `overlay` so `AUTONOMOUS_VOLUMES.declaration` is the value passed in (the target file path). Depends on T003.
- [X] T005 [P] Update `test/support/volumes_case.ex`: helper that writes `[[volume]]` entries into `<repo>/.autonomous.toml` (keeping `version = 1` and any `[image]` text a test passes), and a helper that creates the host `volumes.toml` at `$XDG_CONFIG_HOME/autonomous/targets/<segment>/volumes.toml` for refusal tests.
- [X] T006 Update `test/autonomous/volumes_py_test.exs` for the library API only: index keys, ctx `setters`/`manager_paths`, removal of `parse`/`starter`/CLI, library-only exit message. Depends on T004.

**Checkpoint**: `volumes.py` is a library; helpers exist.

---

## Phase 3: User Story 1 - Volumes declared in the tracked file (Priority: P1) 🎯 MVP

**Goal**: `[[volume]]` in `.autonomous.toml` is validated, planned, shown, selected and applied; behaviour inside the container is unchanged.

**Independent Test**: Declare `go-cache` with `name`, `path`, `env`, `path_dirs`; start; volume exists with labels, variables and `PATH` prefix reach agent services only, `volumes --target` lists it declared and present.

### Tests for User Story 1

- [X] T007 [P] [US1] In `test/autonomous/target_file_py_test.exs` add `check` tests: valid `[[volume]]` accepted; `volume` not an array of tables; unknown key/table in an entry; every `volume[n].name|path|env|path_dirs` reason row of `contracts/target-file-volumes.md` (bad name, duplicate name, protected path, nested/duplicate path, reserved variable, capability variable, `path_dirs` outside its own path); several violations reported in one block with the 052 closing line and exit 2 (SC-004).
- [X] T008 [P] [US1] In `test/autonomous/volumes_py_test.exs` add tests driving `target_file.py volumes plan|show|select` per `contracts/target-file-py.md`: `plan --records` output and `--write-overlay` (0600, atomic, `declaration` = `<repo>/.autonomous.toml`); `show` lines for declared/leftover, absent file, no entries, volume violation (exit 2, no `--init` hint); `select` default all, `--volume`, unknown name exit 2; ignoring other tables (a violation in `[image]` does not block).
- [X] T009 [P] [US1] In `test/autonomous/container_volumes_cli_test.exs` update/add `StubDocker` tests: start with declared volumes creates labelled volumes, one provisioning container, overlay at `$state_root/volumes/<segment>/applied.compose.json`, summary line `volumes  <target>/.autonomous.toml`; start with no entries makes zero volume docker calls and argv byte-identical to 057; `volumes --target` and `reset-cache --target [--volume n]` read only the volume table; `stop --purge` does not read the file and removes labelled volumes by label.
- [X] T010 [P] [US1] In `test/autonomous/container_target_file_cli_test.exs` add: a volume violation exits 2 with the target-file block before any docker call.
- [X] T011 [P] [US1] In `test/autonomous/web/config_live_volumes_test.exs` assert the declared-volumes group names `<target>/.autonomous.toml` as the declaration and the note says edits to `.autonomous.toml` apply at the next start.

### Implementation for User Story 1

- [X] T012 [US1] In `scripts/target_file.py` add `volume` to `TOP_KEYS` and validate `[[volume]]` inside `check` by calling `volumes.validate` with the check-time context (repo, default state root `/home/autonomous/.autonomous`, capability variables from `[image.capabilities]`); order: version, top-level keys, `[image]`, then volumes in entry order. Cite `data-model.md` `Volume entry.name`, `Volume entry.path`, `Volume entry.env`, `Volume entry.path_dirs` for every rule; do not redefine them. Depends on T003.
- [X] T013 [US1] In `scripts/target_file.py` add the `volumes` subcommand group `plan|show|select` per `contracts/target-file-py.md`, reusing the existing `read_text`/`parse`/`Violations`/`render_violations`; validate the volume table only with an empty cross-table context (no `capability_vars`, `setters`, `manager_paths`); absent file = no declaration. `plan --records` keeps the 041 tab-separated records; `show` prints the stdout lines of the contract. Depends on T012.
- [X] T014 [US1] In `scripts/autonomous` change `volumes_prepare`/`volumes_context`/`volumes_apply` to call `python3 scripts/target_file.py volumes plan --repo "$target" --context <ctx> --records`; empty output makes `volumes_apply` a no-op; write the overlay to `$state_root/volumes/$segment/applied.compose.json` (owner-only, atomic); summary line `volumes  <target>/.autonomous.toml`; drop `capability_vars` from `volumes_context`. Depends on T013.
- [X] T015 [US1] In `scripts/autonomous` switch the `volumes --target <repo>` branch to `exec python3 scripts/target_file.py volumes show --repo "$target" --context <ctx> --present <json>`, and the `reset-cache` selection to `target_file.py volumes select --repo "$target" [--volume n]...`; leave `stop` unchanged. Same file as T014, run after it.
- [X] T016 [P] [US1] In `lib/autonomous/web/live/config_live.ex` change the declared-volumes note text from `volumes.toml` to `.autonomous.toml` ("edits to .autonomous.toml apply at the next start"). Check how the declaration path value reaches the view (`AppliedVolumes` decodes `AUTONOMOUS_VOLUMES.declaration`; no decoder change expected).

**Checkpoint**: US1 works end to end; T007–T011 pass.

---

## Phase 4: User Story 2 - Existing cached data survives the move (Priority: P1)

**Goal**: A volume created from a host declaration is reused unchanged when the same entry appears in the file.

**Independent Test**: Populated `go-cache` from a host declaration; move entry, delete host file, start: same volume, labels and content.

- [X] T017 [P] [US2] In `test/autonomous/volumes_py_test.exs` add a golden test that `volume_name`, `volume_labels` and the `volume create` argv for a given segment and `data-model.md` `Volume entry.name` are byte-identical to the 041 values (FR-012).
- [X] T018 [US2] In `test/autonomous/container_volumes_cli_test.exs` add a `StubDocker` test where `docker volume ls` already lists the labelled `autonomous-<segment>_vol-go-cache`: start reuses it (no second `volume create` conflict, mount unchanged) and the provisioning step still runs. Fix `scripts/autonomous` only if the test shows a gap. Depends on T014.

**Checkpoint**: US2 verified.

---

## Phase 5: User Story 3 - The host declaration is retired and refused (Priority: P1)

**Goal**: A host `volumes.toml` for the segment refuses the start; `volumes --init` is refused by name.

**Independent Test**: Place the host file, start: exit 2, block names the file, no volume/up docker call. Run `volumes --init`: exit 2.

### Tests for User Story 3

- [X] T019 [P] [US3] In `test/autonomous/container_volumes_cli_test.exs` add tests: host file present with no `[[volume]]` refuses; present with `[[volume]]` also refuses; a dangling symlink at that path refuses; another segment's file is ignored; refusal block equals the three lines of `contracts/wrapper-cli.md`, exit 2; the `StubDocker` log has no `docker volume`, `build`, `up` or `network` call (only the identity `run --rm`, plus the pull on `--published`); target file absent still exits 83 first.
- [X] T020 [P] [US3] In `test/autonomous/container_volumes_cli_test.exs` add tests: `volumes --init` (anywhere in argv) exits 2 with `autonomous: volumes --init is retired; declare [[volume]] entries in .autonomous.toml` before `--target` is resolved or any image inspected; `volumes`, `reset-cache` and `stop` with a host file present print nothing about it (FR-009a); usage text has no `--init`.

### Implementation for User Story 3

- [X] T021 [US3] In `scripts/autonomous` add step `host_volumes_refusal` for `shell|console|release` right after the identity lookup and before `live_check`, `target_image_ensure`, `engine_preconditions` and `volumes_prepare`: test `-e` or `-L` on `${XDG_CONFIG_HOME:-$HOME/.config}/autonomous/targets/$segment/volumes.toml`; on a hit print the three-line block of `contracts/wrapper-cli.md` to stderr and exit 2. Shell only, no Python, no docker call.
- [X] T022 [US3] In `scripts/autonomous` refuse `--init` for the `volumes` command at option parsing with the message of T020 (exit 2) and remove `[--init]` from the usage text. Remove `volumes_declaration_path` and its location guard (FR-013) together with any remaining caller. Same file as T021, run after it.

**Checkpoint**: US3 verified; no host-file read path remains.

---

## Phase 6: User Story 4 - Overlap between managers and volumes is a violation (Priority: P2)

**Goal**: Cross-table rules (FR-003, FR-004) reported at check time in one block.

**Independent Test**: Manager `path = ["/opt/toolchain/mise/shims"]` with volume `path = "/opt/toolchain"` reports the overlap naming both entries.

- [X] T023 [P] [US4] In `test/autonomous/target_file_py_test.exs` add tests: manager path inside a volume path; manager path equal to it; manager path containing it (`volume[n].path: … is inside image.manager[m].path[k] (…)`); unrelated paths report nothing; same variable set by two managers-and-volumes in any mix reports `<VAR> is already set by image.manager[m]` / `volume[m]` on the later entry; overlap and a duplicate variable appear in one block with other violations; only paths that passed `path_problem` are compared. Reasons and wording per `contracts/target-file-volumes.md`.
- [X] T024 [US4] In `scripts/target_file.py` `check`, fill the validation context with `setters` from manager `env` and `manager_paths` from valid manager `path` entries before calling `volumes.validate` (managers are validated first, so duplicates land on the volume entry). Depends on T012 and T023; `volumes.validate` already supports the fields (T003).

**Checkpoint**: US4 verified.

---

## Phase 7: User Story 5 - A volume change does not rebuild the image (Priority: P2)

**Goal**: A `[[volume]]`-only edit keeps the image tag.

**Independent Test**: Tag before and after a `[[volume]]`-only edit is equal.

- [X] T025 [US5] In `test/autonomous/container_target_image_cli_test.exs` add a guard test: edit only `[[volume]]` entries and assert `target_image.py ensure` yields the same `autonomous-target-<segment>:<hash16>` tag and the start line says reused (research R8). Make no change to `scripts/target_image.py`; if the test fails, report instead of patching.

**Checkpoint**: US5 verified.

---

## Phase 8: Polish & Cross-Cutting

- [X] T026 [P] Update `scripts/container-smoke.sh` `volumes` subcommand: write `[[volume]]` into the fixture target file instead of a host `volumes.toml`, add a host-file refusal check and a `volumes --init` refusal check.
- [X] T027 [P] Amend `.specify/memory/constitution.md` to 12.0.0: prepend a Sync Impact Report; narrow Principle III limit (6) ("Apart from (7), …"); add limit (7) with the exact text in plan.md "Amendment 11.0.0 → 12.0.0". **Must merge in the same PR as US1** (US1 breaks limit (6) until this lands).
- [X] T028 [P] Update `docs/container.md` and `docs/runbook.md`: volumes declared in `.autonomous.toml`, migration (move entries, delete host file), `volumes --init` retired, host-file refusal, overlay location, `volumes`/`reset-cache` read only `[[volume]]`.
- [X] T029 [P] Update `docs/enforcement.md`, `README.md` and `CLAUDE.md` ("User-defined volumes (feature 041)" and "Target file (feature 052)" sections): new source of declaration, FR-007a amendment to the 052 never-reads rule, constitution 12.0.0, no store change (schema stays v10).
- [X] T030 Run the full suite `mise exec -- mix test` and `mise exec -- mix compile` (warnings are errors); fix regressions in any `container_*_cli_test` that seeded `volumes.toml` via XDG (plan list) to use the new helper.
- [X] T031 Walk through `quickstart.md` scenarios 1–6 that apply without a live Docker engine (hermetic suite expectations); note the by-hand scenarios as not run.

---

## Dependencies & Execution Order

### Phase Dependencies

- Setup (1) → Foundational (2) → stories → Polish (8).
- **US1** needs Phase 2. **US2** needs US1 (T014). **US3** needs Phase 2 and shares `scripts/autonomous` with US1 (run T021/T022 after T015). **US4** needs T012 (US1). **US5** needs T012.
- Same-file chains: `scripts/volumes.py` T003 → T004; `scripts/target_file.py` T012 → T013 → T024; `scripts/autonomous` T014 → T015 → T021 → T022; `test/autonomous/container_volumes_cli_test.exs` T009 → T018 → T019 → T020; `test/autonomous/volumes_py_test.exs` T006 → T008 → T017; `test/autonomous/target_file_py_test.exs` T007 → T023.

### Parallel Opportunities

- T005 with T003/T004 (different file).
- Story tests in different files: T007, T010, T011 together; T008 and T009 are in other files too.
- T016 (Elixir) with T013–T015.
- Polish T026–T029 all parallel.

### Parallel Example: User Story 1

```text
Task: "target_file_py_test volume rules"        (T007)
Task: "container_target_file_cli_test violation" (T010)
Task: "config_live_volumes_test note text"       (T011)
```

## Implementation Strategy

### MVP First (US1)

1. Phase 1 → Phase 2 → Phase 3. Stop and validate: T007–T011 pass, a declared volume starts.
2. US3 next: it closes the cut (two sources of truth must not coexist), so ship it with US1 in the same PR, together with the constitution amendment T027.
3. Then US2, US4, US5 (small, test-led), then Polish.

### Notes

- Hard cut (spec): never read the host file as a declaration; detect it only at start, to refuse.
- No store change; no change to `scripts/target_image.py` or `declared.json` (research R8).
- Commit per task group; keep `warnings_as_errors` green.
