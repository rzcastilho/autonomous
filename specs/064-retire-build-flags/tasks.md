---

description: "Task list for feature 064 - Retire build flags"
---

# Tasks: Retire build flags

**Input**: Design documents from `/specs/064-retire-build-flags/`

**Prerequisites**: plan.md, spec.md, research.md (R1-R14), data-model.md, contracts/wrapper-retired-flags.md, contracts/image-recipe.md, quickstart.md

**Tests**: Included. The spec (FR-014, FR-015a/b, SC-001..SC-006) and plan require hermetic CLI tests and guard tests, and the smoke checks move to fixture files.

**Organization**: By user story. Phase order follows the plan's sequencing (wrapper, image, sidecar, smoke, docs last so docs describe shipped behaviour), not strict priority order: US4 (docs, P1) is deliberately after US5 (smoke, P2).

**Toolchain**: run Elixir through `mise exec -- mix ...`; prefix git with `rtk`. `warnings_as_errors` is on.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: parallel (different files, no dependency on an incomplete task)
- Recipes `scripts/capabilities/*.sh` MUST NOT be edited (research R8, FR-015): their bytes feed the image hash. Stale comments in them stay on purpose.

---

## Phase 1: Setup

**Purpose**: Baseline before editing.

- [X] T001 Run `mise exec -- mix test` and record the green baseline; record `rtk git status` (only `.specify/feature.json` and `specs/064-retire-build-flags/` may differ)
- [X] T002 [P] Grep for every removed name to fix the edit list: `grep -rnE -- '--(web|desktop|android|apt|docker)\b|WITH_(WEB|DESKTOP|ANDROID|DOCKER)|EXTRA_APT_PACKAGES|PLAYWRIGHT_VERSION|engine_from_file|deferred_unknown' scripts Dockerfile compose*.yaml docker-bake.hcl lib test docs README.md QUICKSTART.md CLAUDE.md .env.example` (exclude `specs/0[0-5]*` and `specs/06[0-3]*` history)

---

## Phase 2: Foundational

**Purpose**: Nothing blocks across stories beyond the baseline; US1 (wrapper) and US2 (image) touch disjoint files and may start together.

**Checkpoint**: T001 green.

---

## Phase 3: User Story 1 - Removed flag refused, names its file key (Priority: P1) 🎯 MVP

**Goal**: `--web|--desktop|--android|--docker|--apt` refused on `build|shell|console|release` (also `--published`), exit 2 at parse time, naming every key; `PLAYWRIGHT_VERSION` refused by `build`; exit-79 build-only rule removed; engine sidecar decided by the file alone.

**Independent Test**: Each flag on each command, with and without `--published`: exit 2, correct key(s), empty `StubDocker` call log.

### Tests for User Story 1

- [X] T003 [US1] Rewrite `test/autonomous/container_build_options_test.exs`: replace the `--apt` accept/validate tests with refusal tests per `contracts/wrapper-retired-flags.md` - each of the five flags on `build|shell|console|release`, `--apt=v`, repeated `--apt`, trailing `--apt` with no value, two flags together (message names every key in argv order, de-duplicated), `--published <ref>` + flag (exit 2, not 79), unknown option after a retired flag (retired message) vs before (usage error), `stop --web` (unknown option, exit 2), `PLAYWRIGHT_VERSION=1.49.1 build` (exit 2, names `image.capabilities.web.playwright`, flag refusal reported first when both), env empty/unset not refused; every case asserts an empty `StubDocker` call log
- [X] T004 [P] [US1] Update `test/autonomous/container_published_cli_test.exs`: exit-79 build-only cases (`--android`, `--apt`) become exit-2 retired refusals; keep the 79 case for `--published` with a command other than `release`
- [X] T005 [P] [US1] Update `test/autonomous/container_capabilities_cli_test.exs`: flag + file combinations (for example `--docker` with `docker = true`) become retired refusals; scenario without flags unchanged
- [X] T006 [P] [US1] Update `test/autonomous/container_target_file_cli_test.exs` and `test/autonomous/container_target_image_cli_test.exs`: replace each removed-flag use with a fixture file declaration or drop it; assertions otherwise unchanged
- [X] T007 [P] [US1] Update `test/autonomous/container_engine_step_test.exs` for the reworded messages (names `image.capabilities.docker`, never `build --docker`), and `test/support/stub_docker.ex`: drop `WITH_*`/`EXTRA_APT_PACKAGES` env capture if unused after T003-T006

