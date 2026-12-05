---

description: "Task list for feature 053 — target image build"
---

# Tasks: Target image build

**Input**: Design documents from `specs/053-target-image-build/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/ (wrapper-cli.md, target-image.md, session-path.md), quickstart.md

**Tests**: Included. The plan's Testing section and the constitution's Quality & Test Discipline require hermetic tests for every new script, wrapper path and pure module. Real builds run only in the by-hand smoke target.

**Organization**: Tasks are grouped by user story. Story phases follow spec priority (P1: US1, US2, US3; P2: US4, US5; P3: US6).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependency on an incomplete task)
- **[Story]**: User story the task belongs to (US1–US6)

## Path Conventions

Single Elixir project with host-side scripts: `scripts/`, `lib/autonomous/`, `test/autonomous/`, `test/support/`, compose overlays at the repository root. Run every Elixir command through `mise exec --`.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Governance amendment, new files and the documented exit code

- [X] T001 Amend `.specify/memory/constitution.md` to 10.0.0 (MAJOR; bump rationale cites the 9.0.0 precedent): Principle III gains (a) manager `files` named by `.autonomous.toml` are build inputs, copied verbatim and never interpreted by the orchestrator, and (b) target-declared commands run only inside an image build, as root, with no host path, no credential and no privilege beyond the build; update the Sync Impact Report (plan.md Constitution Check, Complexity Tracking)
- [X] T002 [P] Create `scripts/target_image.py` skeleton: stdlib only, Python ≥ 3.11 guard (exit 2 like `scripts/target_file.py`), `argparse` subcommand `ensure` with `--repo --segment --base --state-root`, constant `G` (generator version), all human output to stderr, tag to stdout (contracts/target-image.md)
- [X] T003 [P] Create `compose.target-image.yaml` setting `image: "${AUTONOMOUS_TARGET_IMAGE}"`, `pull_policy: never` and `environment.AUTONOMOUS_IMAGE` for `dev`, `console` and `release` (contracts/wrapper-cli.md § compose.target-image.yaml)
- [X] T004 [P] Add exit code **84** ("the target image build failed", feature 053) to the exit-code header comment of `scripts/autonomous` (FR-020)

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Image inputs, tag and test harness that every story depends on

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [X] T005 Extend `test/support/stub_docker.ex` with scripted outcomes for `image inspect -f '{{.Id}}'` (`:base_id`), `image inspect <tag>` existence and base `Config.User`/`Config.WorkingDir` (`:target_images`, `:base_config`), `build` (`:build` → `{exit, output}` streamed in BuildKit plain format, recording argv and the context directory listing), `image ls` with label filters, `image rm`, and `ps -a -q --filter ancestor=` (plan.md test/support)
- [X] T006 [P] Write hash/tag tests in `test/autonomous/target_image_py_test.exs` (via `System.cmd("python3", ["-I", …])`, temp repos from `test/support/target_file_case.ex`): canonical inputs per data-model.md `Image inputs.generator|base|image|files`; tag `autonomous-target-<repo-segment>:<hash16>` per data-model.md `Image tag`, including segment sanitization to `[a-z0-9._-]`; four category digests per data-model.md `Target image labels.dev.autonomous.target.{base,packages,managers,setup}`
- [X] T007 Implement input computation, canonical JSON (`sort_keys=True`, `separators=(",", ":")`, `ensure_ascii=False`), `sha256` hashing, tag derivation and category digests in `scripts/target_image.py`, citing data-model.md `Image inputs.*`, `Image tag` and `Target image labels.*`; base ID via `docker image inspect -f '{{.Id}}'`, failure exits 1 with `autonomous: could not inspect base image <base>` (research R2, R3)

**Checkpoint**: Tag computable for any validated target file; stub docker ready

---

## Phase 3: User Story 1 - A session finds the target's tools without installing anything (Priority: P1) 🎯 MVP

**Goal**: Every `shell`/`console`/`release` runs in an image built from `.autonomous.toml`; sessions see the manager `path` first and the agent CLI still works

**Independent Test**: Declare a `mise` manager with `files = ["mise.toml"]`, start, and run each tool from `mise.toml` in the container with no install (quickstart rows 1–3); hermetically, the generated Dockerfile and the launch env `PATH` match the contracts

### Tests for User Story 1

> Write these tests first and confirm they fail before implementation

- [X] T008 [P] [US1] Add Dockerfile generation tests to `test/autonomous/target_image_py_test.exs`: normative order of FR-007 (FROM, `USER root`, LABEL, prepare, packages, per-manager install → COPY → WORKDIR → run → ENV env → ENV PATH, setup, closing ENV `AUTONOMOUS_TARGET_PATH`/`CLAUDE_CLI_PATH`, agent CLI check, restore base USER/WORKDIR); exec-form JSON quoting of commands with quotes and newlines; `HOME=/opt/autonomous/home`; version-only file yields prepare, LABEL, ENV and closing steps only; `AUTONOMOUS_TARGET_PATH` empty when no `path` (contracts/target-image.md § Generated Dockerfile)
- [X] T009 [P] [US1] Add step-table and step-line tests to `test/autonomous/target_image_py_test.exs`: labels per data-model.md `Build step` (`packages: …`, `<manager>: <command>`, `setup: <command>`, `agent CLI check`); BuildKit `#<v> [<k>/<n>]` and legacy `Step <k>/<n> :` lines map to one `autonomous: step` line per step; COPY/ENV/WORKDIR/USER/LABEL never printed; raw output goes to `build.log` only; `building (first image of this segment)` then `built` lines (research R9, FR-014, FR-014a, FR-014b)
- [X] T010 [P] [US1] Create `test/autonomous/session_path_test.exs` with the contract table of contracts/session-path.md (nil when both prefixes unset/empty, ordering volume → target → inherited, deduplication keeping first occurrence, empty segments dropped), citing data-model.md `Session PATH prefix.AUTONOMOUS_VOLUME_PATH|AUTONOMOUS_TARGET_PATH|PATH`
- [X] T011 [P] [US1] Extend `test/autonomous/session_env_inheritance_test.exs`: existing no-`PATH` assertions hold when neither variable is set (FR-027 byte-identical); with `AUTONOMOUS_TARGET_PATH` set, every builder (phase, implement chunk, remediation, auto-remediation, describe) puts the target dirs first in launch env `PATH`, `--settings` JSON carries no `PATH`, and `ClaudeAgentSDK.Process.__env_vars__/1` passes it to the CLI; update the module doc
- [X] T012 [P] [US1] Create `test/autonomous/container_target_image_cli_test.exs` (StubDocker): `shell` order `target_file_check` → `require_image` → identity → `target_image.py ensure` → engine/volumes/run; `console`/`release`/`release --published` order including the 75 check before ensure; `--base` is `$DEV_IMAGE`, `$RELEASE_IMAGE` or the published ref (FR-005); `compose.target-image.yaml` follows `compose.published.yaml` and no later overlay sets `image:`; `AUTONOMOUS_TARGET_IMAGE` exported from ensure's stdout; `engine_preconditions` and `volumes_prepare` see the target tag (contracts/wrapper-cli.md § Start sequence)
- [X] T013 [P] [US1] Add FR-026 cases to `test/autonomous/container_target_image_cli_test.exs`: `build`, `stop` (no `--purge`), `port`, `viewer`, `remote`, `rpc`, `reset-cache`, `volumes`, `test` never invoke `target_image.py` nor `docker build`

