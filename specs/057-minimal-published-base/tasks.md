---

description: "Task list for feature 057 - Minimal published base"
---

# Tasks: Minimal published base

**Input**: Design documents from `/specs/057-minimal-published-base/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R11), data-model.md, contracts/ (build-definition, runtime-check, workflow), quickstart.md

**Tests**: Requested by FR-014 and FR-015 (default-suite guard tests). Test tasks are included and edit existing files only. Default suite stays hermetic (`StubDocker`, no Docker, no network).

**Organization**: Grouped by user story. Shared files (`ci.yml`, `image-runtime-check.sh`, the three test files) are edited by several stories, so tasks touching the same file are sequential (no `[P]`).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1–US5 from spec.md
- Run Elixir through mise: `mise exec -- mix test <file>`; prefix git with `rtk`

## Path Conventions

Repository root. Edited: `docker-bake.hcl`, `scripts/ci/image-runtime-check.sh`, `.github/workflows/ci.yml`, `test/autonomous/{ci_bake_guard,ci_workflow_guard,image_runtime_check_cli}_test.exs`, `docs/container.md`, `docs/runbook.md`, `CLAUDE.md`. Untouched (FR-013): `Dockerfile`, `compose*.yaml`, `scripts/autonomous`, `scripts/container-entrypoint.sh`, `scripts/ci/publish-images.sh`, `test/fixtures/ci_target/`, `lib/`.

---

## Phase 1: Setup

**Purpose**: Establish a green baseline before editing.

- [X] T001 Run `mise exec -- mix test test/autonomous/ci_bake_guard_test.exs test/autonomous/ci_workflow_guard_test.exs test/autonomous/image_runtime_check_cli_test.exs` and confirm all pass on the stacked branch (baseline for the three files edited below)

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: The one script change the minimal base forces, so `start`/`entrypoint` do not fail on a base without `Xvfb` (research R2, contracts/runtime-check.md `start`).

**⚠️ CRITICAL**: Must land before any story, or SC-002 fails on the first CI run.

- [X] T002 In `scripts/ci/image-runtime-check.sh` `start`, pass `-e AUTONOMOUS_DISPLAY_VIEWER=1` only when kind is `fixture`; for `dev`, `release`, `release-any` pass neither `AUTONOMOUS_DISPLAY_VIEWER` nor `AUTONOMOUS_DISPLAY`. Leave the rest of the argv unchanged.
- [X] T003 In `test/autonomous/image_runtime_check_cli_test.exs`, assert via `StubDocker` that `start dev|release|release-any` argv has no `AUTONOMOUS_DISPLAY_VIEWER` and `start fixture` has it (depends on T002)

**Checkpoint**: `mise exec -- mix test test/autonomous/image_runtime_check_cli_test.exs` passes.

---

## Phase 3: User Story 1 - Published release image is the minimal base (Priority: P1) 🎯 MVP

**Goal**: CI builds a release image with no browser, display stack, Android SDK, container client, `sudo` or `mise`, and proves it with a new `minimal` runtime check (FR-001..FR-006, FR-015).

**Independent Test**: Quickstart §2–§3: `docker buildx bake -f docker-bake.hcl ci --load`; no `dev.autonomous.variants` label; `image-runtime-check.sh minimal release|release-any` prints 8 `ok` lines each.

### Tests for User Story 1

- [X] T004 [P] [US1] In `test/autonomous/ci_bake_guard_test.exs`: assert `_published` `args` keys are exactly `UID` and `GID` (both `"1000"`); no non-comment line names `WITH_WEB`, `WITH_DESKTOP`, `WITH_DOCKER`, `WITH_ANDROID`, `WITH_AGENT_ROOT`, `EXTRA_APT_PACKAGES`, `PLAYWRIGHT_VERSION`, `DOCKER_VERSION`; no non-comment line names `dev.autonomous.variants`; OCI ×4, `dev.autonomous.uid|gid`, `dev.autonomous.identity=any` still present; invert the existing "published flavor builds web in" test (contracts/build-definition.md invariants 1–4)
- [X] T005 [US1] In `test/autonomous/image_runtime_check_cli_test.exs`, add `minimal` tests per contracts/runtime-check.md: `minimal release` all-ok stub gives 8 `ok` lines in group order (browsers, container-client, display, android, sudo, toolchain, env, present) and exit 0; stub reporting a `docker` binary gives `FAIL minimal release (1000:1000): container-client found: …`, exit 1, other groups still printed; `minimal release-any` line carries `1003:1004`; `minimal dev`, `minimal fixture`, `minimal` with no kind give exit 2; no recorded container gives `FAIL … no container recorded` (depends on T003)

### Implementation for User Story 1

- [X] T006 [P] [US1] Edit `docker-bake.hcl` per research R1 and contracts/build-definition.md: `_published` `args` = `UID`, `GID` only; remove `WITH_WEB`, `WITH_DESKTOP`, `WITH_DOCKER` and label `dev.autonomous.variants`; rewrite the header comment (published base is minimal; capabilities come from a target's `.autonomous.toml`). Keep targets `dev`, `release`, `engine` and group `ci`.
- [X] T007 [US1] Add `minimal <kind>` to `scripts/ci/image-runtime-check.sh` (depends on T002, T005): accept only `release|release-any` (else usage on stderr, exit 2); `require_running`; one `docker exec` script printing one `ok|FAIL minimal <kind> (<uid>:<gid>): <group> <detail>` line per group in the research R3 table (`browsers`, `container-client`, `display`, `android`, `sudo`, `toolchain`, `env`, `present`); `env` group reads `docker inspect` image config, not exec env; run all groups, exit 1 if any failed; add `minimal release|release-any` to the usage text
- [X] T008 [US1] In `.github/workflows/ci.yml` add `Runtime check release - minimal` and `Runtime check release-any - minimal` to `images` (after matching `entrypoint`, before `identity`) and `Runtime check release - minimal` to `publish` (after `Runtime check release - entrypoint`), per contracts/workflow.md
- [X] T009 [US1] In `test/autonomous/ci_workflow_guard_test.exs` assert `minimal release` appears in `images` and `publish`, `minimal release-any` in `images`, `minimal` with any other kind nowhere (contracts/workflow.md invariant 2) (depends on T008)

**Checkpoint**: Bake guard, CLI and workflow guard tests pass. US1 is verifiable by quickstart §2–§3.

---

## Phase 4: User Story 2 - Declared capability works on the new base (Priority: P1)

**Goal**: `browsers`, `display`, `viewer` run only against the spec 056 fixture, which builds capabilities from its `.autonomous.toml` on the minimal base (FR-007, FR-009, FR-014).

**Independent Test**: Quickstart §4: fixture built on `autonomous-release:ci` passes `entrypoint`, `browsers`, `display`, `viewer`, `manager`, `package`, `docker`.

### Tests for User Story 2

- [X] T010 [US2] In `test/autonomous/ci_workflow_guard_test.exs` assert `image-runtime-check.sh browsers|display|viewer <kind>` appears only with `<kind>` = `fixture` in every job, and that fixture steps (build, start, entrypoint, browsers, display, viewer, manager, package, docker, always-run stop) are unchanged; update existing `dev`/`release`/`release-any` step expectations to drop the three removed steps (contracts/workflow.md invariants 1, 4) (depends on T009, same file)

### Implementation for User Story 2

- [X] T011 [US2] In `.github/workflows/ci.yml` remove `Runtime check dev|release|release-any - browsers|display|viewer` from `images` and `Runtime check release - browsers|display|viewer` from `publish`; leave every fixture step as is (depends on T008, same file)

**Checkpoint**: Workflow guard passes; no capability step targets a non-fixture kind.

---

## Phase 5: User Story 3 - No capability declared starts without browsers (Priority: P1)

**Goal**: `start` and `entrypoint` pass on `dev`, `release`, `release-any` with no capability installed (FR-010).

**Independent Test**: Quickstart §3: `start`, `entrypoint` pass; `minimal` `browsers` and `container-client` report `ok none`.

- [X] T012 [US3] Run quickstart §2–§3 locally against the built `autonomous-release:ci` (both identities): confirm `start`, `entrypoint`, `minimal`, `identity`, `worktree` pass and `browsers release` fails as fixture-only. Fix any script gap found in `scripts/ci/image-runtime-check.sh` (depends on T006, T007)

**Checkpoint**: A start with no capability declared is proven on the real image, not only by `StubDocker`.

---

## Phase 6: User Story 4 - Publish summary reports release image size (Priority: P2)

**Goal**: The only size/summary output is the existing `### Published images` table; no variants text (FR-008, SC-007).