### Implementation for User Story 1

- [X] T008 [US1] In `scripts/autonomous` parse loop: add the `retired` list (keys per contract table; `--apt <v>` consumes its value; `--apt=<v>`; trailing `--apt`), scoped to `build|shell|console|release`; the `-*)` unknown branch emits the retired refusal when `retired` is non-empty; after the loop, non-empty `retired` dies exit 2 with the one-line message from `contracts/wrapper-retired-flags.md` (argv order, de-duplicated). Keep the 063 `--agent-root` refusal first
- [X] T009 [US1] In `scripts/autonomous`: after the retired check, `build` only dies exit 2 when `${PLAYWRIGHT_VERSION:-}` is non-empty (message per contract), before the compose-version probe
- [X] T010 [US1] In `scripts/autonomous` delete: `add_apt`, `apt_packages`, `with_web`, `with_desktop`, `with_android`, `deferred_unknown`, both `die 79` build-only branches (keep `die 79` for `--published` with a non-`release` command), the top-level `--docker` compose check, the top-level `--android` `kvm_overlay` call; call `kvm_overlay` from `capabilities_apply` under `cap_android` (research R5)
- [X] T011 [US1] In `scripts/autonomous`: `with_docker` set only by `capabilities_apply` from `cap_docker`; remove `engine_from_file`; `engine_preconditions` builds a missing local engine image through `target_image.py engine` for every local start; reword its two exit-5 messages to name `image.capabilities.docker` (contract "Exit-5 messages")
- [X] T012 [US1] In `scripts/autonomous` rewrite `build`: `docker compose -p autonomous-bootstrap -f compose.yaml build dev [release]` only, no `WITH_*`/`EXTRA_APT_PACKAGES` export, no `compose.engine.yaml`, no `engine` service
- [X] T013 [US1] In `scripts/autonomous` rewrite usage text and header comment (lines ~5-9, 21-40): remove `--apt`, `--docker`, `--android`, the `--web/--desktop/--android` note under `build`, "not combinable with --android, --apt", the 79 build-only wording; `--viewer` reads "(needs image.capabilities.desktop = true)"; `build [--release]`
- [X] T014 [US1] Run `mise exec -- mix test test/autonomous/container_build_options_test.exs test/autonomous/container_published_cli_test.exs test/autonomous/container_capabilities_cli_test.exs test/autonomous/container_target_file_cli_test.exs test/autonomous/container_target_image_cli_test.exs test/autonomous/container_engine_step_test.exs` and fix until green

**Checkpoint**: US1 independently testable; no removed flag is accepted anywhere.

---

## Phase 4: User Story 2 - Base image carries no optional capability (Priority: P1)

**Goal**: Dockerfile `base` has no capability block, extra-package block, capability ARG/ENV; `DOCKER_VERSION` stays only for the `engine` stage; recipes and pins guarded.

**Independent Test**: Guards pass; `scripts/autonomous build --release` image has no browser, display stack, docker client, Android SDK, `PLAYWRIGHT_*|NODE_PATH|ANDROID_*` env, no `/etc/autonomous/apt-packages` or `container-engine` record; `base-apt-packages` record present.

### Tests for User Story 2