### Implementation for User Story 1

- [X] T014 [US1] Implement Dockerfile, step table and context generation in `scripts/target_image.py` (temporary directory with `Dockerfile`, step table, `files/<rel>`; LABEL values from T007; base USER/WORKDIR read from `docker image inspect`; closing `ENV AUTONOMOUS_TARGET_PATH`/`CLAUDE_CLI_PATH=/usr/local/bin/claude` and `agent CLI check` step `setpriv --reuid=65534 --regid=65534 --clear-groups env HOME=/tmp /usr/local/bin/claude --version`) per contracts/target-image.md and research R5, R7 (depends on T007)
- [X] T015 [US1] Implement the build run in `scripts/target_image.py`: `docker build --progress=plain -t <tag> -f <ctx>/Dockerfile <ctx>`, output streamed to `<state-root>/target-images/<segment>/build.log` (replaced per build), step lines mapped from the step table, `building (first image of this segment)` / `built` lines, tag to stdout on success (FR-014, FR-014a, FR-014b, research R9) (depends on T014)
- [X] T016 [P] [US1] Create pure `lib/autonomous/session_path.ex` with `prefixed/1` per contracts/session-path.md (`@spec`, no side effects)
- [X] T017 [US1] Wire `SessionPath.prefixed/1` into `PhaseRequest.session_metadata/1` in `lib/autonomous/phase_request.ex`: read `AUTONOMOUS_VOLUME_PATH`, `AUTONOMOUS_TARGET_PATH`, `PATH` with `System.get_env/1`; add `"PATH"` to the `"claude"` `:env` map only when non-nil; leave `settings` untouched (depends on T016)
- [X] T018 [US1] Add `target_image_ensure <base ref>` to `scripts/autonomous`: call `python3 "$root/scripts/target_image.py" ensure --repo --segment --base --state-root`, capture the tag from stdout, export `AUTONOMOUS_TARGET_IMAGE`, append `-f compose.target-image.yaml` after `compose.published.yaml`; propagate non-zero exit (contracts/wrapper-cli.md § target_image_ensure)
- [X] T019 [US1] Place `target_image_ensure` in the `shell`, `console` and `release` start paths of `scripts/autonomous` after the identity lookup; for `console`/`release`, move the exit-75 live check ahead of the build; make `engine_preconditions` and `volumes_prepare` use the target tag (contracts/wrapper-cli.md § Start sequence, research R12) (depends on T018)
- [X] T049 [US1] Add entrypoint step `target_path_strip` to `scripts/container-entrypoint.sh` as the first step (before `account_identity`), plus smoke hook `target-path`: remove each `AUTONOMOUS_TARGET_PATH` directory from `PATH` (first match, order kept) so helpers and `vm_exec` run on the base toolchain; no-op when `AUTONOMOUS_TARGET_PATH` is empty (contracts/session-path.md § Entrypoint)
- [X] T050 [P] [US1] Test the entrypoint step via its smoke hook: with `AUTONOMOUS_TARGET_PATH=/t/a:/t/b` and `PATH=/t/a:/t/b:/usr/bin`, later steps see `PATH=/usr/bin`; empty `AUTONOMOUS_TARGET_PATH` leaves the environment unchanged
- [X] T020 [US1] Update exact docker-call-sequence assertions broken by the new start step in existing wrapper tests (`test/autonomous/container_published_cli_test.exs`, `container_target_file_cli_test.exs`, `container_volumes_cli_test.exs`, `container_engine_cli_test.exs`, `container_remote_cli_test.exs` and any other `container_*_cli_test.exs` that fails) (depends on T019)

