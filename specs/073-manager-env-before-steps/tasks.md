---

description: "Task list for 073 — Manager environment in effect during its own steps"
---

# Tasks: Manager environment in effect during its own steps

**Input**: Design documents from `/specs/073-manager-env-before-steps/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R7), data-model.md, contracts/target-image-order.md, quickstart.md

**Tests**: INCLUDED. FR-011 requires them (self-install `run`, env-scoped writes, unchanged final environment, tag change). Write each story's tests first and watch them fail.

**Organization**: grouped by user story (US1 P1, US2 P2, US3 P3). Every Elixir command runs through mise: `mise exec -- mix …`. `warnings_as_errors` is on. No store, `lib/` or console change (schema stays v14).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- **[Story]**: US1–US3; Setup, Foundational and Polish carry none
- Data-model citations are `data-model.md` + the table/invariant named; the canonical rule lives there, not here

## Path Conventions

Single repo. Generator: `scripts/target_image.py`. Tests: `test/autonomous/target_image_py_test.exs` (drives the script with `StubDocker`). Docs: `docs/container.md`, `docs/runbook.md`, `CLAUDE.md`, `specs/053-target-image-build/contracts/target-image.md`. Paths are repo-root relative.

---

## Phase 1: Setup

**Purpose**: green baseline and a recorded pre-073 reference for the equality proof

- [X] T001 Run the baseline and confirm green before any edit: `mise exec -- mix test test/autonomous/target_image_py_test.exs test/autonomous/container_target_image_cli_test.exs test/autonomous/target_file_py_test.exs`
- [X] T002 Capture the pre-073 reference sequence for the I1 test: in `test/autonomous/target_image_py_test.exs`, add (next to the existing helpers near line 58) a `env_lines(df)` helper returning every `ENV …` line of a generated Dockerfile in file order, and a fixture `two_manager_file/0` (manager A: `install = ["echo a-install"]`, `files = ["a.toml"]`, `run = ["echo a-run"]`, `path = ["/opt/a/bin"]`, `env = { A_HOME = "/opt/a" }`; manager B: `install = ["echo b-install"]`, `run = ["echo b-run"]`, `path = ["/opt/b/bin"]`, `env = { B_HOME = "/opt/b" }`; `setup = ["echo setup"]`) plus a `seed_two_manager!(repo)` helper that writes the file and commits `a.toml` (any bytes) so the `files` digest resolves. Every `install`/`run`/`setup` command is a distinct literal so T004/T013 can locate each by `String.contains?/2`. Run it against the **unchanged** generator and paste the resulting `ENV` sequence as a literal list constant `@pre_073_env_sequence` (data-model.md Invariants I1)

---

## Phase 2: Foundational (blocking prerequisites)

None. The change is one function and one constant; no shared infrastructure precedes the stories.

---

## Phase 3: User Story 1 — A manager's own `run` commands find its binary and use its variables (Priority: P1) 🎯 MVP

**Goal**: a manager's `env` and `path` are in effect for its own `install` and `run` commands (FR-001, FR-002, FR-005, FR-008).

**Independent Test**: the generated Dockerfile for the single self-installing manager of quickstart §2 places `ENV` lines before the first `install` `RUN`; a real build of that fixture exits 0 and `/opt/selfinst/data/ok` exists.

### Tests for User Story 1 (write first, expect failure)

- [X] T003 [P] [US1] In `test/autonomous/target_image_py_test.exs` update `"full file follows the normative order"` (line ~245): move the `ENV MISE_DATA_DIR=…` and `ENV PATH="/opt/mise/shims:/opt/mise/bin:${PATH}"` markers ahead of `curl -fsSL https://mise.run | sh`, ENV MISE_DATA_DIR before the PATH line (contract rule 1)
- [X] T004 [P] [US1] Add I3 test `"a manager's ENV lines sit between the previous manager's last run and its own first install"` using `two_manager_file/0` (T002): assert index order `A.env < A.path < A.install < A.COPY < A.run < B.env < B.path < B.install` (data-model.md Invariants I3, FR-001, FR-002)
- [X] T005 [P] [US1] Add test `"a manager with only env or only path still applies it before its first instruction"` covering the edge case of a manager with `files` and no `install`/`run`: its `ENV` precedes its `COPY`/`WORKDIR` (spec Edge Cases)
- [X] T006 [P] [US1] Add I2 test `"a manager with neither env nor path emits no ENV and keeps its step sequence"`: compare the instruction list for that manager against the pre-073 order (`install…`, `COPY…`, `WORKDIR`, `run…`) (data-model.md Invariants I2, FR-005)
- [X] T007 [P] [US1] Add test `"moved ENV lines are not printed steps"`: the step table JSON and the build's `autonomous: step` lines are identical in labels and BuildKit ordinals for the `mise` fixture, no entry for any `ENV` (FR-008, research R3). Extend the existing step-table test at line ~365/406 rather than duplicating it. Also add a legacy-builder case modelled on `"legacy builder `Step k/n :` lines map the same way"` (line ~425) but over the `mise` fixture (`full_repo/1`): feed `Step k/n :` lines in the **new** instruction order (the two manager `ENV` lines now before `curl -fsSL https://mise.run | sh`) and assert the printed `step` lines name `mise: curl -fsSL https://mise.run | sh` and `mise: mise install` — the shifted legacy ordinals still resolve to the right labels (data-model.md "Step table")
- [X] T007a [P] [US1] Add test `"a self-installing manager's env is set before the install that reads it"` (C1 hermetic stand-in for SC-001/SC-004): fixture shaped like `agentic-crypto-trader` — manager `mise` with `install = ["curl -fsSL https://mise.run | sh"]`, `run = ["mise install"]`, `path = ["/opt/mise/bin", "/opt/mise/shims"]`, `env = { MISE_INSTALL_PATH = "/opt/mise/bin/mise", MISE_DATA_DIR = "/opt/mise" }`; assert the `ENV` line carrying `MISE_INSTALL_PATH=` and the `ENV PATH="/opt/mise/bin:/opt/mise/shims:${PATH}"` line both precede the `RUN` containing `mise.run` and the `RUN` containing `mise install` (spec US1 scenarios 3–4, FR-001, FR-002). Real-build proof stays T009/T026