- [X] T015 [P] [US2] Create `test/autonomous/retired_build_flags_guard_test.exs` (hermetic, default suite): Dockerfile has no ARG named `PLAYWRIGHT_VERSION|COMPOSE_VERSION|BUILDX_VERSION|ANDROID_*|WITH_*|EXTRA_APT_PACKAGES`, exactly one `ARG DOCKER_VERSION=` before the first `FROM`, none of the removed stages (`base-pre|cap-web-0|cap-web-1|desktop-stage|cap-android-0|cap-android-1`), `base` ENV sets only `DEBIAN_FRONTEND|AUTONOMOUS_CONTAINER|AUTONOMOUS_CONSOLE_IP|LANG` (no `PLAYWRIGHT_*|NODE_PATH|ANDROID_*`), no `/etc/autonomous/apt-packages` or `container-engine` write; `compose.yaml` interpolates none of the removed names
- [X] T016 [P] [US2] Update `test/autonomous/capability_recipes_test.exs` per research R9 and FR-015a/b: drop "recipe pin equals Dockerfile ARG default"; add the FR-015b guard (Dockerfile global `ARG DOCKER_VERSION=` equals `DOCKER_VERSION=` in `scripts/capabilities/docker.sh`, failure names both values); keep registry and recipe-byte assertions
- [X] T017 [P] [US2] Update `test/autonomous/ci_fixture_guard_test.exs`: Playwright pin in `test/fixtures/ci_target/.autonomous.toml` is exact `MAJOR.MINOR.PATCH`; Dockerfile has no `PLAYWRIGHT_VERSION` (the fixture declares no other pin: `docker`/`desktop`/`android` are booleans; recipe pin drift is guarded by T016's FR-015b check only)
- [X] T018 [P] [US2] Update `test/autonomous/ci_bake_guard_test.exs`: bake sets none of the removed names (keep `DOCKER_VERSION` unset-by-bake assertion)
- [X] T019 [P] [US2] Update `test/autonomous/base_apt_packages_guard_test.exs`: package grammar from `scripts/target_file.py` `APT_RE` (not the removed wrapper `add_apt`); `base-packages` list and `/etc/autonomous/base-apt-packages` record asserted in the single `base` stage; assert no extra-package block or record

### Implementation for User Story 2

- [X] T020 [US2] Edit `Dockerfile` per `contracts/image-recipe.md`: fold `base-pre` into `base`; delete global `ARG WITH_WEB`/`WITH_ANDROID`, stages `cap-web-0|1`, `desktop-stage`, `cap-android-0|1`; in `base` delete the `EXTRA_APT_PACKAGES`, `WITH_DOCKER`, `COMPOSE_VERSION`, `BUILDX_VERSION`, `WITH_DESKTOP`, `PLAYWRIGHT_VERSION`, `ANDROID_*` ARGs and re-declared `DOCKER_VERSION`, the extra-package `RUN`, the docker-client `RUN`, capability ENV; keep global `ARG DOCKER_VERSION` (engine stage), base-packages block, ssh known hosts, `scripts/android-emulator` copy; stage names `base|toolchain|dev|build|release|engine` unchanged
- [X] T021 [P] [US2] Edit `compose.yaml`: drop `WITH_WEB|WITH_DESKTOP|WITH_ANDROID|EXTRA_APT_PACKAGES|WITH_DOCKER|PLAYWRIGHT_VERSION` from `dev` and `release` `build.args`
- [X] T022 [P] [US2] Edit `docker-bake.hcl` "never set" comment to name only `DOCKER_VERSION`; targets unchanged
- [X] T023 [P] [US2] Edit `scripts/apt/base-packages` header comment (extra packages: `image.apt` in `.autonomous.toml`; list unchanged) and `scripts/capabilities.py` comment ("order of the base blocks in the Dockerfile" becomes registry order); comment-only
- [X] T024 [US2] Run `mise exec -- mix test test/autonomous/retired_build_flags_guard_test.exs test/autonomous/capability_recipes_test.exs test/autonomous/ci_fixture_guard_test.exs test/autonomous/ci_bake_guard_test.exs test/autonomous/base_apt_packages_guard_test.exs test/autonomous/target_image_py_test.exs` (tag fixtures unchanged proves recipe bytes untouched) until green

**Checkpoint**: US1 + US2 hold; image recipe minimal.

---

## Phase 5: User Story 3 - Capability from the file alone, sidecar follows (Priority: P1)

**Goal**: `docker = true` starts the sidecar (local: on-demand engine build; published: pull); no `docker` means no client, no sidecar, argv byte-identical to today's start without `--docker`.

**Independent Test**: Hermetic: `container_engine_cli_test` with and without `docker = true`; live: `container-smoke.sh engine` (Phase 6).

### Tests for User Story 3

- [X] T025 [US3] Update `test/autonomous/container_engine_cli_test.exs`: starts use a fixture `docker = true` instead of `--docker`; assert local start with missing `autonomous-engine:local` builds it via `target_image.py engine`; published start pulls the engine image; start without `docker` has no engine overlay/argv (byte-identical to the pre-064 no-flag argv); `build` argv has no `engine` service and no `compose.engine.yaml`; with `docker = true` and an agent image lacking a docker client, exit 5 whose message names `image.capabilities.docker` and never `build --docker` (FR-008a; same assertion for the missing-engine-image message where reachable via `StubDocker`); `--docker` on `shell|console|release` is the retired refusal naming `image.capabilities.docker`
- [X] T026 [US3] Run `mise exec -- mix test test/autonomous/container_engine_cli_test.exs test/autonomous/container_capabilities_cli_test.exs` until green

### Implementation for User Story 3

- [X] T027 [P] [US3] Reword `scripts/container-entrypoint.sh` messages that name `--docker`/`--desktop` to name `image.capabilities.docker` / `image.capabilities.desktop`
- [X] T028 [P] [US3] Reword the two hint messages in `scripts/android-emulator` to name `image.capabilities.android`
- [X] T029 [P] [US3] Reword header comments of `compose.engine.yaml`, `compose.engine-viewer.yaml`, `compose.published-engine.yaml`, `compose.android.yaml`, `compose.desktop-viewer.yaml` to name the file keys
- [X] T030 [P] [US3] Reword doc strings only (no behaviour): `lib/autonomous/container_engine.ex`, `lib/autonomous/web/container_engine_view.ex`, and the comment in `lib/autonomous/web/live/config_live.ex` ("started with `--docker`" becomes "started with the engine sidecar (`image.capabilities.docker`)"); run `mise exec -- mix compile` (warnings are errors)

**Checkpoint**: US1-US3 hold; wrapper, image, sidecar consistent.

---

## Phase 6: User Story 5 - Smoke checks through fixture files (Priority: P2)

**Goal**: Every smoke path that used a flag declares the capability in a fixture target file and asserts the same thing; a new `retired-flags` hook proves the refusals live.

**Independent Test**: `scripts/container-smoke.sh <hook>` passes for `us5`, `us6`, `sysdeps`, `engine`, `published-identity`, `capabilities`, `retired-flags`; `grep -nE -- '--(web|desktop|android|apt|docker)\b' scripts/container-smoke.sh scripts/ci` hits only refusal checks.

- [X] T031 [US5] Edit `scripts/container-smoke.sh` `us5` (web/desktop) and `us6` (android): remove `build_caps` and `--build-arg WITH_*`; write a fixture `.autonomous.toml` (shape in data-model.md, pins from `test/fixtures/ci_target/.autonomous.toml`), build with `target_image.py ensure` on the local base, same assertions; `us5` "no capability options" image is the plain local base
- [X] T032 [US5] Edit `scripts/container-smoke.sh` `engine` and `published-identity` step 1: fixture with `docker = true`, no flag; `published-identity` step 14 becomes "file without `docker`"
- [X] T033 [US5] Edit `scripts/container-smoke.sh` `sysdeps`: delete the `/etc/autonomous/apt-packages` half, keep `base-apt-packages`; `capabilities` scenario f becomes "`docker = true` plus `--docker` refused exit 2 naming `image.capabilities.docker`", and assert the base carries no capability (precondition becomes an assertion)
- [X] T034 [US5] Add `retired-flags` hook to `scripts/container-smoke.sh` (dispatcher and `all`): run each refusal from quickstart §2 against the real wrapper, assert exit 2, message keys, and an empty container/image/volume/network delta (SC-001); update the hook list in the script header
- [X] T035 [US5] Check `scripts/ci/image-runtime-check.sh` and `.github/workflows/ci.yml` for removed flags (use only to assert refusal); fix any hit; run `mise exec -- mix test` for the CI guard tests
- [X] T036 [US5] Run `scripts/container-smoke.sh retired-flags sysdeps` (hermetic-capable hooks) and record results; run `us5 us6 engine capabilities published-identity` where host/KVM/engine allow, recording what could not run and why

**Checkpoint**: SC-005 holds.

---

## Phase 7: User Story 4 - Docs name the file as the only place (Priority: P1)

**Goal**: Operator docs, project instructions and `.env.example` show no removed flag or Playwright variable as working; each hit is a "Retired (feature 064)" note naming the key. Last, so it describes shipped behaviour.

**Independent Test**: `grep -nE -- '--(web|desktop|android|apt|docker)\b|PLAYWRIGHT_VERSION' docs/container.md docs/runbook.md docs/enforcement.md README.md QUICKSTART.md CLAUDE.md .env.example` hits only retired-surface notes.

- [X] T037 [P] [US4] Rewrite `docs/container.md`: system packages, volumes, published images, testing capabilities, Android, and the exit-code table (79 = published selection not allowed with this command; 2 includes retired options; 5 messages); add a "Retired (feature 064)" note
- [X] T038 [P] [US4] Rewrite `docs/runbook.md` and `docs/enforcement.md`; runbook gets the release note for operators with flag-built local images (declare the capability in `.autonomous.toml`, rebuild; every target image is re-tagged once after the next `build`)
- [X] T039 [P] [US4] Update `README.md`, `QUICKSTART.md`, `.env.example` (the "Desktop capability" header points at `image.capabilities.desktop`; no capability or Playwright variable offered)
- [X] T040 [US4] Update `CLAUDE.md` paragraphs for features 037, 046, 055, 057 (and add a short "Retired build flags (feature 064)" paragraph: refusal exit 2, base minimal, `DOCKER_VERSION` engine-only with parity guard, recipes the only pin source, schema stays v11)
- [X] T041 [US4] Amend `.specify/memory/constitution.md` to 17.0.0 (MAJOR, research R13): Principle III names only `docker = true` as the way to create the sidecar; Principle II retired-settings list adds build-time capability and package options; prepend a Sync Impact Report; the Principle III limits (5)-(8) unchanged (FR-016)
- [X] T042 [US4] Run the quickstart §6 grep and confirm every hit is a retired-surface note; fix stragglers

**Checkpoint**: SC-004 holds.

---

## Phase 8: Polish & Cross-Cutting

- [X] T043 Run `mise exec -- mix format --check-formatted` and `mise exec -- mix test` (full suite green, SC-006: runs without a removed flag byte-identical)
- [X] T044 Run quickstart §2, §3 (minimal base), §7 (constitution) end to end; record outcomes in this file's notes; confirm `rtk git status` shows no edit under `scripts/capabilities/*.sh`

---

## Dependencies & Execution Order

- Phase 1 first. Phase 3 (US1) and Phase 4 (US2) touch disjoint files and can run in parallel.
- Phase 5 (US3) depends on T011/T012 (wrapper) and T020 (Dockerfile).
- Phase 6 (US5) depends on Phases 3-5.
- Phase 7 (US4) last of the stories; Phase 8 after all.
- Within a story: tests, then implementation, then the run task.
- `scripts/autonomous` tasks T008-T013 are the same file: sequential.
- `scripts/container-smoke.sh` tasks T031-T034 are the same file: sequential.

## Parallel Example

```text
# After T001-T002, in parallel:
Stream A (US1): T003 -> T008..T013 -> T014   (scripts/autonomous + CLI tests)
Stream B (US2): T015..T019 [P], T020, T021..T023 [P] -> T024   (Dockerfile, compose, guards)

# After both: T025..T026, then T027..T030 [P]
# Then: T031..T036, then T037..T039 [P] -> T040 -> T041 -> T042 -> T043 -> T044
```

## Implementation Strategy

- **MVP**: Phase 3 (US1): the refusals plus the deleted flag paths. Operators can no longer reach a second way to shape images.
- **Incremental**: US2 removes the dead image blocks; US3 verifies the file-only sidecar; US5 moves the live checks; US4 rewrites docs and the constitution once behaviour is final.
- Accepted drift (do not "fix"): stale comments in `scripts/capabilities/*.sh` ("Installs what `build --web` does", "Pins equal the Dockerfile ARG defaults"); Playwright parity guard narrows to exact-version check (research R8, R9).

## Implementation notes (T036, T043, T044)

- Full suite: 4005/4006 on the last run; the one failure (`continue_run_atomic_test` race) passed alone, and an earlier run's
  `container_target_file_cli_test` timing failure also passed alone. Both happened while a local `docker build` loaded the host.
  `mix format --check-formatted` clean; `rtk git status` shows no edit under `scripts/capabilities/*.sh`.
- Smoke run: `retired-flags` (all 15 checks) and `sysdeps` PASS against images rebuilt with the new `scripts/autonomous build --release`.
- Quickstart section 3: `autonomous-release:local` carries only `base-record-ok`. `autonomous-dev:local` also reports `java`: it comes from
  the `toolchain` stage (Erlang build deps `fop`), not from a capability; no `PLAYWRIGHT_*|NODE_PATH|ANDROID_*` env, no
  `apt-packages` or `container-engine` record in either image.
- Not run here (need browsers/Android SDK download, KVM, privileged engine, ghcr login): smoke hooks `us5`, `us6`, `engine`,
  `capabilities`, `published-identity`. Their fixture-file rewrites pass `bash -n` only.