**Checkpoint**: A start builds the target image and sessions get the manager `path` first; MVP usable

---

## Phase 4: User Story 2 - The image is rebuilt only when its inputs change (Priority: P1)

**Goal**: Unchanged inputs reuse the image; any real change builds a new one and says what changed; concurrent starts of one target build once

**Independent Test**: Start twice with no change (second prints `reused`, no build); change one version in `mise.toml` and confirm a new tag and `changed: manager files` (quickstart rows 4–6, 11)

### Tests for User Story 2

- [X] T021 [P] [US2] Add normalization tests to `test/autonomous/target_image_py_test.exs`: comment, whitespace and key-order edits keep the tag (SC-004); one version change in a manager file, an `[image]` change, a base ID change, and a manager or command reorder each change the tag; `[run]`-style content outside `[image]` does not (FR-002–FR-004)
- [X] T022 [P] [US2] Add reuse and "what changed" tests to `test/autonomous/target_image_py_test.exs`: existing tag prints `autonomous: image    <tag> reused`, runs no `docker build`, writes the tag to stdout; build line lists categories per data-model.md `Target image labels` "What changed" table (`base`, `packages`, `manager files`, `setup`, `image recipe`, `first image of this segment`) against the segment's most recently created other target image
- [X] T023 [P] [US2] Add lock tests to `test/autonomous/target_image_py_test.exs`: a held `build.lock` prints the wait line and blocks; a second `ensure` after the first build reuses; different segments use different lock files (FR-024, FR-025)
- [X] T024 [P] [US2] Add the second exit-75 check case to `test/autonomous/container_target_image_cli_test.exs`: a live `autonomous-<segment>` container appearing during ensure refuses with 75 before any `up` (contracts/wrapper-cli.md step 8)