**Independent Test**: `grep -n 'local-only\|Image variants\|web, desktop, docker' .github/workflows/ci.yml` returns nothing; table in `scripts/ci/publish-images.sh` still has a `size` column.

### Tests for User Story 4

- [X] T013 [US4] In `test/autonomous/ci_workflow_guard_test.exs` assert no step named `Report published and local-only variants` and no workflow line containing `Image variants`, `local-only` or `web, desktop, docker` (contracts/workflow.md invariant 3) (depends on T010, same file)

### Implementation for User Story 4

- [X] T014 [US4] In `.github/workflows/ci.yml` delete the `publish` step `Report published and local-only variants` (depends on T011, same file). Do not edit `scripts/ci/publish-images.sh`.

**Checkpoint**: Workflow guard passes; summary has one table row per published image with a size.

---

## Phase 7: User Story 5 - Documentation tells a target how to migrate (Priority: P2)

**Goal**: A target maintainer finds the migration instruction in the docs alone (FR-011, FR-012, SC-006).

**Independent Test**: `grep -n 'web,desktop,docker' docs/container.md docs/runbook.md` returns nothing; both docs name `web`, `desktop`, `docker`, `[image.capabilities]`, `.autonomous.toml`.

- [X] T015 [P] [US5] In `docs/container.md` section *Published images (049)* replace the *One flavor* and *Local-only variants* bullets with a *Minimal base* bullet (contents per FR-001, exclusions per FR-002) and a *Migration* bullet (declare `web`, `desktop` or `docker` under `[image.capabilities]` in `.autonomous.toml`; every capability, system package and toolchain is available on a published base through that file; `--viewer` needs `desktop = true`; engine needs `docker = true`, research R8). In the example block of the same section, annotate the `--published 0.4.0 --docker --viewer` line so it states the target must declare `desktop = true` and `docker = true` under `[image.capabilities]` (without them the start exits 2 for `--viewer` and 5 for `--docker`). Do not describe the published image as carrying web, desktop or container-client content.
- [X] T016 [P] [US5] In `docs/runbook.md` *Cut a release* step 3, say the summary shows references and image sizes and lists no variants. Leave the unrelated "variants" use near line 1461.
- [X] T017 [P] [US5] Add one feature-057 paragraph to `CLAUDE.md` (minimal published base, bake args UID/GID only, label removed, `minimal` runtime-check step, `browsers|display|viewer` fixture-only in CI, no `lib/`/store change, schema stays v10, see `specs/057-minimal-published-base/`). In the same file, edit the feature 049 paragraph (*CI/CD pipeline*): replace `WITH_WEB|DESKTOP|DOCKER=1` in the `docker-bake.hcl` description with "UID/GID 1000 only; the published flavor was replaced by the minimal base in 057", so no paragraph says the published image carries web, desktop or container-client content (FR-012)

