---

description: "Task list for 055 — Capabilities in the target image"
---

# Tasks: Capabilities in the target image

**Input**: Design documents from `specs/055-capabilities-in-target-image/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R12), data-model.md, contracts/ (4 files), quickstart.md

**Tests**: Included. The project's Quality & Test Discipline principle and plan.md require hermetic tests for every new behavior (Python via `System.cmd("python3", ["-I", …])`, wrapper via `Autonomous.StubDocker`). Run Elixir through `mise exec -- mix test …`.

**Organization**: grouped by user story. Paths are repo-relative. Contract and data-model references use `data-model.md Entity.field`.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1…US6 as in spec.md
- Tasks that edit the same file are never both `[P]`: `scripts/autonomous`, `scripts/target_image.py`, `scripts/target_file.py`, `test/autonomous/target_image_py_test.exs`, `test/autonomous/container_capabilities_cli_test.exs`. Only the first task to touch such a file may carry `[P]`; later ones run in the order their "(after T0xx)" note gives.

## Phase 1: Setup

**Purpose**: baseline and a golden value for SC-004.

- [X] T001 Run `mise exec -- mix test test/autonomous/target_file_py_test.exs test/autonomous/target_image_py_test.exs test/autonomous/container_target_image_cli_test.exs test/autonomous/declared_environment_test.exs test/autonomous/ci_bake_guard_test.exs` on the unchanged tree and confirm green before any edit.
- [X] T002 Record golden pre-055 tags for SC-004: before touching `scripts/target_image.py`, compute the tag `target_image.py ensure` yields for a fixed fake base ID and fixed `[image]` table (no capabilities; and with an all-`false` `[image.capabilities]` table must later equal it) and store the value and its inputs in `test/fixtures/capabilities/golden_tag.json`.

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: registry, schema, hash/layer emission, base `Dockerfile` gating, wrapper parse, test seams. All stories depend on it.

**⚠️ CRITICAL**: no user story starts before this phase completes.

- [X] T003 Create `scripts/capabilities.py` (stdlib only, loadable by path, works under `python3 -I`): ordered registry web(1) desktop(2) android(3) docker(4) with script path, params (`web`: `playwright` → `PLAYWRIGHT_VERSION`; others none), image variables, Android `PATH` suffix and step labels exactly as in data-model.md Capability recipe; functions `effective(decl)`, `in_use(decl)`, `recipe_digest(name, params)` (reads only recipes in use; digest per data-model.md Capability recipe "Recipe digest"), `variables_in_use(decl)` (no `PATH`), `step_label(name, params)`. Version regex for data-model.md Capability declaration.`web.playwright` lives here as `^\d+\.\d+\.\d+$`.
- [X] T004 Extend `scripts/target_file.py`: add `capabilities` to `IMAGE_KEYS`; validate `[image.capabilities]` per data-model.md Capability declaration (`web`, `web.playwright`, `desktop`, `android`, `docker`; exact reason strings from contracts/target-file-capabilities.md), collecting all violations with the file's others (exit 2, existing closing line); add the manager `env` one-setter violation `<VAR> is set by image.capabilities.<name>` via `capabilities.variables_in_use`; add `check --repo R --print-capabilities` printing `web=<v|0> desktop=<0|1> android=<0|1> docker=<0|1>` on stdout only at exit 0 (without the flag stdout stays empty).
- [X] T005 [P] Extend `scripts/volumes.py`: accept context key `capability_vars` (`{VAR: name}`, `{}` default) and reject a volume `env` entry naming one with `volume[<n>].env.<VAR>: <VAR> is set by image.capabilities.<name>`; keep `PLAYWRIGHT_BROWSERS_PATH` in `ALLOWED_IMAGE_OVERRIDES` while `web` is off (research R9).
- [X] T006 [P] Edit `Dockerfile` (research R3, FR-024): split today's `base` into a chain of stages so the web and Android variables exist only in a flagged base.
  - Declare `WITH_WEB` and `WITH_ANDROID` as global `ARG`s before the first `FROM`, keeping their defaults, and re-declare them in `base-pre` so the existing `RUN if [ "$WITH_…" = 1 ]` checks still see them.
  - Chain: `base-pre` (everything before the web block) → `cap-web-0|1` (`FROM base-pre`) → `desktop-stage` (`FROM cap-web-${WITH_WEB}`; today's `WITH_DESKTOP` `RUN if …` block unchanged) → `cap-android-0|1` (`FROM desktop-stage`) → `base` (`FROM cap-android-${WITH_ANDROID}`; `COPY scripts/android-emulator` and everything after it). Every later stage still says `FROM base`.
  - `cap-web-1` holds the three web `ENV` lines **and** the web install `RUN`. Move the `RUN` with the `ENV` lines, because it reads `$PLAYWRIGHT_BROWSERS_PATH`. Drop the inner `if` and re-declare `ARG PLAYWRIGHT_VERSION` in the stage.
  - `cap-android-1` holds the three `ANDROID_*` `ENV` lines, the Android install `RUN` and the `ENV PATH=${PATH}:/opt/android/cmdline-tools/latest/bin:/opt/android/platform-tools:/opt/android/emulator` line. Drop the inner `if` and re-declare `ARG ANDROID_CMDLINE_TOOLS ANDROID_PLATFORM ANDROID_SYSTEM_IMAGE` in the stage.
  - `cap-web-0` and `cap-android-0` add nothing. `COPY scripts/android-emulator` stays in every base (research R5).
  - Flags, install content, ARG defaults and published flavor stay unchanged. A flagged base carries the same files and variables as before.
- [X] T007 Extend `scripts/target_image.py` `ensure` (plan inputs, data-model.md Plan inputs): strip `capabilities` from the `image` value that is hashed; add input key `capabilities` = `[[name, params, recipe_digest], …]` only when ≥ 1 capability is on; `G` stays `1`; emit capability layers right after `RUN mkdir -p …` and before `packages:` in fixed order (per recipe: `ENV` line when it has variables, Android `ENV PATH="${PATH}:…"`, then exec-form `RUN ["/usr/bin/env","HOME=/opt/autonomous/home","PLAYWRIGHT_VERSION=…","/bin/sh","-ec","<script bytes>"]`) with step labels from `capabilities.step_label`. No recipe file enters the build context.
- [X] T008 Extend `scripts/autonomous`: `target_file_check` passes `--print-capabilities` and parses the line into `cap_web`, `cap_desktop`, `cap_android`, `cap_docker` and `engine_from_file`; add function `capabilities_apply` called immediately after `target_file_check` in `shell`, `console` and `release` (before `published_preflight`/`require_image`), a no-op with no output and no extra compose file when no capability is on and no flag is given (argv sequence byte-identical to 054).
- [X] T008a Extend `scripts/autonomous` `volumes_context` (after T008, contracts/wrapper-cli.md § Volumes, FR-008): add `"capability_vars": {VAR: name}` for the recipes in use, built from `cap_web`/`cap_android` through `python3 -I scripts/capabilities.py` (one source of truth, never a duplicated list in `sh`), `{}` when none is on. This covers both callers (`volumes_prepare` and the `volumes` command path at the `DEV_IMAGE` call). The `volumes` command does not read the target file (FR-026), so it passes `{}` there.
- [X] T046 Update `.specify/memory/constitution.md` to 11.0.0 (MAJOR) per plan.md Complexity Tracking, **before T021 and T032**, so the file-driven sidecar and `/dev/kvm` never land ahead of their authority:
  - Principle III: the sidecar is created by `--docker` or by `docker = true`.
  - New limit (6) on what the file may switch on: only orchestrator-owned recipes, and only the rootless sidecar and `/dev/kvm` passthrough. The file can name no device, privilege, mount or recipe content.
  - Add the Sync Impact Report.
- [X] T009 [P] Update `test/support/stub_docker.ex`: seam for the capabilities line source (real `target_file.py` is used, so only a way to assert argv), a recorded `docker build --target engine …` call with configurable success/failure and `autonomous-engine:local` present/absent, and reuse of the existing `/dev/kvm` seam.
- [X] T010 [P] Extend `test/autonomous/target_file_py_test.exs`: schema table from contracts/target-file-capabilities.md (every reason string; `web = true`, `^1.49`, `latest`, `1.50.0-beta-1`, empty table, extra key, `gpu = true`), all violations in one run (SC-007), `--print-capabilities` output on exit 0 and empty stdout on exit 2, flag-less `check` byte-identical, manager `env` one-setter violation, only-in-use rule.
- [X] T011 [P] Extend `test/autonomous/volumes_py_test.exs`: `capability_vars` violation and the `PLAYWRIGHT_BROWSERS_PATH` relocation allowed while `web` is off.
- [X] T011a Add a wrapper case for T008a to `test/autonomous/container_target_image_cli_test.exs` through `StubDocker`: with `android = true` and a `volumes.toml` whose volume `env` sets `ANDROID_HOME`, the start exits 2 with `volume[<n>].env.ANDROID_HOME: ANDROID_HOME is set by image.capabilities.android` before any container, network or volume exists; with `android = false` the same declaration is accepted.
- [X] T012 Extend `test/autonomous/target_image_py_test.exs`: SC-004 (tag with no table equals tag with all-`false` table and equals the T002 golden value), recipe-in-use digest vs not-in-use (recipe edit in a temp copy), capability layers precede `packages:`, fixed recipe order, `ENV`/`RUN` shape per contracts/target-image-capabilities.md, `[run]`/`[[volume]]`/`[[registry]]` changes do not change the tag with or without capabilities (FR-013).

**Checkpoint**: registry, schema, hash and layers work; wrapper parses declarations. Stories can start.

---

## Phase 3: User Story 1 — A target declares browsers for end-to-end tests (Priority: P1) 🎯 MVP

**Goal**: `web = { playwright = "1.49.1" }` puts the three browsers in the target image; no declaration, no browsers or web variables from target layers.

**Independent Test**: quickstart scenarios a, b, c (hermetic part: T012-style assertions below; real part: smoke).

### Tests for User Story 1

- [X] T013 [US1] Add web cases to `test/autonomous/target_image_py_test.exs` (after T012): Dockerfile for `web = { playwright = "1.49.1" }` contains `ENV PLAYWRIGHT_BROWSERS_PATH=… PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=… NODE_PATH=…` and `RUN` with `PLAYWRIGHT_VERSION=1.49.1` labelled `capability: web (playwright 1.49.1)`; with `web` off none of those variables appear in the generated Dockerfile (FR-007, FR-007a); a failed build prints `image build failed at step: capability: web (playwright 9.9.9)` with the 40-line tail and exits 84, removing nothing (FR-012).
- [X] T014 [P] [US1] Add to `test/autonomous/ci_bake_guard_test.exs`: the `Dockerfile` selects the web and Android `ENV` through `cap-web-${WITH_WEB}` / `cap-android-${WITH_ANDROID}` stages, the published flavor still sets `WITH_WEB=1`, no `PLAYWRIGHT_*`/`ANDROID_*` `ENV` and no `/opt/android` `PATH` suffix sits outside the `cap-web-1`/`cap-android-1` stages, both install `RUN`s sit inside those stages, every later stage still builds `FROM base`, and `COPY scripts/android-emulator` stays in `base`.

### Implementation for User Story 1

- [X] T015 [US1] Create `scripts/capabilities/web.sh` (POSIX sh, `set -e` style as the recipe runs under `sh -ec`): install Node.js from NodeSource at pin `NODE_MAJOR` only when `npm` is missing; `npm install -g playwright@$PLAYWRIGHT_VERSION`; `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=0 playwright install --with-deps chromium firefox webkit`; `chmod -R a+rX /opt/ms-playwright`; clear npm cache and apt lists (research R4). Read only `PLAYWRIGHT_VERSION` as a parameter (FR-006).
- [X] T016 [US1] Add smoke scenarios a, b, c to `scripts/container-smoke.sh` as a new `capabilities` subcommand (one PASS/FAIL row each; table in quickstart.md §2): absence on an unflagged base, three browsers launching at 1.49.1, violation output for `web = { playwright = "^1.49" }` plus `gpu = true`.

**Checkpoint**: US1 works on its own (`web` from the file, hash and layer correct).

---

## Phase 4: User Story 2 — `docker = true` brings up the engine sidecar without a flag (Priority: P1)

**Goal**: `docker = true` adds the client to the image and a plain start brings up the rootless sidecar, building a missing local engine image.

**Independent Test**: quickstart scenarios d, e, f.

### Tests for User Story 2

- [X] T017 [P] [US2] Create `test/autonomous/container_capabilities_cli_test.exs` with docker cases through `StubDocker`: `docker = true` and no flag → `with_docker` path (engine overlay, `engine_up`, readiness, `AUTONOMOUS_CONTAINER_ENGINE_REQUESTED`); `docker = false`/absent → zero engine argv; flag plus file → exactly one sidecar (FR-016); flag without file → as today; sidecar not started/not ready → exits 77/78 with the same cleanup (`engine_remove`) as the flag; Compose < 2.24.4 → exit 3 naming `image.capabilities.docker`; published start with `docker = true` pulls the published engine image; local start with missing `autonomous-engine:local` runs `target_image.py engine` and continues; engine build failure → exit 84 naming `engine image`; flag alone with missing image keeps exit 5.
- [X] T018 [US2] Add `engine` subcommand cases to `test/autonomous/target_image_py_test.exs` (after T012/T013): takes `build.lock`, prints `image    autonomous-engine:local reused` when present, fixed argv `docker build --progress=plain --target engine --build-arg UID=U --build-arg GID=G -t autonomous-engine:local -f <root>/Dockerfile <root>`, `building`/`built` lines, failure block with step `engine image` and exit 84, stdout empty, usage error exit 2.

### Implementation for User Story 2

- [X] T019 [US2] Create `scripts/capabilities/docker.sh`: the `WITH_DOCKER` block of `Dockerfile` as a recipe (static `docker`, compose and buildx plugins, `/etc/autonomous/container-engine`), pins `DOCKER_VERSION`, `COMPOSE_VERSION`, `BUILDX_VERSION` equal to the `Dockerfile` ARG defaults; no variables.
- [X] T020 [US2] Add the `engine` subcommand to `scripts/target_image.py` per contracts/target-image-capabilities.md § `engine` (lock, re-check under lock, fixed argv, `build.log`, step lines, failure block, exit 84, never touches base or target images).
- [X] T021 [US2] In `scripts/autonomous` `capabilities_apply`: `cap_docker=1` sets `with_docker=1` and `engine_from_file=1`; when `--docker` was not given, repeat the Compose ≥ 2.24.4 gate (`die 3 "image.capabilities.docker needs Docker Compose >= 2.24.4 (found: …)"`). In `engine_preconditions`: missing `autonomous-engine:local` with `engine_from_file=1` and not `--published` calls `target_image.py engine --root … --segment … --state-root … --uid … --gid …` (84 on failure); otherwise keep the exit-5 refusal.
- [X] T022 [US2] Add smoke scenarios d, e, f to the `capabilities` subcommand of `scripts/container-smoke.sh` (container from a session, no engine container with `docker = false`, one engine container with flag plus file, `autonomous-engine:local` removed first prints the `building` line).

**Checkpoint**: US1 and US2 both work independently.

---

## Phase 5: User Story 3 — `--viewer` requires `desktop = true` (Priority: P1)

**Goal**: `--viewer` without `desktop = true` is refused before anything exists; with it, the display stack is in the image.

**Independent Test**: quickstart scenarios g, h.

### Tests for User Story 3

- [X] T023 [US3] Add viewer cases to `test/autonomous/container_capabilities_cli_test.exs` (after T017): `--viewer` without `desktop = true` exits 2, message `--viewer needs image.capabilities.desktop = true in .autonomous.toml`, last stderr line `autonomous: nothing was started; fix .autonomous.toml and retry`, and the recorded docker argv contains only the `compose version` probe — no pull, build, network, volume or container (SC-003); same refusal on a published base; an earlier-order refusal (violation, missing target file) is the one reported; `desktop = true` with `--viewer` adds `compose.desktop-viewer.yaml` (or `compose.engine-viewer.yaml` through `engine_overlay` when docker is on); `desktop = true` without `--viewer` opens no viewer; `viewer` command unaffected (FR-026).
- [X] T024 [US3] Add the `desktop` recipe case to `test/autonomous/target_image_py_test.exs` (after T018): `desktop = true` emits a `capability: desktop` `RUN` with no `ENV`.

### Implementation for User Story 3

- [X] T025 [US3] Create `scripts/capabilities/desktop.sh`: the exact `apt-get install` package list of the `WITH_DESKTOP` block in `Dockerfile` (virtual display, noVNC stack), apt lists cleanup, no variables.
- [X] T026 [US3] In `scripts/autonomous` `capabilities_apply`: first rule — `--viewer` with `cap_desktop != 1` → `die 2` with the message above (closing line included) before any docker call beyond the compose version probe; then move the viewer overlay choice from top level into this function for `shell|console|release` (`compose.desktop-viewer.yaml` when effective docker is off, else `engine_overlay` adds `compose.engine-viewer.yaml` as today).
- [X] T027 [P] [US3] Edit `scripts/container-entrypoint.sh`: the desktop refusal text also names `image.capabilities.desktop = true` (`AUTONOMOUS_DISPLAY`/`AUTONOMOUS_DISPLAY_VIEWER` logic unchanged); update the matching assertion in the existing entrypoint test if it checks the text.
- [X] T028 [US3] Add smoke scenarios g, h to the `capabilities` subcommand of `scripts/container-smoke.sh` (refusal leaves no container/network/volume/`autonomous-target-*` image; noVNC URL answers with `desktop = true`).

**Checkpoint**: US1–US3 (all P1) work independently.

---

## Phase 6: User Story 4 — `android = true` adds the device access the emulator needs (Priority: P2)

**Goal**: SDK, emulator and one system image in the image; `/dev/kvm` passthrough follows the file; allowed on published bases.

**Independent Test**: quickstart scenario i.

### Tests for User Story 4

- [X] T029 [US4] Add android cases to `test/autonomous/container_capabilities_cli_test.exs` (after T023): `android = true` with usable `/dev/kvm` (stub seam) adds `AUTONOMOUS_KVM_GID` and `compose.android.yaml`; unusable `/dev/kvm` prints the same warning as `--android`, adds no overlay and continues; `android = false`/absent adds neither; `android = true` with `--published` is accepted (no exit 79) while `--android --published` still exits 79; `--android` flag plus file does not duplicate the overlay.
- [X] T030 [US4] Add the android recipe case to `test/autonomous/target_image_py_test.exs` (after T024): `ENV ANDROID_HOME/ANDROID_SDK_ROOT/ANDROID_AVD_HOME`, `ENV PATH="${PATH}:/opt/android/cmdline-tools/latest/bin:/opt/android/platform-tools:/opt/android/emulator"`, `RUN` labelled `capability: android`; a manager/volume `env` naming `ANDROID_HOME` while `android` is on is rejected (FR-008), and accepted while off.

### Implementation for User Story 4

- [X] T031 [US4] Create `scripts/capabilities/android.sh`: the `WITH_ANDROID` block verbatim (JDK 17, cmdline tools, `sdkmanager` packages, AVD `autonomous`, `chmod -R a+rwX`), pins `ANDROID_CMDLINE_TOOLS`, `ANDROID_SYSTEM_IMAGE`, `ANDROID_PLATFORM` equal to the `Dockerfile` ARG defaults; `scripts/android-emulator` is not copied again (research R5).
- [X] T032 [US4] In `scripts/autonomous` `capabilities_apply`: `cap_android=1` without `--android` runs the existing `/dev/kvm` block (overlay plus `AUTONOMOUS_KVM_GID`, or the same warning, no overlay); allowed with `--published`; exit 79 stays only for the `--android` flag.
- [X] T033 [US4] Add smoke scenario i to the `capabilities` subcommand of `scripts/container-smoke.sh` (device present on a KVM host and absent when off; `android-emulator` boots).

**Checkpoint**: US4 works independently.

---

## Phase 7: User Story 5 — A recipe change rebuilds the image (Priority: P2)

**Goal**: a changed recipe in use rebuilds and the start line says `capabilities`; an unused recipe change reuses.

**Independent Test**: quickstart scenario j.

### Tests for User Story 5

- [X] T034 [US5] Add to `test/autonomous/target_image_py_test.exs` (after T030): edit `web.sh` in a temp copy of the scripts dir → tag changes and the start line is `image    <tag> building (changed: capabilities)`; edit `android.sh` while only `web` is on → same tag and `reused` (SC-005); two starts with identical file and recipes → second is `reused`; an older image with no `dev.autonomous.target.capabilities` label compares as the digest of `[]` (no false `capabilities` change); `changed:` ordering is `base, capabilities, packages, manager files, setup`.

### Implementation for User Story 5

- [X] T035 [US5] In `scripts/target_image.py`: add the fifth category label `dev.autonomous.target.capabilities = sha256(canonical(<capabilities list or []>))` to the generated Dockerfile `LABEL`s; teach `describe_change` the `capabilities` category (display order `base, capabilities, packages, manager files, setup`, missing label on a previous image = digest of `[]`); see data-model.md Plan inputs "Categories".
- [X] T036 [US5] Add smoke scenario j to the `capabilities` subcommand of `scripts/container-smoke.sh` (comment edit in `web.sh` → `building (changed: capabilities)`; edit in `android.sh` → `reused`).

**Checkpoint**: US5 works independently.

---

## Phase 8: User Story 6 — The Configuration page lists the declared capabilities (Priority: P3)

**Goal**: the declared-environment group shows capabilities that are on (with the Playwright version) or a "none" line; old data renders as none.

**Independent Test**: start with `web` and `docker`, open `/config`.

### Tests for User Story 6

- [X] T037 [P] [US6] Extend `test/autonomous/declared_environment_test.exs`: `capabilities` absent → `{:ok, de}` with `%Capabilities{}` all off; present with `{"web":"1.49.1","desktop":false,"android":false,"docker":true}` decodes; non-object, missing key, wrong type or non-`MAJOR.MINOR.PATCH` `web` string → `{:error, "missing or malformed capabilities"}`; extra keys inside `capabilities` and unknown top-level keys ignored.
- [X] T038 [US6] Add JSON-key cases to `test/autonomous/target_image_py_test.exs` (after T034): `ensure --declared-out` always emits `capabilities` (`web` string or `null`, three booleans), never script text or pins, `version` stays `1`.
- [X] T039 [P] [US6] Extend `test/autonomous/web/config_live_declared_env_test.exs`: web+docker on → `dd[data-declared-env-capabilities]` holds `div[data-declared-env-capability="web"]` with ` playwright ` and `1.49.1` in `span.config-instance-id`, and `docker`, and no `desktop`/`android`; none on → `data-declared-env-capabilities-none` and text `no capabilities declared`; pre-055 data → rest of group unchanged plus the none line; the `{:unavailable, …}` branch and every other group byte-identical (FR-023).

### Implementation for User Story 6

- [X] T040 [US6] In `scripts/target_image.py` `ensure`: write `"capabilities": {"web": <v>|null, "desktop": bool, "android": bool, "docker": bool}` into the declared JSON (contracts/declared-environment.md Data; write rules unchanged).
- [X] T041 [P] [US6] In `lib/autonomous/declared_environment.ex`: add `Autonomous.DeclaredEnvironment.Capabilities` struct (`web: nil, desktop: false, android: false, docker: false`, per data-model.md Elixir) and field `capabilities` on `DeclaredEnvironment`; decode per contracts/declared-environment.md Decoder (absent = all off; malformed = `"missing or malformed capabilities"`).
- [X] T042 [US6] In `lib/autonomous/web/declared_environment_view.ex`: add `capabilities: [cap_row()]` to the `{:rows, …}` state (`%{name, detail}`, order web, desktop, android, docker, only those on; `detail` = `"playwright <v>"` for `web`, `nil` otherwise). Depends on T041.
- [X] T043 [US6] In `lib/autonomous/web/live/config_live.ex`: add the `capabilities` `dt`/`dd` after `setup steps` with the markup in contracts/declared-environment.md "Configuration group markup"; existing classes only (`record-block-fields`, `config-instance-id`), no new CSS, token, literal, inline style or `inspect/1`. Depends on T042.

**Checkpoint**: all six stories work independently.

---

## Phase 9: Polish & Cross-Cutting Concerns

- [X] T044 [P] Create `test/autonomous/capability_recipes_test.exs`: registry rows ↔ existing `scripts/capabilities/*.sh`; every pin in a recipe (`NODE_MAJOR`, `ANDROID_CMDLINE_TOOLS`, `ANDROID_SYSTEM_IMAGE`, `ANDROID_PLATFORM`, `DOCKER_VERSION`, `COMPOSE_VERSION`, `BUILDX_VERSION`) equals the `Dockerfile` ARG default of the same name; no two recipes set the same variable; no recipe reads a variable other than its declared param.
- [X] T045 Add an FR-026 case to `test/autonomous/container_capabilities_cli_test.exs` (after T029): `build|stop|port|viewer|remote|rpc|reset-cache|volumes|test` with a capability-bearing `.autonomous.toml` present never read it (argv identical with the file absent); and an SC-004 wrapper case: with no capability and no flag the start argv sequence equals 054's.
- [X] T047 [P] Update `docs/container.md`, `docs/runbook.md` and `docs/enforcement.md` (schema, start step 5a, exit codes, engine image build, `--viewer` refusal, `changed: capabilities`, Configuration row) and add a "Capabilities in the target image (feature 055)" section to `CLAUDE.md` in the style of 052–054.
- [X] T048 Run `mise exec -- mix test` (full suite, `warnings_as_errors`) and `mise exec -- mix format --check-formatted`; confirm `design_contract_test` and `conversation_coverage_test` stay green. Fix any failure before continuing.
- [X] T049 Run the quickstart validation: hermetic list in quickstart.md §1, then `scripts/container-smoke.sh capabilities` and the console check in §3 on a host with Docker; record PASS/FAIL per scenario a–j. Real-engine rows that cannot run in this environment are reported as not run, never as passed.

---

## Dependencies & Execution Order

### Phase dependencies

- **Setup (1)** → **Foundational (2)** → **Stories (3–8)** → **Polish (9)**.
- T002 must precede T007 (golden tag is taken before `target_image.py` changes).
- Within Foundational: T003 → T004 → T007 → T008 → T008a (T004 and T007 use the registry; T008 uses T004's flag; T008a uses T008's variables and T005's `capability_vars`). T005, T006, T009, T010, T011 are parallel once their inputs exist (T010 after T004, T011 after T005, T011a after T008a and T009, T012 after T007).
- T046 (constitution 11.0.0) completes in Phase 2: it must land before T021 (US2) and T032 (US4).

### Story dependencies

- US1–US6 depend only on Phase 2. They share files (`scripts/autonomous`, `scripts/target_image.py`, the two test files, `container-smoke.sh`), so parallel work across stories needs the file-level ordering in the tasks above.
- US2 (T020, T021), US3 (T026), US4 (T032) all edit `capabilities_apply` in `scripts/autonomous`: do them in sequence US2 → US3 → US4, or merge carefully.
- US6 T040 edits `scripts/target_image.py` after US2 T020 and US5 T035; T042 after T041, T043 after T042.

### Within each story

- Tests first (they fail until the implementation lands), then recipe script, then wrapper/Python, then smoke.

### Parallel opportunities

- Foundational: T005 ‖ T006 ‖ T009 ‖ T046 (different files); T010 ‖ T011 after their inputs.
- US1: T013 alongside T014 (T014 is `[P]`). US2: T017 alongside T018. US3: T023 alongside T024, T027 ‖ T025. US4: T029 alongside T030. US6: T037 ‖ T039 ‖ T041; T038 and T040 follow the `target_image_py_test.exs` / `target_image.py` order.
- Polish: T044 ‖ T047; T045 after T029.

### Parallel example: User Story 6

```text
Task: "Extend test/autonomous/declared_environment_test.exs"          (T037)
Task: "Add JSON-key cases to test/autonomous/target_image_py_test.exs" (T038)
Task: "Extend test/autonomous/web/config_live_declared_env_test.exs"   (T039)
Task: "Add Capabilities struct in lib/autonomous/declared_environment.ex" (T041)
```

## Implementation Strategy

### MVP first (User Story 1)

1. Phase 1, Phase 2 (registry, schema, hash/layers, Dockerfile gating, wrapper parse, volume wiring, constitution 11.0.0).
2. Phase 3 (web recipe).
3. **Stop and validate**: T013/T014 hermetic tests, smoke a–c.

### Incremental delivery

1. Foundation + US1 → browsers from the file.
2. + US2 → sidecar from the file. + US3 → `--viewer` gate. (all P1)
3. + US4 → Android. + US5 → rebuild reporting. (P2)
4. + US6 → console row. (P3)
5. Polish: docs, full suite, quickstart.

## Notes

- Constrained fields cite `data-model.md`: `Capability declaration.web.playwright` (T003, T004), `Capability declaration.desktop|android|docker` (T004), `Capability recipe` variables and pins (T003, T015, T019, T025, T031, T044), `Plan inputs` (T007, T035), `Declared environment v1, additive key` (T040, T041).
- FR-024/FR-025: build flags, the base's flagged content and the store are untouched; no TOML in Elixir.
- Commit after each task or logical group.