### Implementation for User Story 1

- [X] T008 [US1] In `scripts/target_image.py` `generate/4` (manager loop, lines ~323–344): move the `env` block (`d.add("ENV " + …, counted=False, step=False)`) and the `path` block (`ENV PATH="…:${PATH}"`, `counted=False, step=False`) to the top of the per-manager iteration, before the `install` loop, keeping `env` before `path`. Do not touch labels, `registries=plan.registries`, or the `q/1` escaping (research R1, R2, R5; contract `target-image-order.md`). T003–T007a pass
- [X] T009 [US1] Real-build proof (quickstart §2): create the `selfinst` fixture in a scratch git repo outside the repo tree, run `python3 scripts/target_image.py ensure --repo <scratch> --segment t073 --base autonomous-release:local --state-root ~/.autonomous`, then `docker run --rm <tag> test -f /opt/selfinst/data/ok`. Expect exit 0, file under `/opt/selfinst/data`, not under `/opt/autonomous/home` (FR-001, SC-001). Record the observed output in the PR description; if Docker is unavailable on the host, say so and rely on T003–T007 plus the CI `images` job
- [X] T010 [US1] Run `mise exec -- mix test test/autonomous/target_image_py_test.exs`; the only expected red tests (T003–T007a must be green) are the two `generator == 1` pins (fixed in US3)

**Checkpoint**: self-installing managers build; US1 is independently demonstrable.

---

## Phase 4: User Story 2 — Later managers, setup and sessions see exactly what they see today (Priority: P2)

**Goal**: the final image environment is provably unchanged (FR-003, FR-004, FR-009; SC-002).

**Independent Test**: for the two-manager + setup fixture, the generated `ENV` sequence equals `@pre_073_env_sequence` captured before the change, and `AUTONOMOUS_TARGET_PATH` is unchanged.

### Tests for User Story 2