### Implementation for User Story 2

- [X] T025 [US2] Implement the reuse path in `scripts/target_image.py`: after the lock, `docker image inspect <tag>` success prints the reuse line, writes the tag and exits 0 (FR-006, contracts/target-image.md step 3)
- [X] T026 [US2] Implement the per-segment `fcntl.flock` on `<state-root>/target-images/<segment>/build.lock` in `scripts/target_image.py`: non-blocking try, wait line, blocking acquire, held across tag check, build and cleanup, released on exit or signal (research R8)
- [X] T027 [US2] Implement the "what changed" comparison in `scripts/target_image.py`: list segment images by labels per data-model.md `Target image labels.dev.autonomous.kind|dev.autonomous.segment`, pick the most recently created other image, compare category labels, render `(changed: …)` or `(first image of this segment)` (research R10, FR-015)
- [X] T028 [US2] Repeat the exit-75 live check after `target_image_ensure` in the `console`/`release` paths of `scripts/autonomous` (FR-025, research R12)

**Checkpoint**: Repeated starts reuse; changes rebuild with an accurate changed list

---

## Phase 5: User Story 3 - A failed build refuses the start and says where (Priority: P1)

**Goal**: A failing step exits 84, names the step, shows a 40-line tail and the log path, and leaves nothing behind

**Independent Test**: Declare `setup = ["false"]`, start, check exit 84, the named step, tail, log path and zero new containers/networks/volumes (quickstart row 7)

### Tests for User Story 3

- [X] T029 [P] [US3] Add failure-block tests to `test/autonomous/target_image_py_test.exs`: failing step taken from the `#<v> ERROR` vertex for packages, `<manager>: <command>` and `setup: <command>`; fallback to the last started unfinished step, then `build`; exactly the last 40 log lines; full log path line; closing `nothing was started; fix .autonomous.toml and retry`; exit 84; no `image rm` call; a following `ensure` builds again (FR-020–FR-023, contracts/target-image.md § Failure)
- [X] T030 [P] [US3] Add wrapper failure cases to `test/autonomous/container_target_image_cli_test.exs`: ensure exit 84 propagates as 84 with no `compose up`, `network create`, `volume create` or store write after it; base inspect failure propagates exit 1 (FR-022, SC-005)

### Implementation for User Story 3

- [X] T031 [US3] Implement failure classification and the failure block in `scripts/target_image.py`: parse ERROR vertex to step label via the step table, fallback rules, 40-line tail from `build.log`, log path, exit 84, never remove an image (research R9, FR-021)
- [X] T032 [US3] Ensure `scripts/autonomous` exits 84 from `target_image_ensure` before any container, network or volume is created, and the existing `--rm` identity container is the only prior docker run (FR-022)

**Checkpoint**: All P1 stories done

---

## Phase 6: User Story 4 - Tools work under any non-root user (Priority: P2)

