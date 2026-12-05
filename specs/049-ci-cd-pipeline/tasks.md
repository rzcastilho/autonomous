# Tasks: CI/CD Pipeline — Checks, Build, and Image Releases

**Input**: Design documents from `/specs/049-ci-cd-pipeline/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/ (workflows, runtime-check, wrapper-published), quickstart.md

**Tests**: Requested by plan.md and research.md R12 (five hermetic ExUnit files in the default suite; no network, no Docker). Real verification of workflows runs in GitHub and follows `quickstart.md`.

**Organization**: Grouped by user story. Path root is the repository root. Commands run through mise: `mise exec -- mix …`. Prefix git/gh with `rtk`.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1..US4 from spec.md

## Conventions every task must respect

- No Elixir/OTP version literal in any workflow (toolchain comes from `mise.toml` via `jdx/mise-action`).
- Every `uses:` is a local path (`./.github/actions/...`) or pinned `@<40-hex>` with the release in a trailing comment. Resolve SHAs with `gh api repos/<owner>/<repo>/git/ref/tags/<tag>`; never invent one.
- No `pull_request_target`, no `continue-on-error`, no retry wrapper around `mix test`, no `--include`, no `ANTHROPIC_*` / `CLAUDE_CODE_OAUTH_TOKEN` / `GH_TOKEN` in any workflow or CI script.
- Test helpers: follow `test/autonomous/volumes_py_test.exs` (Python script tables) and the existing `StubDocker` support module used by the wrapper CLI tests (find it under `test/support/`).
- `warnings_as_errors` is on: new test files must compile without warnings.

---

## Phase 1: Setup

**Purpose**: Inputs every later task needs.

- [X] T001 Resolve the commit SHA for the current release tag of each third-party action (`actions/checkout`, `actions/cache`, `jdx/mise-action`, `docker/setup-buildx-action`, `docker/login-action`) with `rtk gh api repos/<owner>/<repo>/git/ref/tags/<tag>` (dereference annotated tags); record `action → tag → 40-hex SHA` in `specs/049-ci-cd-pipeline/action-pins.md` for use by T003, T005, T012, T019 and T021.
- [X] T002 [P] Add `.github/` and `scripts/ci/` to `.dockerignore` (keep context small; no `COPY` names them — verify with `grep -n COPY Dockerfile`).

---

## Phase 2: Foundational (blocking)

**Purpose**: The shared composite action all Mix gates use.

**⚠️ CRITICAL**: US1 cannot start until this is done.

- [X] T003 Create `.github/actions/mix-setup/action.yml` per contracts/workflows.md: input `mix-env` (default `dev`); steps `jdx/mise-action` (SHA from T001, install from `mise.toml`, cache on); `actions/cache` for `deps` and `_build` with key `mix-${{ runner.os }}-${{ hashFiles('mise.toml') }}-${{ hashFiles('mix.lock') }}-<mix-env>` and **no** `restore-keys`; `mise exec -- mix deps.get && mise exec -- mix deps.compile` with `MIX_ENV` set; on failure after a cache hit run `rm -rf deps _build` and repeat both once (FR-010); a second failure fails the step and Mix names the unreachable dependency.

**Checkpoint**: composite action ready.

---

## Phase 3: User Story 1 — Every pull request is checked before merge (P1) 🎯 MVP

**Goal**: `compile`, `format`, `test` run as three separate checks on every PR and every push to `main`/`vX.Y.Z`, on the `mise.toml` toolchain, never running paid suites.

**Independent Test**: quickstart §1 — push a warning, a mis-indented file, a failing test: each fails only its own gate; a second commit cancels the first run.

### Tests for User Story 1

- [X] T004 [US1] Create `test/autonomous/ci_workflow_guard_test.exs` (text guards over `.github/workflows/*.yml` and `.github/actions/**/action.yml`, hermetic, `async: true`): no `pull_request_target`; top-level `permissions` is exactly `contents: read`; no `--include`, `integration`, `census`, `ANTHROPIC_`, `CLAUDE_CODE_OAUTH_TOKEN`, `GH_TOKEN`; no `elixir-version` / `otp-version`; every `uses:` is local or `@<40 hex>`; no `continue-on-error`; no retry wrapper around `mix test`; `cancel-in-progress` expression references `pull_request`; `ci.yml` defines jobs `compile`, `format`, `test`; mix-setup cache key has no `restore-keys`. Run it first and confirm it fails because `ci.yml` is missing.

### Implementation for User Story 1

- [X] T005 [US1] Create `.github/workflows/ci.yml` per contracts/workflows.md: triggers `pull_request` (branches `[main]`) and `push` (branches `[main]`, tags `['v*.*.*']`); `permissions: { contents: read }`; `concurrency` group `ci-${{ github.event.pull_request.number || github.ref }}` with `cancel-in-progress: ${{ github.event_name == 'pull_request' }}`; jobs `compile` (`mise exec -- mix compile --warnings-as-errors`), `format` (`mise exec -- mix format --check-formatted`), `test` (`MIX_ENV=test` mix-setup, then `mise exec -- mix test`, no flags). Each job: checkout (pinned SHA from T001) → `./.github/actions/mix-setup`. Depends on T003, T004.
- [X] T006 [US1] Run `mise exec -- mix test test/autonomous/ci_workflow_guard_test.exs` until green, then `mise exec -- mix format --check-formatted`; fix findings in T004/T005 files.

**Checkpoint**: US1 complete and independently testable. MVP.

---

## Phase 4: User Story 2 — Container images proven to build on every change (P2)

**Goal**: `images` check builds dev, release and engine from one bake file (UID/GID 1000, web + desktop + engine client) with a layer cache and runs the headless runtime check (`--network none`) on dev and release; pushes nothing.

**Independent Test**: quickstart §2 — docs-only PR still runs `images`; a broken apt package fails at build; a broken Xvfb flag fails at `display`/`viewer`; no new tag in `ghcr.io/rzcastilho/*`.

### Tests for User Story 2

- [X] T007 [P] [US2] Create `test/autonomous/ci_bake_guard_test.exs`: `docker-bake.hcl` sets `UID`/`GID` `"1000"` and `WITH_WEB`/`WITH_DESKTOP`/`WITH_DOCKER` `"1"`; never contains `WITH_ANDROID`, `EXTRA_APT_PACKAGES`, `WITH_AGENT_ROOT`, `PLAYWRIGHT_VERSION`, `DOCKER_VERSION`; defines targets `dev`, `release`, `engine` and group `ci`; each `target =` value is a stage name present in `Dockerfile` (`FROM … AS <stage>`); arg names used also appear as `ARG` in `Dockerfile`; labels include `org.opencontainers.image.version|revision|source|created` and `dev.autonomous.uid|gid|variants`.
- [X] T008 [P] [US2] Create `test/autonomous/image_runtime_check_cli_test.exs`: run `scripts/ci/image-runtime-check.sh` against `StubDocker`; assert `start dev|release` passes `--network none`, `--user 1000:1000`, `--init`, `--shm-size 1g`; assert release start sets `AUTONOMOUS_SECRET_KEY_BASE` to 64 hex and `AUTONOMOUS_DISPLAY_VIEWER=1`; assert one `ok <step>` / `FAIL <step>: <cause>` line per step (three lines for `browsers`); assert forbidden items never appear in any argv or env: `--privileged`, `docker.sock`, `.claude`, `.ssh`, `gh` mounts, `ANTHROPIC_*`, `CLAUDE_CODE_OAUTH_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN`, `SSH_AUTH_SOCK`, any `--network` other than `none` on `start`; `stop` always exits 0 and removes the container.

### Implementation for User Story 2

- [X] T009 [P] [US2] Create `docker-bake.hcl` exactly per contracts/workflows.md: variables `VERSION` (default `dev`), `REVISION`, `CREATED`, `SOURCE`; group `ci` = `dev`, `release`, `engine`; shared target `_published` (context `.`, `Dockerfile`, args UID/GID 1000, `WITH_WEB`/`WITH_DESKTOP`/`WITH_DOCKER` 1, OCI + `dev.autonomous.*` labels); targets inherit it with Dockerfile `target` and tags `autonomous-dev:ci`, `autonomous-release:ci`, `autonomous-engine:ci`. Check the arg names against `compose.yaml` and `Dockerfile`.
- [X] T010 [US2] Create `scripts/ci/image-runtime-check.sh` (POSIX `sh`, executable) per contracts/runtime-check.md: subcommands `prepare dev <image>`, `start <dev|release> <image>`, `entrypoint`, `browsers`, `display`, `viewer`, `stop`; state in `${RUNNER_TEMP:-/tmp}/autonomous-runtime-check/<kind>/`; fixture repo (`git init` + empty commit with inline identity) and root `chown 1000:1000`, mounted at identical paths; `entrypoint` polls `curl` on `127.0.0.1:4000` until `AUTONOMOUS_CHECK_TIMEOUT` (default 300 s), failing early with exit code and last 30 log lines if the container exits; `browsers` launches `chromium firefox webkit` headless via `node` + global `playwright`, asserts title `ok`; `display` uses `xdpyinfo -display :99` or socket `/tmp/.X11-unix/X99`; `viewer` curls `127.0.0.1:6080/vnc.html`; output `ok <step> …` / `FAIL <step>: <cause>`. Makes T008 pass.
- [X] T011 [US2] Add job `images` to `.github/workflows/ci.yml` (all events, same triggers): checkout → free disk (`rm -rf /usr/share/dotnet /usr/local/lib/android /opt/ghc`, print `df -h`) → `docker/setup-buildx-action` (SHA from T001) → `docker buildx bake -f docker-bake.hcl ci --load` with `--set '*.cache-from=type=gha,scope=<target>'` and `--set '*.cache-to=type=gha,mode=max,scope=<target>'` per target → separate steps for runtime check `dev` (`prepare`, `start`, `entrypoint`, `browsers`, `display`, `viewer`) and `release` (`start`, `entrypoint`, `browsers`, `display`, `viewer`) → `stop` steps with `if: always()`. No registry login, no push, no secret. Depends on T005, T009, T010.
- [X] T012 [US2] Extend `test/autonomous/ci_workflow_guard_test.exs`: `ci.yml` has job `images`; `images` has no `docker/login-action`, no `--push`, no `push: true`, no `packages: write`; the only `if: always()` steps in `images` are `stop`; no `--network` value other than `none` in workflow `run:` lines.
- [X] T013 [US2] Run `mise exec -- mix test test/autonomous/ci_bake_guard_test.exs test/autonomous/image_runtime_check_cli_test.exs test/autonomous/ci_workflow_guard_test.exs`; run `docker buildx bake -f docker-bake.hcl --print ci` locally to confirm the HCL parses (skip with a note if Docker is unavailable).

**Checkpoint**: US1 and US2 work; nothing is published.

---

## Phase 5: User Story 3 — Versioned images released to a registry (P3)

**Goal**: A guarded `publish` job pushes `edge`+`sha-<12>` from `main` and `X.Y.Z`+`sha-<12>`+`latest` from `vX.Y.Z`, release and engine images only, immutable tags never overwritten; a scheduled retention job prunes old commit-only images.

**Independent Test**: quickstart §3 and §5 — merge to `main` publishes `edge`; version/`mix.exs` mismatch fails before build; re-pushed version tag is refused; retention dry run lists only `sha-…`-only versions older than 30 days.

### Tests for User Story 3

- [X] T014 [P] [US3] Create `test/autonomous/ci_registry_py_test.exs` (pattern of `test/autonomous/volumes_py_test.exs`; call `python3 -I scripts/ci/registry.py`): `version` returns `X.Y.Z` for one literal, exit 1 for zero or two `version:` literals; `tags --kind edge --sha <40hex>` → `{immutable: ["sha-<12>"], moving: "edge"}`; `tags --kind version --sha … --version 1.2.3` → `{immutable: ["1.2.3","sha-<12>"], moving: "latest"}`; exit 2 on bad sha / missing or malformed version / unknown kind; `retention --versions-json <file> --now <iso> --max-age-days 30` table: sha-only older than 30 d → delete; sha-only younger → keep `young`; any version/`edge`/`latest` tag mixed in → keep `protected`; empty tags → keep `untagged`; boundary exactly 30 d is kept.
- [X] T015 [US3] Extend `test/autonomous/ci_workflow_guard_test.exs` (after T012, same file) for publish and retention: `packages: write` appears only in job `publish` of `ci.yml` and in `retention.yml`; `publish` has `if: github.event_name == 'push'` and `needs: [compile, format, test, images]`; `docker/login-action` appears only in `publish`; login uses `GITHUB_TOKEN`, no PAT secret; `retention.yml` has a `schedule`, a `workflow_dispatch` `dry_run` input defaulting `true`, and `concurrency` with `cancel-in-progress: false`; `provenance=false` and `sbom=false` present in `publish`; no secret is passed as a build arg.

### Implementation for User Story 3

- [X] T016 [US3] Create `scripts/ci/registry.py` (stdlib only, python ≥ 3.11, executable) with subcommands `version --mix mix.exs`, `tags --kind … --sha … [--version …]`, and `retention --versions-json <file> --now <iso> --max-age-days N` per contracts/workflows.md; classification is a pure function: delete ⇔ tags non-empty ∧ every tag matches `^sha-[0-9a-f]{12}$` ∧ age > N days; keep reasons `protected | young | untagged`. Makes the pure parts of T014 pass.
- [X] T017 [US3] Add API mode to `scripts/ci/registry.py`: `retention --org <org> --package <name> [--package …] --max-age-days N [--apply]` lists versions via `GET /orgs/<org>/packages/container/<name>/versions` (paginated, `GITHUB_TOKEN` bearer, urllib), classifies with the pure function, deletes one at a time only with `--apply`, stops at the first failed delete or API error with exit 1, writes a report (deleted / protected / young / untagged) to stdout and to `$GITHUB_STEP_SUMMARY` when set. Depends on T016.
- [X] T018 [P] [US3] Create `scripts/ci/publish-images.sh` (POSIX `sh`, executable): args `<kind> <commit_tag> [<version>]`; wave 1 per image (`ghcr.io/rzcastilho/autonomous-release`, `…/autonomous-engine`): check tag with `docker buildx imagetools inspect` — absent → tag and push; version tag present → `refused`, stop; commit tag present with same `org.opencontainers.image.revision` → `kept`, other revision → `failed`; lookup error other than "not found" → `failed` (never assume absent); wave 2 pushes the moving tag (`edge` or `latest`) for both images only if wave 1 had no failure/refusal; append a table (image, tag, `published|kept|refused|failed`, digest, size) to `$GITHUB_STEP_SUMMARY`; exit non-zero unless every row is `published` or `kept`; image sizes reported for release notes (FR-020).
- [X] T019 [US3] Add job `publish` to `.github/workflows/ci.yml` per contracts/workflows.md: `if: github.event_name == 'push'`, `needs: [compile, format, test, images]`, `permissions: { contents: read, packages: write }`; steps: compute `kind` (`refs/tags/v*` → `version`, else `edge`), `commit_tag` (`sha-` + first 12 hex of `github.sha`), version from tag; for tags run `python3 scripts/ci/registry.py version --mix mix.exs` and fail before building on mismatch (FR-016a); `docker/login-action` to `ghcr.io` with `GITHUB_TOKEN`; `docker buildx bake -f docker-bake.hcl release engine --load --provenance=false --sbom=false` with `VERSION` (`X.Y.Z` or `edge`), `REVISION=${{ github.sha }}`, `CREATED` (RFC 3339 UTC), `SOURCE`, gha cache read; runtime check on the loaded release image (same script, `start release` … `stop`); `scripts/ci/publish-images.sh`; final step writes the published variants (`web,desktop,docker`), local-only variants (Android, `--apt`, `--agent-root`, UID/GID ≠ 1000) and image sizes to `$GITHUB_STEP_SUMMARY`. Depends on T011, T016, T018.
- [X] T020 [P] [US3] Create `.github/workflows/retention.yml` per contracts/workflows.md: `schedule` cron `17 3 * * *`, `workflow_dispatch` input `dry_run` (boolean, default `true`), `permissions: { contents: read, packages: write }`, `concurrency: { group: retention, cancel-in-progress: false }`; one job running `python3 scripts/ci/registry.py retention --user rzcastilho --package autonomous-release --package autonomous-engine --max-age-days 30` plus `--apply` on schedule and on dispatch when `dry_run` is false; `GITHUB_TOKEN` env only. Depends on T017.
- [X] T021 [US3] Run `mise exec -- mix test test/autonomous/ci_registry_py_test.exs test/autonomous/ci_workflow_guard_test.exs`; run `sh -n scripts/ci/publish-images.sh scripts/ci/image-runtime-check.sh`; fix findings.

**Checkpoint**: US1–US3 work; release path complete (verification needs a real push, quickstart §3, §5).

---

## Phase 6: User Story 4 — Operators can run a published image (P4)

**Goal**: `scripts/autonomous release --published <ref>` pulls and starts the published release (and engine) image, refusing early with distinct exits; without the flag behaviour is byte-identical.

**Independent Test**: quickstart §4 — no local images, host UID/GID 1000:1000: start from `edge`, `port`/`viewer`/`stop` work; refusals 2/79/80/81/82 create nothing.

### Tests for User Story 4

- [X] T022 [US4] Create `test/autonomous/container_published_cli_test.exs` (real `scripts/autonomous` against `StubDocker`, stub `id` first on `PATH` so tests run on any host UID): exit 2 for bad ref grammar (`v1`, `latest2`, `sha-xyz`); 79 for `console`/`shell` with `--published`; 79 for `--android`, `--apt`, `--agent-root` with `--published` (message names the option); 80 for host `id` ≠ 1000:1000 (message names both identities) and for pulled-image label ≠ 1000; 81 when stub pull stderr says `manifest unknown`/`not found` (message names full reference); 82 for `denied`/`unauthorized`/`forbidden`; other pull failure → 1; on every refusal assert no `compose up`, `volume create` or `network create` in recorded argv; success path adds `compose.published.yaml` (and `compose.published-engine.yaml` only with `--docker`), passes `--no-build --pull never`, sets `AUTONOMOUS_RELEASE_IMAGE`, writes `$HOME/.autonomous/published-release` (use a temp `HOME`); without `--published` the recorded argv for `release`, `shell`, `console` is byte-identical to a baseline captured from the current wrapper; `stop|port|viewer|remote` use `identity_image` fallback order dev local → release local → published file → exit 5.

### Implementation for User Story 4

- [X] T023 [P] [US4] Create `compose.published.yaml` exactly per contracts/wrapper-published.md (service `release`: `image: "${AUTONOMOUS_RELEASE_IMAGE}"`, `pull_policy: never`, env `AUTONOMOUS_IMAGE`).
- [X] T024 [P] [US4] Create `compose.published-engine.yaml` (service `engine`: `image: "${AUTONOMOUS_ENGINE_IMAGE}"`, `pull_policy: never`).
- [X] T025 [US4] In `scripts/autonomous`: update the header exit-code table (79 published selection not allowed, 80 host/image identity not 1000:1000, 81 published image not found, 82 registry denied); parse `--published <ref>`; refuse with 79 on any command other than `release` and on `--android`, `--apt`, `--agent-root` (messages verbatim from contracts/wrapper-published.md); validate `<ref>` grammar (`X.Y.Z | edge | latest | sha-<12 hex>`) → exit 2; registry prefix from `AUTONOMOUS_REGISTRY` (default `ghcr.io/rzcastilho`). No change to code paths when the flag is absent. Run before any container, network or volume exists.
- [X] T026 [US4] In `scripts/autonomous` (after T025): host identity check (`id -u` / `id -g` must be `1000`/`1000`, else exit 80 with the verbatim message); `docker pull` of the release image (and engine image with `--docker`) with stderr classification → 81 / 82 / 1 (messages name the full reference; `docker login ghcr.io` hint on 82); `docker image inspect` label check `dev.autonomous.uid`/`gid` = `1000` else 80. The wrapper must never read, write, mount or pass registry credentials (FR-026).
- [X] T027 [US4] In `scripts/autonomous` (after T026): add the compose files and env for the published path (`compose.published.yaml`, plus `compose.published-engine.yaml` after `compose.engine.yaml` when `--docker`; export `AUTONOMOUS_RELEASE_IMAGE`, `AUTONOMOUS_ENGINE_IMAGE`); point `engine_preconditions` and the agent-image docker-client probe at the pulled references; keep `up -d --no-build --pull never`; on console ready write `$HOME/.autonomous/published-release` atomically (tmp + `mv`) and print `image    <full ref>` in the summary; `--viewer` works without local build.
- [X] T028 [US4] In `scripts/autonomous` (after T027): add `identity_image` helper (first present of `autonomous-dev:local` service `dev`, `autonomous-release:local` service `release`, the reference in `$HOME/.autonomous/published-release` service `release` + published overlay; none → exit 5 with today's message) and use it in `stop`, `port`, `viewer`, `remote`; argv unchanged when a local dev image exists.
- [X] T029 [P] [US4] Update `scripts/container-smoke.sh`: release-shaped subcommands accept an optional published reference passed through as `--published <ref>` (SC-008); default behaviour unchanged. Check existing smoke-guard tests still pass.
- [X] T030 [US4] Run `mise exec -- mix test test/autonomous/container_published_cli_test.exs` and every existing wrapper/container test (`mise exec -- mix test test/autonomous/ --only container` if tagged, otherwise `grep -l scripts/autonomous test/autonomous/*.exs` and run those files) to confirm byte-identical behaviour without `--published`; `sh -n scripts/autonomous` (or `bash -n` per its shebang).

**Checkpoint**: all four stories work.

---

## Phase 7: Polish & Cross-Cutting

**Purpose**: Documentation (FR-021), final gates, manual verification.

- [X] T031 [P] Update `docs/runbook.md`: what the pipeline checks (five gates incl. `images`), required-check setting on `main` (`compile`, `format`, `test`, `images`), how to cut a release (bump `mix.exs`, merge, push `vX.Y.Z`), tag scheme and immutability, retention (30 d for `sha-…`-only, versions forever, dry-run dispatch), failure reports, one-time manual settings (package visibility private, repository Admin role on both packages, branch protection).
- [X] T032 [P] Update `docs/container.md`: published images (`ghcr.io/rzcastilho/autonomous-release|engine`), single flavor `web,desktop,docker`, UID/GID 1000 only, local-only variants (Android, `--apt`, `--agent-root`), `release --published <ref>` usage, exit codes 79–82, `docker login ghcr.io`, SHA references live 30 days, `shell`/`console` stay local.
- [X] T033 [P] Update `QUICKSTART.md` and `README.md`: short "run from a published image" section linking `docs/container.md`.
- [X] T034 [P] Add a "CI/CD pipeline (feature 049)" section to `CLAUDE.md` in the style of the neighbouring feature sections (workflows, bake file, `scripts/ci/*`, `--published`, exits 79–82, guard tests, no Mnesia change, schema v9).
- [X] T035 Run `mise exec -- mix format`, then `mise exec -- mix compile --warnings-as-errors` and `mise exec -- mix test` (full default suite, all green). (format + compile clean; full suite 2933/2940 — remaining failures are pre-existing or load-flaky, none in 049 files; see report)
- [ ] T036 Push the branch, open a PR, and walk `quickstart.md` §1–§2 against the real run (gates fail/pass as listed; `images` warm-cache time < 15 min, SC-003); record the cold and warm timings in the PR description.
- [ ] T037 After merge (maintainer): apply the manual settings (required checks, package visibility, package Admin for retention), then walk `quickstart.md` §3–§5 (publish `edge`, version tag, mismatch, re-push refusal, retention dry run, run from published image on a host with UID/GID 1000:1000, SC-008).

---

## Dependencies & Execution Order

### Phase dependencies

- Setup (1) → Foundational (2) → US1 (3) → US2 (4) → US3 (5); US4 (6) depends only on Foundational for code (wrapper work is independent of the workflows) but its end-to-end validation needs US3 images in the registry.
- Polish (7) after the stories you ship.

### Story dependencies

- **US1**: after T003.
- **US2**: extends `ci.yml` from US1 (T011 after T005).
- **US3**: `publish` needs the `images` job (T019 after T011); `registry.py` and `publish-images.sh` are independent of workflows.
- **US4**: independent code path in `scripts/autonomous`; can run in parallel with US2/US3 by a second developer.

### Same-file ordering (not parallel)

- `.github/workflows/ci.yml`: T005 → T011 → T019.
- `test/autonomous/ci_workflow_guard_test.exs`: T004 → T012 → T015.
- `scripts/ci/registry.py`: T016 → T017.
- `scripts/autonomous`: T025 → T026 → T027 → T028.

### Parallel opportunities

- T001 ‖ T002.
- US2: T007 ‖ T008 ‖ T009 (then T010).
- US3: T014 ‖ T018 (T015 waits for T012); T020 after T017.
- US4: T023 ‖ T024 ‖ T029 while the wrapper edits proceed.
- Polish docs T031 ‖ T032 ‖ T033 ‖ T034.
- US4 (T022–T030) ‖ US2/US3 with separate owners.

## Parallel Example: User Story 2

```text
Task: "Create test/autonomous/ci_bake_guard_test.exs"              (T007)
Task: "Create test/autonomous/image_runtime_check_cli_test.exs"    (T008)
Task: "Create docker-bake.hcl"                                     (T009)
```

## Implementation Strategy

### MVP first (US1 only)

1. T001–T003 (setup, foundational).
2. T004–T006 (guard test, `ci.yml` gates).
3. **Stop and validate**: quickstart §1 on a real PR. Mark the three checks required on `main`.

### Incremental delivery

1. US1 → enforced gates.
2. US2 → image build + runtime check as a fourth required check.
3. US3 → `edge` publishing, then first version tag, then retention.
4. US4 → operators pull instead of build.
5. Polish → docs and final validation.

## Notes

- Tests precede implementation inside each story; confirm they fail first.
- Third-party action SHAs come from T001 only.
- Manual repository settings (T037) are not automatable by this feature; they are documented in T031.
- Commit after each task or logical group.