- [X] T011 [P] [US2] Add I1 test `"final ENV sequence equals the pre-073 sequence"`: for `two_manager_file/0`, assert `env_lines(df) == @pre_073_env_sequence` (relative order of every manager `ENV`, capability `ENV`, and the closing `AUTONOMOUS_TARGET_PATH`/`CLAUDE_CLI_PATH` line) (data-model.md Invariants I1, FR-004, SC-002, research R2)
- [X] T012 [P] [US2] Add test `"final PATH order is B's directories, then A's, then the base's"`: fold the `ENV PATH="…:${PATH}"` lines of `two_manager_file/0` in order and assert the resulting prefix order; assert `AUTONOMOUS_TARGET_PATH` lists the entries in file order as before (spec US2 scenario 1, FR-003)
- [X] T013 [P] [US2] Add test `"setup sees manager env and path"`: in `two_manager_file/0`, assert every manager `ENV` line precedes the first `setup` `RUN` (spec US2 scenario 2, FR-003)
- [X] T014 [P] [US2] Add test `"validation and declared environment JSON are unchanged"`: `target_file.py check` output and the `--declared-out` JSON (`managers[].name|files|path|env`) for `two_manager_file/0` equal the existing expectations (reuse the assertions at line ~1535; add only the multi-manager case) (FR-009)

### Implementation for User Story 2

- [X] T015 [US2] No generator edit expected (research R2). Run T011–T014; if any fails, fix `scripts/target_image.py` so the relative order of every `ENV` line is the pre-073 order, never by changing the expected constants. Then run `mise exec -- mix test test/autonomous/session_path_test.exs test/autonomous/session_env_inheritance_test.exs test/autonomous/declared_environment_test.exs` to confirm session path/env surfaces are untouched (spec US2 scenario 3)

**Checkpoint**: US1 + US2 green; final environment proven equal.

---

## Phase 5: User Story 3 — Operators know the image rebuilds once and why (Priority: P3)

**Goal**: every target rebuilds exactly once after upgrade, announced by the existing start line; docs and the 053 contract show the new order (FR-006, FR-007, FR-010; SC-003).

**Independent Test**: an image whose tag was computed with `G = 1` is not reused; the start prints `building (changed: image recipe)`; the next start reports `reused`.

### Tests for User Story 3

- [X] T016 [P] [US3] In `test/autonomous/target_image_py_test.exs` change the two generator pins: line ~162 `"generator" => 1` → `2` (tag/hash test) and line ~1374 `assert web["inputs"]["generator"] == 1` → `2` (FR-007, research R4)
- [X] T017 [P] [US3] Add test `"an image built by generator 1 is not reused after 073"`: seed `StubDocker` with the tag computed for the same file under `G = 1` (recompute the hash with `"generator" => 1` in the test, as the `canonical/1` helper does at line ~157), run `ensure`, assert a build ran and stderr contains `building (changed: image recipe)\n`; then call `ensure` a second time with `target_images: [old, p["tag"]]` (where `p = plan(repo)` under `G = 2`) — `StubDocker` keeps no state between calls, so the new tag must be seeded explicitly — and assert stderr contains `#{p["tag"]} reused` and no `docker build` argv was recorded (SC-003). Model on `"a new generator version alone reads as image recipe"` (line ~678)

### Implementation for User Story 3

- [X] T018 [US3] In `scripts/target_image.py` raise `G = 1` → `G = 2` (line 39) and extend the comment to name 073 ("2: a manager's env/path precede its own install/run, feature 073"). T016–T017 pass
- [X] T019 [P] [US3] Amend `specs/053-target-image-build/contracts/target-image.md` (per-manager block, lines ~34–40): move the two manager `ENV` lines above the `install` `RUN`, relabel as in `contracts/target-image-order.md` ("Per manager, file order (normative from 073)"), and add the amendment note under the block verbatim from that contract (FR-006, research R6)
- [X] T020 [P] [US3] Update `docs/container.md` "Layers" bullet (lines ~122–126): per manager, `ENV` (env then path) first, then install, `COPY` of its `files`, run; then `setup`… (FR-006, US3 scenario 2). Add one sentence to the "Tag" bullet that the generator version (now 2) is in the hash
- [X] T021 [P] [US3] Add a short note to `docs/runbook.md` in the target-image start-output section (near line ~1998, "Reading the start output"): after upgrading to 073 each target shows `building (changed: image recipe)` once, then `reused`; a manager's `env`/`path` now apply to its own `install`/`run`, so a workaround that spells out the binary's full path and inline variables may be removed (and still works) (US3, spec Assumptions)
- [X] T022 [P] [US3] Add a `## Manager env before its steps (feature 073)` section to `CLAUDE.md`, directly after "Target image build (feature 053)": `generate/4` emits a manager's `ENV <env>` and `ENV PATH` before its `install`; uncounted/unprinted; generator `G = 2` forces one rebuild (`image recipe`); final environment unchanged (R2); no store change (v14), no constitution change (R7); tests `target_image_py_test`; see `docs/container.md`, `docs/runbook.md`, `specs/073-manager-env-before-steps/`
- [X] T023 [US3] Init proof build (FR-010): confirm `scripts/target_init.py ensure`-based check 3 reaches the generator only through `target_image.py ensure` (`grep -n "target_image" scripts/target_init.py`); no edit expected. Run `mise exec -- mix test test/autonomous/target_init_py_test.exs test/autonomous/init`