**Goal**: Everything a manager installs on its `path` runs for an arbitrary non-root UID, proven at build

**Independent Test**: Start under UID 1003 with `--published <ref>` and run a manager-installed tool (quickstart row 8); hermetically, the Dockerfile carries both permission steps

### Tests for User Story 4

- [X] T033 [P] [US4] Add permission-step tests to `test/autonomous/target_image_py_test.exs`: `permissions` step (`chmod -R a+rX /opt/autonomous`) always present; `permissions check` present only with `path` entries and runs as `setpriv --reuid=65534 --regid=65534 --clear-groups`; its failure is named `permissions: <path entry>: <file>` per data-model.md `Build step` (research R6)

### Implementation for User Story 4

- [X] T034 [US4] Generate the `permissions` and `permissions check` closing steps in `scripts/target_image.py` (directory searchable, every root-executable entry `test -x` for 65534, first miss fails with the named step), and add both to the step table (FR-010, research R6)

**Checkpoint**: Published images under any UID keep working on the target layer

---

## Phase 7: User Story 5 - Build commands run in isolation (Priority: P2)

**Goal**: Declared commands see no host path and no credential; the context holds only the declared manager files

**Independent Test**: `setup = ["ls / /home; env"]`, read `build.log`, find no target/state-root path and no publishing variable (quickstart row 9); hermetically, argv and context contents

### Tests for User Story 5

- [X] T035 [P] [US5] Add isolation tests to `test/autonomous/target_image_py_test.exs`: recorded `docker build` argv has no `--secret`, `--ssh`, `--build-arg`, `--build-context`, `-v` or `--network`; Dockerfile has no `# syntax=`, `ARG` or `--mount`; context holds `Dockerfile`, the step table and `files/<rel>` only, never other target files (`README.md`, `.git`, `.autonomous.toml`); context directory is removed after success, failure and interrupt (FR-008, FR-009, SC-008, SC-009)

### Implementation for User Story 5

- [X] T036 [US5] Harden `scripts/target_image.py`: build argv fixed to the contract form, context copy limited to declared manager files at repository-relative paths, `try/finally` plus SIGINT/SIGTERM handling to remove the context directory (contracts/target-image.md § Guarantees, research R4)

**Checkpoint**: Untrusted target files cannot reach host paths or credentials at build

---

## Phase 8: User Story 6 - Old images do not pile up (Priority: P3)

**Goal**: Successful builds remove the segment's unused older images; `stop --purge` removes all of them

**Independent Test**: Build three images for one segment, confirm only the latest remains, then `stop --purge` leaves none (quickstart rows 6, 10)

### Tests for User Story 6

- [X] T037 [P] [US6] Add cleanup-selection tests to `test/autonomous/target_image_py_test.exs`: after success, other images with labels per data-model.md `Target image labels.dev.autonomous.kind|dev.autonomous.segment` are removed with `docker image rm` (never `-f`); images used by any container (`ps -a -q --filter ancestor=`) kept; other segments and the base untouched; removal failure prints the warning and keeps exit 0; `removed <ref>` lines (FR-016, FR-018)
- [X] T038 [P] [US6] Add `stop --purge` cases to `test/autonomous/container_target_image_cli_test.exs`: after `down -v` and volume removal, lists by kind+segment labels, removes each with `docker image rm`, prints `<ref> removed`, dies 1 on failure; plain `stop` removes no image (FR-017, contracts/wrapper-cli.md § stop --purge)

### Implementation for User Story 6

- [X] T039 [US6] Implement post-build cleanup in `scripts/target_image.py` inside the lock (research R10)
- [X] T040 [US6] Implement target-image removal in the `stop --purge` path of `scripts/autonomous` (contracts/wrapper-cli.md § stop --purge)

**Checkpoint**: All user stories independently functional

---

## Phase 9: Polish & Cross-Cutting Concerns