**Checkpoint**: Docs grep (quickstart §6) returns no match.

---

## Phase 8: Polish & Cross-Cutting Concerns

- [X] T018 Run `mise exec -- mix format --check-formatted` and `mise exec -- mix test` (full default suite, warnings as errors)
- [X] T019 Confirm untouched files are unchanged: `rtk git diff --stat main -- Dockerfile compose.yaml scripts/autonomous scripts/container-entrypoint.sh scripts/ci/publish-images.sh test/fixtures/ci_target lib` shows no change from this slice (FR-013)
- [X] T020 Run quickstart §4 (fixture on the new base) and record the measured fixture build duration for the PR description (research R10, `images` job `timeout-minutes: 60`). Also record in the PR description the size of `autonomous-release:ci` built from this branch and from the stacked base branch (`docker image inspect -f '{{.Size}}'`), so SC-003 (release image smaller than the previous flavor) has a recorded comparison before the first publish

---

## Dependencies & Execution Order

### Phase Dependencies

- Setup (P1) → Foundational (P2) → stories. T002 blocks all stories.
- US1 → US2 → US4 are sequential only through shared files (`ci.yml`: T008 → T011 → T014; workflow guard: T009 → T010 → T013; CLI test: T003 → T005).
- US3 (T012) needs T006 and T007. US5 docs are independent of all code stories.
- Polish after all desired stories.

### Within Each Story

- Guard test written first where possible; expect failure until the matching edit lands (T004 before T006; T005 before T007; T009 after T008 only because it asserts the workflow text).

### Parallel Opportunities

- T004 and T006 (different files) can run in parallel with each other and with T002.
- T015, T016, T017 (three different doc files) all parallel, and parallel with US1–US4 work.

## Parallel Example

```bash
# After T001, in parallel:
Task: "T004 bake guard test in test/autonomous/ci_bake_guard_test.exs"
Task: "T006 edit docker-bake.hcl"
Task: "T002 start env change in scripts/ci/image-runtime-check.sh"
# Docs, any time:
Task: "T015 docs/container.md"  Task: "T016 docs/runbook.md"  Task: "T017 CLAUDE.md"
```

## Implementation Strategy

### MVP First (US1)

1. T001 baseline, T002–T003 foundational.
2. US1 (T004–T009): minimal base built and proven.
3. Validate with quickstart §2–§3, then continue.

### Incremental Delivery

1. Add US2 (T010–T011): non-fixture capability checks leave CI.
2. Add US3 (T012): real-image proof of capability-free start.
3. Add US4 (T013–T014): variants summary step removed.
4. Add US5 (T015–T017): migration docs. Then Polish (T018–T020).

## Notes

- `data-model.md` defines image contents, build fields and CI steps, with no constrained entity fields, so no `Entity.field` citations apply.
- R8 (misleading exit-5 hint for `--published --docker` without `docker = true`) is deferred to a follow-up per FR-013; no task here.
- Commit after each task or logical group.