**Checkpoint**: all three stories complete; docs match the generator.

---

## Phase 6: Polish & Cross-Cutting Concerns

- [X] T024 Run the broader image suites: `mise exec -- mix test test/autonomous/target_image_py_test.exs test/autonomous/container_target_image_cli_test.exs test/autonomous/capability_recipes_test.exs test/autonomous/ci_fixture_guard_test.exs` and `mise exec -- mix compile --warnings-as-errors`; expect all green (host-only env failures noted in memory `macos-full-suite-env-failures` are not regressions)
- [X] T025 [P] CI fixture decision (plan "Design notes"): do **not** extend `test/fixtures/ci_target/.autonomous.toml` — its manager's `run` installs `fixture-tool` itself, so a by-name call would need `image-runtime-check.sh` changes outside this feature. Real-build proof is quickstart §2 (T009). Record this decision in the PR description; confirm `scripts/ci/image-runtime-check.sh build fixture test/fixtures/ci_target <base>` is still expected to pass unchanged (quickstart §5)
- [X] T026 [P] Manual checks from `quickstart.md` §3 (one-time rebuild, then `reused`) and §4 (`agentic-crypto-trader` with `run = ["mise install"]` on `release --published edge`) when a container host and the target are available; otherwise state they were not run. SC-001/SC-004 are **manual-only acceptance** (external target, published `edge` base): the PR description MUST say whether §4 ran and its outcome; the hermetic stand-in is T007a
- [X] T027 Validate every task above is checked and `git status` shows only: `scripts/target_image.py`, `test/autonomous/target_image_py_test.exs`, `specs/053-target-image-build/contracts/target-image.md`, `docs/container.md`, `docs/runbook.md`, `CLAUDE.md`, and `specs/073-manager-env-before-steps/`

---

## Dependencies & Execution Order

- **Phase 1** → **US1** → **US2** → **US3** → **Polish**. No Foundational phase.
- **US1 before US2**: US2's tests prove the output of US1's generator change. T002's pre-073 constant MUST be captured before T008 edits the generator.
- **US3** depends on US1 only for the Dockerfile shape; T018 (`G = 2`) is independent of T008 but sequenced after so the US1 checkpoint can run against `G = 1` without the two pinned-generator failures hiding real ones.
- Within a story: tests first (expect failure), then the implementation task.
- T008 and T018 both edit `scripts/target_image.py` — not `[P]` with each other. All test tasks edit one file (`target_image_py_test.exs`) so `[P]` there means "independent test bodies"; apply the edits in one pass if working serially.

## Parallel Opportunities

- US1 tests T003–T007a (independent test bodies, one file).
- US2 tests T011–T014.
- US3 docs T019, T020, T021, T022 (four different files) can run in parallel with each other once T018 is decided.
- Polish T025, T026.

### Parallel example: User Story 3 docs

```text
T019 specs/053-target-image-build/contracts/target-image.md
T020 docs/container.md
T021 docs/runbook.md
T022 CLAUDE.md
```

## Implementation Strategy

**MVP = User Story 1** (T001–T010, incl. T007a): the generator change alone unblocks the failing start. Ship order for review: US1 (fix) → US2 (equality proof, no code) → US3 (generator bump + docs). Do not ship US1 without US3's `G = 2`: without it a target whose old image is cached would keep its pre-073 image and never see the fix, so merge them in one PR.

## Notes

- Total tasks: 28 (Setup 2, US1 9, US2 5, US3 8, Polish 4).
- No constrained data-model fields exist (build-time only; `data-model.md` lists invariants I1–I3, cited in T004, T006, T011).
- The constitution needs no amendment (research R7); do not edit `.specify/memory/constitution.md`.