- [X] T041 [P] Add `target-image` subcommand to `scripts/container-smoke.sh` covering quickstart rows 1–12 with the fixture `.autonomous.toml` and `mise.toml` from quickstart.md
- [X] T042 [P] Update `docs/container.md`: target image tag, layers, build log location, exit 84, cleanup, `stop --purge`, dev-shape `/opt/mise` risk, dev-shape manager `MISE_*` env reaching the orchestrator's `mise exec`, the `target_path_strip` entrypoint step, and target-owned `mise` trust (research Risks)
- [X] T043 [P] Update `docs/runbook.md`: reading a failed build (step, tail, log), reuse vs build lines, wait line, purging target images
- [X] T044 [P] Update `docs/enforcement.md`: build isolation guarantees and the session `PATH` prefix; constitution 10.0.0 Principle III
- [X] T045 [P] Add a "Target image build (feature 053)" section to `CLAUDE.md` (script, overlay, exit 84, `SessionPath`, no store change, tests, smoke)
- [X] T046 Run `mise exec -- mix format --check-formatted` and `mise exec -- mix compile` (warnings as errors) and fix findings
- [X] T047 Run the full suite `mise exec -- mix test` and confirm green, including the quickstart hermetic set
- [X] T048 Run `scripts/container-smoke.sh target-image` by hand against a scratch target and record results (quickstart Real engine table)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: none
- **Foundational (Phase 2)**: depends on T002; blocks all stories
- **US1 (Phase 3)**: depends on Phase 2; MVP
- **US2 (Phase 4)**: depends on US1 (T015 build path, T019 start sequence)
- **US3 (Phase 5)**: depends on US1 (T015)
- **US4, US5 (Phases 6–7)**: depend on US1 (T014 generator); independent of each other
- **US6 (Phase 8)**: depends on US1 (T015) and US2 (T026 lock, T027 label listing)
- **Polish (Phase 9)**: after all stories

### Within Each Story

- Tests first, confirmed failing
- `scripts/target_image.py` tasks run sequentially (same file); wrapper tasks in `scripts/autonomous` run sequentially
- Elixir tasks (T016, T017) are independent of the Python and wrapper work

### Parallel Opportunities

- T002, T003, T004 in parallel after T001 (or with it)
- T006 alongside T005
- All US1 test tasks (T008–T013) in parallel; T016 in parallel with T014/T015 and T018
- US4 and US5 can proceed in parallel after US1, but their implementation tasks touch the same `scripts/target_image.py` and must be merged in sequence
- All Polish doc tasks (T041–T045) in parallel

---

## Parallel Example: User Story 1

```bash
# Tests together:
Task: "Dockerfile generation tests in test/autonomous/target_image_py_test.exs"   # T008
Task: "SessionPath table in test/autonomous/session_path_test.exs"                # T010
Task: "Launch env PATH cases in test/autonomous/session_env_inheritance_test.exs" # T011
Task: "Start order in test/autonomous/container_target_image_cli_test.exs"        # T012

# Implementation tracks:
Task: "Generator + build in scripts/target_image.py"         # T014 → T015
Task: "SessionPath + PhaseRequest in lib/autonomous/"        # T016 → T017
Task: "target_image_ensure in scripts/autonomous"            # T018 → T019 → T020
```

---

## Implementation Strategy

### MVP First (User Story 1)

1. Phase 1 + Phase 2
2. Phase 3 (US1): every start builds the target image; sessions see manager `path` first
3. Stop and validate: hermetic suite plus quickstart rows 1–3

### Incremental Delivery

1. US1, then US2 (reuse makes it usable day to day), then US3 (failure clarity): all P1
2. US4 and US5 (P2) harden for published images and untrusted files
3. US6 (P3) bounds disk use
4. Polish: docs, smoke, full suite

---

## Notes

- No store change (schema stays v10); no file written into a target or worktree; the tag is printed only (FR-019)
- Entrypoint `scripts/container-entrypoint.sh` gains only `target_path_strip` (T049; contracts/session-path.md § Entrypoint)
- Commit after each task or logical group
