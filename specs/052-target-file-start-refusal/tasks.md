---

description: "Task list for feature 052 - Target file and start refusal"
---

# Tasks: Target file and start refusal

**Input**: Design documents from `/specs/052-target-file-start-refusal/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/target-file-format.md, contracts/wrapper-cli.md, quickstart.md

**Tests**: Included. plan.md lists three new hermetic test files and edits to four existing wrapper CLI tests.

**Organization**: Grouped by user story. Field constraints are cited from `data-model.md` as `Entity.field`; they are not restated here. Run Elixir through `mise exec -- mix ...`; prefix git with `rtk`.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1..US5 from spec.md

## Path Conventions

Wrapper and validator in `scripts/`; test support in `test/support/`; tests in `test/autonomous/`. No `lib/` change, no store change.

---

## Phase 1: Setup

**Purpose**: Shared test scaffolding

- [X] T001 Create `test/support/target_file_case.ex`: ExUnit case template with a temp git repo helper (`git init -b main`, empty commit), `write_target_file/2` (optional commit), `run_target_file/2` (runs `python3 -I scripts/target_file.py check --repo <path>`, returns `{exit, stderr}`), following the pattern of `test/autonomous/volumes_py_test.exs` and `test/support/stub_docker.ex`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Validator skeleton, wrapper hook, and keeping existing tests and smoke targets green. Blocks all stories.

**⚠️ CRITICAL**: Every `shell|console|release` start exits 83 once the wrapper hook lands, so existing fixtures must carry a file in the same phase.

- [X] T002 Create `scripts/target_file.py` (stdlib only, executable): argparse with subcommand `check --repo <path>`; load `scripts/volumes.py` as a sibling module via `importlib.util.spec_from_file_location` relative to `__file__` (research R1); call `check_python()` first (Python < 3.11 → exit 2 with the contract message, research R8); read `<repo>/.autonomous.toml` with `tomllib`; violation collector per `data-model.md` Violation.key (dotted path, 1-based indexes, no key for a parse error) and `data-model.md` Violation.reason (never echoes a value of an unknown key), (key, reason) de-duplication, in file order, and the violation block printer exactly as in `contracts/target-file-format.md`; exit 0 valid / 2 violations. Implement the parse-level rules only: empty file, invalid TOML, directory, unreadable, not UTF-8, dangling symlink (`does not resolve`) each yield one keyless line and stop further checks (spec Edge Cases)
- [X] T003 Add `target_file_check` and `published_identity_check` to `scripts/autonomous`: split the root-identity check (exit 80, same message) out of `published_preflight` into `published_identity_check`; `target_file_check` tests `[ -e "$f" ] || [ -L "$f" ]` on `$target/.autonomous.toml` → `die 83` with the message in `contracts/wrapper-cli.md`, `python3` absent → exit 2 naming `.autonomous.toml needs python3 >= 3.11 (tomllib)`, else run `target_file.py check --repo "$target"` and exit with its code, passing stderr through. Call order after `resolve_target` in both `shell` and `console|release`: `published_identity_check` (published only) → `target_file_check` → existing pull/label check or `require_image`. Add `83 target has no .autonomous.toml (feature 052)` to the header exit-code comment beside 75–82. Do not call it from `build|stop|port|viewer|remote|rpc|reset-cache|volumes|test` (research R4)
- [X] T004 [P] Update `test/autonomous/container_volumes_cli_test.exs` setup to write and commit `version = 1` into its temp repo via `TargetFileCase` (research R9). Change setup only: every existing assertion stays byte-identical, so the file keeps proving SC-006 (checked in T029)
- [X] T005 [P] Update `test/autonomous/container_engine_cli_test.exs` setup to write `version = 1` into its temp repo via `TargetFileCase`
- [X] T006 [P] Update `test/autonomous/container_published_cli_test.exs` setup to write `version = 1` into its temp repo via `TargetFileCase`
- [X] T007 [P] Update `make_target` in `scripts/container-smoke.sh` to write and commit a minimal `.autonomous.toml` (`version = 1`) in each throwaway target
- [X] T008 Confirm `test/autonomous/container_remote_cli_test.exs` needs no change (remote/rpc never require the file); run `mise exec -- mix test test/autonomous/container_volumes_cli_test.exs test/autonomous/container_engine_cli_test.exs test/autonomous/container_published_cli_test.exs test/autonomous/container_remote_cli_test.exs` and confirm green

**Checkpoint**: Wrapper calls the validator; a file with `version = 1` starts as before.

---

## Phase 3: User Story 1 - A start without the target file is refused cleanly (Priority: P1) 🎯 MVP

**Goal**: `shell`, `console`, `release` exit 83 naming `scripts/autonomous init` when `.autonomous.toml` is absent; nothing is created; other commands are unaffected.

**Independent Test**: `release --target <repo>` on a checkout with no file: exit 83, message names `scripts/autonomous init`, stub `docker` log holds no `pull`, `run`, `create` or `up`.

### Tests for User Story 1

- [X] T009 [US1] Create `test/autonomous/container_target_file_cli_test.exs` (pattern of `container_volumes_cli_test.exs`, `Autonomous.StubDocker`): `shell`, `console`, `release` each exit 83 with `scripts/autonomous init` in stderr and no `pull|run|create|up` in the stub docker log; `release --published edge` with no file exits 83 before any `docker pull`; `build|stop|port|viewer|remote|rpc|reset-cache` do not exit 83 on a target with no file (output and code equal to a target with the file); `release --published edge --apt x` with no file exits 79 (option check first, FR-014a); a non-root published start with no file exits 83 while a root-identity start exits 80 before 83

### Implementation for User Story 1

- [X] T010 [US1] Run the T009 tests against T003 and fix any gap in `scripts/autonomous` (message wording, call order, missing-file detection for dangling symlink and directory routing to the validator per research R2). Assert at the same time that a dangling symlink and a directory both exit 2 through `target_file.py` rather than 83

**Checkpoint**: US1 independently shippable (MVP): a target without the file is refused with 83.

---

## Phase 4: User Story 2 - A valid target file is accepted (Priority: P1)

**Goal**: A conforming version 1 file passes validation and the start proceeds.

**Independent Test**: A file with `version = 1`, `[image]` with `apt`, `setup`, and one `[[image.manager]]` with `name`, `install`, `run`, `files`, `path`, `env` validates with exit 0 and empty stderr.

### Tests for User Story 2

- [X] T011 [P] [US2] Create `test/autonomous/target_file_py_test.exs` with the valid-file cases: only `version = 1`; full `[image]` with `apt`, `setup` and a full manager entry (contract example); manager with only `name`, `install`, `run`; each asserting exit 0 and empty stderr. Uses `TargetFileCase`
- [X] T012 [P] [US2] Create `test/autonomous/target_file_apt_grammar_test.exs`: guard test reading `scripts/autonomous` (`add_apt` regex) and `scripts/target_file.py` and asserting the apt pattern text is identical (research R7)

### Implementation for User Story 2

- [X] T013 [US2] In `scripts/target_file.py` implement top-level rules: `version` per `data-model.md` Target file.version (integer, not bool, equals 1; missing or other → violation), `image` per `data-model.md` Target file.image (table; any other top-level key or table, including `capabilities`, `volume`, `registry`, `run` and credential-like names, is `unknown table` / `unknown key`; never print the value)
- [X] T014 [US2] In `scripts/target_file.py` implement `[image]` rules: `data-model.md` Image declaration.apt (each entry against the `add_apt` grammar copied from `scripts/autonomous`, keyed `image.apt[N]`), `data-model.md` Image declaration.setup (single-line, non-empty commands, keyed `image.setup[N]`). Match apt names with `re.fullmatch`, not `re.match` with `$`, so a trailing newline is refused as `grep -E` refuses it, `data-model.md` Image declaration.manager (array of tables), unknown `[image]` keys
- [X] T015 [US2] In `scripts/target_file.py` implement manager-entry rules: `data-model.md` Manager entry.name (pattern, length, uniqueness across entries), `data-model.md` Manager entry.install and `data-model.md` Manager entry.run (required, single-line, non-empty commands), `data-model.md` Manager entry.files (relative, normalized, no drive prefix, no backslash, inside the repo after `realpath`, regular file present in the checkout), `data-model.md` Manager entry.path (via `volumes.path_problem`), `data-model.md` Manager entry.env (names via `VAR_RE` and `volumes.reserved_reason`, literal string values without NUL/CR/LF and never expanded from the host environment, one variable set by at most one entry), unknown manager keys. Apply the same `realpath` containment to `.autonomous.toml` itself (symlink out of the repo is a violation). No field pairs a tool with a version; no manager is known by name (FR-009)

**Checkpoint**: US2 passes; valid files accepted.

---

## Phase 5: User Story 3 - An invalid target file reports every violation at once (Priority: P1)

**Goal**: One start lists all violations, each naming its key, and exits 2; nothing is created.

**Independent Test**: Unknown table + `token` key + manager `files = ["../x"]` in one file: one run lists all three, exit 2, the value `x` of `token` is not printed.

### Tests for User Story 3

- [X] T016 [US3] Extend `test/autonomous/target_file_py_test.exs` with violation cases: the three-violation file of the independent test (exact block per `contracts/target-file-format.md`); `version = 2`, missing `version`, `"1"`, `1.0`, `true`; `capabilities|volume|registry|run` each reported as unknown table; duplicate manager `name` and uppercase `name`; manager `env` setting a reserved variable and a variable set by another entry; `setup`/`install`/`run` entry with a line break, and one that is empty or whitespace only (key and index named); `files` entry absolute, with drive prefix, with a backslash, `a/../../x`, a directory, and nonexistent; `path` entry not absolute; `env` value `"$HOME"` accepted and reported nowhere (literal, not expanded); credential-like keys (`token`, `password`, `secret`, `token_env`) refused as unknown with no value echoed; empty file, invalid TOML, file is a directory, file unreadable (mode `000`, skipped when the test runs as root), file not UTF-8, symlink out of the repo, dangling symlink (`does not resolve`), invalid apt name, apt name with a trailing newline; two violations on one key listed once per distinct cause; Python < 3.11 message (simulated by a fake `python3` earlier on `PATH` only if the test can do so hermetically, otherwise skip with a tag)
- [X] T017 [US3] Extend `test/autonomous/container_target_file_cli_test.exs` with: invalid file on `shell`, `console`, `release` exits 2, stderr holds every violation and the closing line `nothing was started; fix .autonomous.toml and retry`, and the stub `docker` log holds no `pull|run|create|up` call; invalid file with `release --published edge` exits 2 before any `docker pull`; `python3` absent from `PATH` exits 2 naming the 3.11 requirement

### Implementation for User Story 3

- [X] T018 [US3] Fix any gap found by T016/T017 in `scripts/target_file.py` and `scripts/autonomous`: ensure every rule from T013–T015 appends instead of raising so all violations are reported in one run, order is file order, and a parse error stops further checks

**Checkpoint**: US3 passes; one start reports all violations.

---

## Phase 6: User Story 4 - The checkout's file is the one that counts (Priority: P2)

**Goal**: Read the checkout only; warn once per file that differs from `HEAD`; ignore worktree copies.

**Independent Test**: Uncommitted valid file → one warning and the start proceeds; committed → none; a worktree edit is ignored.

### Tests for User Story 4

- [X] T019 [P] [US4] Extend `test/autonomous/target_file_py_test.exs` with drift cases: valid committed file → empty stderr; valid file with working-tree edit → exactly one warning `autonomous: warning: .autonomous.toml differs from its committed version; using the working tree`; staged-but-uncommitted edit warns; untracked file warns; repo with no commit yet warns; manager `files = ["mise.toml"]` with uncommitted `mise.toml` → one warning naming `mise.toml`; the same file listed twice warns once; invalid file prints violations and no warnings; exit stays 0 in every warning case
- [X] T020 [P] [US4] Extend `test/autonomous/container_target_file_cli_test.exs` with: uncommitted valid file on `console` start prints one warning and proceeds past validation (stub docker reaches the next step); a copy of `.autonomous.toml` edited inside a worktree of the target is ignored and the checkout's content is used (a violation planted only in the worktree copy does not fail the start); `--target` pointing at a worktree reads that working tree

### Implementation for User Story 4

- [X] T021 [US4] In `scripts/target_file.py` implement drift warnings (research R5): only after the file is valid; for `.autonomous.toml` then each distinct manager `files` entry in declaration order, warn when `git -C <repo> ls-files --error-unmatch -- <path>` fails or `git -C <repo> diff --quiet HEAD -- <path>` exits non-zero; one line per file in the contract format; never change the exit code; read only `<repo>`, never any other worktree (FR-012)

**Checkpoint**: US4 passes; warnings and checkout-only reading verified.

---

## Phase 7: User Story 5 - The constitution allows the file (Priority: P2)

**Goal**: Constitution 9.0.0 amends Principle III so the rule and the behaviour agree.

**Independent Test**: Read the constitution: version 9.0.0, Sync Impact Report explains the bump, Principle III states the three limits (SC-007).

### Implementation for User Story 5

- [X] T022 [US5] Amend `.specify/memory/constitution.md` to 9.0.0 (MAJOR): replace the Principle III bullet "there is no target-repo pack … MUST NOT depend on one" with the three limits (reads exactly `.autonomous.toml` from the operator's `--target` checkout only, never a feature worktree; a target without it is refused; writes no configuration into a target or its worktrees except through an operator-invoked `init` that proposes the file as a pull request); add a 9.0.0 rationale paragraph; prepend a Sync Impact Report (research R10, FR-022, FR-023)
- [X] T023 [P] [US5] Update `CLAUDE.md`: replace the "No target pack (feature 044 retired)" statements that the orchestrator reads no configuration from a target with the 052 behaviour (one file, checkout only, refusal 83 / 2, `scripts/target_file.py`), add a short "Target file (feature 052)" section, and bump the constitution reference to 9.0.0
- [X] T024 [P] [US5] Update `docs/container.md`: document exit code `83`, the new start sequence from `contracts/wrapper-cli.md` (root check, target-file check, then pull/label or `require_image`), and the Python ≥ 3.11 requirement for every `shell|console|release`
- [X] T025 [P] [US5] Update `docs/runbook.md`: operator flow for a missing file (83), an invalid file (2, all violations listed), and drift warnings
- [X] T026 [P] [US5] Update `docs/enforcement.md`: replace the statement that the orchestrator reads nothing from a target with the one-file rule and its limits

**Checkpoint**: US5 passes; constitution and docs agree with the behaviour.

---

## Phase 8: Polish & Cross-Cutting Concerns

- [X] T027 Run `mise exec -- mix compile` and `mise exec -- mix format --check-formatted`, then the three new test files and the full `mise exec -- mix test`; confirm green and warning-free
- [X] T028 Walk `specs/052-target-file-start-refusal/quickstart.md` by hand scenarios (US1 83, US3 three violations, US2+US4 warning then none, FR-018 `port`, ordering 79) and fix any divergence; run `scripts/container-smoke.sh us1` where Docker is available
- [X] T029 Verify SC-006: a target that declares volumes in its host-only `volumes.toml` plus a committed `version = 1` file starts with byte-identical output to before. Baseline: `rtk git diff main -- test/autonomous/container_volumes_cli_test.exs` shows setup lines only (no assertion changed, per T004), and that file passes
- [X] T030 Grep `CLAUDE.md`, `docs/`, and `scripts/` for leftover "no configuration from a target" / "no target pack" wording and `83` collisions; fix stragglers

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (1)**: none
- **Foundational (2)**: after Setup; blocks all stories (T002 → T003; T004–T007 need T001; T008 after T003–T007)
- **US1 (3)**: after Foundational
- **US2 (4)**: after Foundational; T013 → T014 → T015 (same file, sequential)
- **US3 (5)**: after US2 (needs the rules to exercise)
- **US4 (6)**: after US2 (needs a valid file path); T021 same file as T013–T015, so after them
- **US5 (7)**: independent of code; can run any time after Foundational
- **Polish (8)**: after all stories

### Story Dependencies

- US1: none beyond Foundational
- US2: none beyond Foundational
- US3: uses US2's rules
- US4: uses US2's validity gate
- US5: none

### Within Each Story

Tests before implementation; validator rules before the CLI assertions that depend on them.

### Parallel Opportunities

- T004–T007 (four different files)
- T011 and T012; T019 and T020
- T023–T026 (four docs)
- US5 (T022–T026) in parallel with US2–US4 by a second developer

---

## Parallel Example: Foundational fixtures

```bash
Task: "Update container_volumes_cli_test.exs setup with version = 1 (T004)"
Task: "Update container_engine_cli_test.exs setup with version = 1 (T005)"
Task: "Update container_published_cli_test.exs setup with version = 1 (T006)"
Task: "Update make_target in scripts/container-smoke.sh (T007)"
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Phase 1 Setup
2. Phase 2 Foundational
3. Phase 3 US1: stop and validate that a target with no file exits 83 and creates nothing

### Incremental Delivery

1. Setup + Foundational → wrapper hook and fixtures green
2. US1 → refusal gate (MVP)
3. US2 → valid files accepted
4. US3 → all-violations reporting
5. US4 → drift warnings, checkout-only
6. US5 → constitution 9.0.0 and docs
7. Polish → full suite, quickstart, smoke

---

## Notes

- All new tests are hermetic: temp git repos, stub `docker`, `python3 -I`.
- No Elixir `lib/` change and no store change (schema stays v10).
- `init` is delivered by a later slice; the 83 message names it anyway (spec Assumptions).
- Commit after each task or logical group.
