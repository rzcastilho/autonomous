---

description: "Task list for feature 056: fixture target image in CI"
---

# Tasks: Fixture target image in CI

**Input**: Design documents from `/specs/056-fixture-target-image-in-ci/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R12), data-model.md, contracts/runtime-check.md, contracts/workflow-images.md, quickstart.md

**Tests**: Requested by the spec (FR-019 guard tests, FR-020 CLI tests). Default suite stays hermetic: no Docker, no network.

**Organization**: Grouped by user story. Stories share two files (`scripts/ci/image-runtime-check.sh`, `.github/workflows/ci.yml`), so edits to those files are sequential, never `[P]` against each other.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- **[Story]**: US1–US5 from spec.md

## Path Conventions

Repo root. Fixture in `test/fixtures/ci_target/`. CI script in `scripts/ci/`. Workflow in `.github/workflows/ci.yml`. Tests in `test/autonomous/`.

Untouched on purpose (FR-017, FR-018, FR-021, FR-022): `scripts/target_image.py`, `scripts/target_file.py`, `scripts/capabilities*`, `scripts/autonomous`, `Dockerfile`, `docker-bake.hcl`, `scripts/ci/publish-images.sh`, `scripts/ci/registry.py`, `.github/workflows/retention.yml`, the `publish` job, everything under `lib/`.

---

## Phase 1: Setup (Fixture Files)

**Purpose**: Commit the fixture target. Every story consumes it.

- [X] T001 Create manager file `test/fixtures/ci_target/bin/fixture-tool`: POSIX `sh`, prints `fixture-tool 1`, exits 0, git mode 0755 (data-model.md "Fixture manager file"). Set the mode with `chmod 0755` and confirm with `git ls-files -s`.
- [X] T002 Create fixture target file `test/fixtures/ci_target/.autonomous.toml` exactly as in data-model.md "Fixture target file" (`version = 1`; `apt = ["jq"]`; `setup = ["jq --version && fixture-tool"]`; `web = { playwright = "1.49.1" }`, `desktop = true`, `docker = true`, `android = false`; one `[[image.manager]]` `fixture` with `install`, `files`, `run`, `path`; `install` and `run` are both required by the validator). Cite data-model.md rules for `[image.capabilities].web.playwright` (equals `Dockerfile` `ARG PLAYWRIGHT_VERSION`, R7). Do not add a `.autonomous.toml` at the repo root.
- [X] T003 Verify locally: `python3 -I scripts/target_file.py check --repo "$PWD/test/fixtures/ci_target" --print-capabilities` exits 0 and prints `web=1.49.1 desktop=1 android=0 docker=1` (quickstart §2). Confirm the `Dockerfile` `ARG PLAYWRIGHT_VERSION` value is `1.49.1`; if not, set the fixture to that value.

---

## Phase 2: Foundational (Runtime-Check Script Plumbing)

**Purpose**: The `fixture` kind in `scripts/ci/image-runtime-check.sh`. Blocks every story. Existing kinds `dev`, `release`, `release-any` stay byte-identical.

- [X] T004 In `scripts/ci/image-runtime-check.sh`, add kind `fixture`: identity from `AUTONOMOUS_CHECK_ANY_IDENTITY` (default `1003:1004`), same validation as `release-any` (numeric, not root, not `1000:1000`), container name `autonomous-ci-fixture`, state under `$BASE/fixture/`, every line labelled `fixture (<uid>:<gid>)` (contracts/runtime-check.md "Kind", R3, R4, R10). Make existing `entrypoint`, `browsers`, `display`, `viewer` accept it without changing their definitions (FR-011).
- [X] T005 In `scripts/ci/image-runtime-check.sh`, add `start fixture`: fail `no fixture image recorded (run build first)` when `$BASE/fixture/image` is absent; otherwise run like `start release` with the recorded tag as image and `AUTONOMOUS_IMAGE=<tag>`, no network, no credentials, no sockets, no published ports, `AUTONOMOUS_DISPLAY_VIEWER=1`. `start fixture <image>` is a usage error (contracts/runtime-check.md "Subcommands", "Usage errors").
- [X] T006 In `scripts/ci/image-runtime-check.sh`, add `stop fixture`: log tail (30 lines), `docker rm -f` the container, `docker image rm` every image labelled `dev.autonomous.kind=target-image` and `dev.autonomous.segment=<recorded segment>`, remove the state dir (use `sudo -n` when needed), always exit 0, also with no state at all (FR-015, R10).
- [X] T007 In `scripts/ci/image-runtime-check.sh`, add usage errors for the new subcommands: `build|manager|package|docker` with a kind other than `fixture`, wrong argument counts, `<dir>` without `.autonomous.toml`, and `<tool>`/`<pkg>` not matching `[A-Za-z0-9._+-]+` (exit 2, usage on stderr). Keep the forbidden list (no `--privileged`, no socket/credential mounts, no `docker push|tag|login`).

**Checkpoint**: `start`/`stop`/usage for `fixture` exist; subcommands `build`, `manager`, `package`, `docker` are added in the story phases below.

---

## Phase 3: User Story 3 - Invalid fixture fails at validation before any build (Priority: P2)

**Goal**: Fixture validated by the operator validator before any image build in the job.

**Independent Test**: Add `bogus = 1` under `[image]`: the `images` job fails at the validation step, lists `image.bogus`, and no build has started.

- [X] T008 [P] [US3] Create `test/autonomous/ci_fixture_guard_test.exs` (hermetic, `async: true`, module `Autonomous.CiFixtureGuardTest`, style as `ci_bake_guard_test.exs`). Tests: fixture validates via `System.cmd("python3", ["-I", "scripts/target_file.py", "check", "--repo", fixture, "--print-capabilities"])` (skip with a clear tag if python < 3.11, as `target_file_py_test` does) and prints `web=1.49.1 desktop=1 android=0 docker=1`; fixture enables `web`, `desktop`, `docker`, not `android`; exactly one manager with `install`, `run`, ≥ 1 `files` and ≥ 1 `path`, exactly one `apt`, exactly one `setup` (data-model.md validation table, FR-019); manager file exists and is mode 0755 in git; no `.autonomous.toml` at repo root (R1).
- [X] T009 [US3] In `.github/workflows/ci.yml`, `images` job: add step `Validate fixture target file` right after `actions/checkout`, before `Free disk space`: `python3 -I scripts/target_file.py check --repo "$GITHUB_WORKSPACE/test/fixtures/ci_target" --print-capabilities` (contracts/workflow-images.md "New steps", FR-005).
- [X] T010 [US3] In `test/autonomous/ci_workflow_guard_test.exs`, add a test: in the `images` job body, the offset of `Validate fixture target file` is lower than the offset of `docker buildx bake` (contracts/workflow-images.md "Invariants"). The `build fixture` ordering is asserted in T022, once T012 has added that step.

**Checkpoint**: invalid fixture fails before any build; guard proves ordering.

---

## Phase 4: User Story 1 - Broken recipe fails at the fixture build (Priority: P1) 🎯 MVP

**Goal**: A target image is built from the fixture on `autonomous-release:ci`; a failing step is named.

**Independent Test**: Break the `web` recipe's browser install (quickstart §4 row 1): `build fixture` fails, names `capability: web`, shows the last 40 lines, no later check runs, cleanup runs.

- [X] T011 [US1] In `scripts/ci/image-runtime-check.sh`, add `build fixture <dir> <base>`: write `segment` (`ci-fixture-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}`) before building; run `python3 -I scripts/target_image.py ensure --repo <abs dir> --segment <segment> --base <base> --state-root $BASE/fixture/state`; on exit 0 write the tag to `$BASE/fixture/image` and print `ok build fixture (…): image <tag>`; on non-zero pass stderr through and print `FAIL build fixture (…): target image build failed (exit <n>)`, exit 1 (contracts/runtime-check.md, FR-006, FR-007, R10). No push, no tag for a registry (FR-008).
- [X] T012 [US1] In `.github/workflows/ci.yml`, `images` job: add step `Fixture target image - build` after `Runtime check release-any - stop`: `scripts/ci/image-runtime-check.sh build fixture "$GITHUB_WORKSPACE/test/fixtures/ci_target" autonomous-release:ci` with `env: BUILDX_BUILDER: default` (R2, R11). No `if:`, so later fixture steps skip on failure.
- [X] T013 [US1] In `.github/workflows/ci.yml`, `images` job: add step `Runtime check fixture - stop` last in the job: `scripts/ci/image-runtime-check.sh stop fixture` with `if: always()` (FR-015, US1 scenario 3). Place it after the check steps added in later phases; if those steps are not yet present, add it now and insert the later steps before it.
- [X] T014 [US1] In `test/autonomous/image_runtime_check_cli_test.exs` (uses `StubDocker`), add tests: `build fixture` ok prints `ok build fixture (…)` with the tag and writes `image`; `build fixture` with a failing stub prints `FAIL build fixture` and exit 1, writes no `image`; `build fixture` with wrong args, a dir without `.autonomous.toml`, or a non-fixture kind exits 2 with usage; `start fixture` without a recorded image fails with `no fixture image recorded`; `start fixture <image>` exits 2; `stop fixture` with no state exits 0 (FR-020).

**Checkpoint**: MVP. Recipe breakage fails CI at the fixture build with cleanup.

---

## Phase 5: User Story 5 - Healthy pipeline proves manager, package and docker (Priority: P1)

**Goal**: Three new checks run against the fixture image under `1003:1004`.

**Independent Test**: Quickstart §3: `manager`, `package`, `docker` each print `ok … fixture (1003:1004): …`. Negative rows in quickstart §4 make the matching check fail.

- [X] T015 [US5] In `scripts/ci/image-runtime-check.sh`, add `manager fixture <tool>`: via the account shim (`dexec`), walk `$AUTONOMOUS_TARGET_PATH:$PATH` and take the first `<dir>/<tool>` that exists (`[ -e ]`); none ⇒ FAIL `<tool> not on the session PATH`; `[ -x ]` false for the identity ⇒ FAIL `<tool> is not executable by <id>`; run it, non-zero ⇒ FAIL `<tool> exited <n>`; ok names the resolved path. Do not rely on `command -v` alone (it skips non-executable files) (contracts/runtime-check.md, FR-012).
- [X] T016 [US5] In `scripts/ci/image-runtime-check.sh`, add `package fixture <pkg>`: `docker exec <c> dpkg-query -W -f='${Status}' <pkg>` must contain `install ok installed`; FAIL `<pkg> is not installed` (FR-013).
- [X] T017 [US5] In `scripts/ci/image-runtime-check.sh`, add `docker fixture`: under `dexec` run `docker --version`, `docker compose version`, `docker buildx version`; print one `ok docker fixture (…): <component> <first line>` per component; FAIL names the component and its first output line; exit 1 if any failed; no daemon, no network (FR-013a).
- [X] T018 [US5] In `.github/workflows/ci.yml`, `images` job: add steps `Runtime check fixture - manager` (`… manager fixture fixture-tool`), `Runtime check fixture - package` (`… package fixture jq`), `Runtime check fixture - docker` (`… docker fixture`) before `Runtime check fixture - stop` (contracts/workflow-images.md).
- [X] T019 [US5] In `test/autonomous/image_runtime_check_cli_test.exs`, add tests with `StubDocker`: `manager` ok, FAIL not on PATH, FAIL not executable, FAIL exit code; `package` ok and FAIL not installed; `docker` ok for three components and FAIL naming the failing component; usage errors for bad names and non-fixture kinds (FR-014, FR-020).

**Checkpoint**: manager tool, package and docker client are proven on the fixture image.

---

## Phase 6: User Story 2 - Base change that removes a dependency fails CI (Priority: P1)

**Goal**: Existing `browsers`, `display`, `viewer` checks run against the fixture image, with the container ready first.

**Independent Test**: Quickstart §4 base-break rows: removing a package a recipe needs fails the build or a runtime check; an intact base passes all checks.

- [X] T020 [US2] In `.github/workflows/ci.yml`, `images` job: add steps `Runtime check fixture - start` (`… start fixture`), `Runtime check fixture - entrypoint` (`… entrypoint fixture`), `Runtime check fixture - browsers`, `Runtime check fixture - display`, `Runtime check fixture - viewer` (`… <check> fixture`) between `Fixture target image - build` and `Runtime check fixture - manager`. No `if:` (FR-010, FR-011).
- [X] T021 [US2] In `test/autonomous/image_runtime_check_cli_test.exs`, add a test that `entrypoint|browsers|display|viewer` accept kind `fixture`, use identity `1003:1004` (override via `AUTONOMOUS_CHECK_ANY_IDENTITY`), and reject `1000:1000`/root/non-numeric values for the fixture kind. Existing `dev`/`release`/`release-any` tests stay unchanged and green.

**Checkpoint**: base-image coupling covered by build plus runtime checks.

---

## Phase 7: User Story 4 - Fixture never reaches the registry (Priority: P2)

**Goal**: Nothing about the fixture is pushed, published or left on the runner; `publish` unchanged.

**Independent Test**: Inspect workflow: no `fixture`/`ci_target`/`autonomous-target-` in `publish` or any other workflow. Pipeline on `main` adds exactly today's tags.

- [X] T022 [US4] In `test/autonomous/ci_workflow_guard_test.exs`, add tests: every fixture step from contracts/workflow-images.md exists in `images` with the exact name and run line, in order; the offset of `Validate fixture target file` is lower than the offset of `build fixture` (moved here from T010); the build step sets `BUILDX_BUILDER: default` and carries no cache input (no `cache-from`, `cache-to`, `--cache` or `actions/cache` in that step, FR-009); `if: always()` appears only on `… - stop` steps (now including `fixture`); no line of the `publish` job and no other workflow contains `fixture`, `ci_target` or `autonomous-target-`; `publish` keeps `needs: [compile, format, test, images]`; the `manager` tool argument equals the fixture's manager tool name and the `package` argument equals its single `apt` entry (cross-check against the fixture file). Existing rule tests (no `docker login`/`--push`/`packages: write` in `images`, every `--network` is `none`, GitHub-owned SHA-pinned `uses:`, no `pull_request_target`, only `GITHUB_TOKEN`) must stay green (FR-016, FR-017, FR-019).
- [X] T023 [US4] In `test/autonomous/image_runtime_check_cli_test.exs`, extend the existing forbidden-argv test to the new subcommands: no `--privileged`, no socket/credential mounts, no forbidden env names, no `--network` other than `none` on `start`, no `docker push|tag|login` in any `fixture` run; `build fixture` argv contains no registry reference (FR-008).

**Checkpoint**: registry exposure guarded by the default suite.

---

## Phase 8: Polish & Cross-Cutting Concerns

- [X] T024 Add Playwright pin guard to `test/autonomous/ci_fixture_guard_test.exs`: fixture `web.playwright` equals `ARG PLAYWRIGHT_VERSION=` in `Dockerfile`; failure message names both versions (FR-004, R7). Sequence after T008 (same file); may run alongside T025 and T026.
- [X] T025 [P] Document the CI fixture in `docs/container.md` (what it proves, where it lives, local repro) and `docs/runbook.md` (reading a fixture failure: validation vs build vs check; stop cleanup; Android stays local-smoke only).
- [X] T026 [P] Add one feature-056 paragraph to `CLAUDE.md` (after the feature-055 section): fixture dir, `fixture` kind with `build|manager|package|docker`, validation before build, `BUILDX_BUILDER=default`, never pushed, no `lib/` or store change (schema stays v10).
- [X] T027 Run `mise exec -- mix format --check-formatted` and `mise exec -- mix test test/autonomous/ci_fixture_guard_test.exs test/autonomous/ci_workflow_guard_test.exs test/autonomous/image_runtime_check_cli_test.exs test/autonomous/ci_bake_guard_test.exs` (the bake guard, unchanged, is the FR-018 proof that the published base is untouched); then the full `mise exec -- mix test`. Fix failures; report any unrelated flake honestly.
- [ ] T028 Confirm `python3` on the `ubuntu-latest` runner is ≥ 3.11 on the first CI run (R9). If older, add `actions/setup-python` pinned by commit SHA before `Validate fixture target file` and record the pin in `action-pins.md`; keep `ci_workflow_guard_test` green.
- [ ] T029 Run quickstart.md §3 and §4 locally against a built `autonomous-release:ci` (needs Docker); revert every negative break. Record results in the PR.
- [ ] T030 Measure the cold-cache `images` job duration in CI and record it in the PR (SC-007). Raise `timeout-minutes` (60) once, with the measurement, only if needed.
- [ ] T031 After the first push pipeline on `main` with this change, list the GHCR package versions and tags (`gh api` on the org packages) before and after; confirm the added set equals what `publish` added before 056 and contains no fixture image, tag or repository (`autonomous-target-*`). Record the result in the PR (SC-004).

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (1)**: none.
- **Foundational (2)**: after Setup. Blocks all stories (script plumbing).
- **US3 (3)**: after Setup (needs fixture). Independent of Foundational for T008–T010; T009/T010 edit workflow/test files.
- **US1 (4)**: after Foundational. MVP.
- **US5 (5)**: after Foundational; workflow steps after T013 (insert before `stop`).
- **US2 (6)**: after US1 (needs build step and `start`).
- **US4 (7)**: after US1, US5, US2 (asserts the full step list).
- **Polish (8)**: after stories. T028–T030 need CI/Docker. T031 needs the merge to `main`.

### Story completion order

US3 → US1 (MVP) → US5 → US2 → US4. US3 and US1 can proceed in either order. US2 and US5 workflow steps both edit `ci.yml`; do them sequentially.

### Within-file sequencing

- `scripts/ci/image-runtime-check.sh`: T004 → T005 → T006 → T007 → T011 → T015 → T016 → T017.
- `.github/workflows/ci.yml`: T009 → T012 → T013 → T018 → T020.
- `test/autonomous/image_runtime_check_cli_test.exs`: T014 → T019 → T021 → T023.
- `test/autonomous/ci_workflow_guard_test.exs`: T010 → T022.
- `test/autonomous/ci_fixture_guard_test.exs`: T008 → T024.

## Parallel Opportunities

- Setup is sequential: T001 → T002 (needs the `files` entry) → T003.
- T008 `[P]` with Foundational script tasks (different file).
- T025, T026 `[P]` with each other and with T024 (different files; T024 follows T008).
- Test tasks in different files (T008, T010, T014) can run alongside script edits once their targets exist.

### Parallel example

```text
# After Setup:
Task: "T004–T007 plumbing in scripts/ci/image-runtime-check.sh"
Task: "T008 fixture guard test in test/autonomous/ci_fixture_guard_test.exs"
# Polish:
Task: "T025 docs/container.md + docs/runbook.md"
Task: "T026 CLAUDE.md paragraph"
```

## Implementation Strategy

### MVP first (US3 + US1)

1. Setup (T001–T003), Foundational (T004–T007).
2. US3 validation (T008–T010), US1 build + stop (T011–T014).
3. **Stop and validate**: break the `web` recipe, confirm fixture build fails naming the step and cleanup runs.

### Incremental delivery

US5 (manager, package, docker) → US2 (browsers/display/viewer on fixture) → US4 (registry guards) → Polish and measurements.

## Notes

- `publish`, `lib/`, `target_image.py`, `target_file.py`, `Dockerfile`, `docker-bake.hcl` are never edited.
- Commit after each task or logical group. Do not commit `.specify/feature.json` changes unrelated to this feature.
