# Research: Retire build flags (064)

Every decision below was resolved from the current tree (`scripts/autonomous`, `Dockerfile`,
`compose.yaml`, `scripts/capabilities*`, `scripts/target_image.py`, the guard tests) and the
spec's clarifications. No open NEEDS CLARIFICATION remains.

## R1. Where the refusal lives in the wrapper

- **Decision**: In the option-parse loop of `scripts/autonomous`, next to the feature 063
  `--agent-root` refusal. For `build | shell | console | release`, each of `--web`, `--desktop`,
  `--android`, `--docker`, `--apt <v>` and `--apt=<v>` appends its file key to a `retired`
  list (the `--apt` value is consumed and never validated). After the loop, a non-empty list
  dies with exit 2 and one message naming every key, in argv order, de-duplicated. On every
  other command the flags fall through to the existing `unknown option` + usage (exit 2).
- **Rationale**: Parse time is before the compose-version probe (the first docker call), so
  FR-002's "before any docker call" holds for free and the refusal fires ahead of the
  `--published` block, which is how FR-004 is met without a special case. Collecting instead
  of dying on the first hit gives FR-003.
- **Unknown option after a retired flag**: the `-*)` unknown branch first checks the
  `retired` list and, when non-empty, emits the retired-flag refusal instead of the usage
  error (edge case: "names the retired flag when it is the first problem found"). An unknown
  option *before* any retired flag keeps today's usage error. Both are exit 2.
- **Alternatives**: refuse on every command like `--agent-root` (rejected: the spec's edge
  case keeps the unknown-option error for commands that never took the flag, and `--web` on
  `stop` was never a documented option); refuse only the first flag (rejected: FR-003).

## R2. Message wording

- **Decision**: One line per invocation:
  `autonomous: retired option(s) --web, --apt: declare image.capabilities.web, image.apt in .autonomous.toml instead; nothing was started`
  (exact grammar in `contracts/wrapper-retired-flags.md`). Mapping: `--web` →
  `image.capabilities.web`, `--desktop` → `image.capabilities.desktop`, `--android` →
  `image.capabilities.android`, `--docker` → `image.capabilities.docker`, `--apt` → `image.apt`.
- **Rationale**: Mirrors the 063 refusal (flag, file key, what to do). One line keeps the
  CLI tests simple and names every flag (FR-003).

## R3. Playwright shell variable

- **Decision**: `build` only: when `${PLAYWRIGHT_VERSION:-}` is non-empty, die 2 with
  `PLAYWRIGHT_VERSION is retired: declare image.capabilities.web = { playwright = "X.Y.Z" } in .autonomous.toml instead; nothing was built`.
  Checked after the parse loop (so a retired flag on the same line is reported first) and
  before the compose probe. `compose.yaml` loses its `PLAYWRIGHT_VERSION` build arg, so no
  command reads the variable any more.
- **Rationale**: FR-005 and the assumption that only `build` read it. The variable name stays
  as the web recipe's internal parameter (`scripts/capabilities.py` maps `playwright` →
  `PLAYWRIGHT_VERSION` inside the target build); that is not the operator's shell.
- **Alternatives**: refuse on every command (rejected by the spec: breaks operators who set
  it for other tools).

## R4. Exit 79

- **Decision**: Delete the two build-only branches (`--android` and `deferred_unknown`) and the
  `deferred_unknown` variable. Keep `die 79` for `--published` with a command other than
  `release`. Header comment and usage: 79 = "published selection not allowed with this
  command". The usage line "not combinable with --android, --apt" goes.
- **Rationale**: FR-004. The retired refusal already fired at parse time, so nothing reaches
  the old branches.

## R5. The engine sidecar decision

- **Decision**: `with_docker` stays as the wrapper's internal state but is set only by
  `capabilities_apply` from `cap_docker`. `engine_from_file` is removed (it is now always equal
  to `with_docker`); `engine_preconditions` builds the missing local engine image through
  `target_image.py engine` for every local start, and its two exit-5 messages name
  `image.capabilities.docker`. The top-level `compose_at_least 2.24.4` check under `--docker`
  goes; the one inside `capabilities_apply` remains (its message already names the key). The
  `--android` top-level `kvm_overlay` call goes; `capabilities_apply` calls it from
  `cap_android`. Published starts already run `capabilities_apply` before
  `published_preflight`, so a file with `docker = true` still pulls the published engine image.
- **Rationale**: FR-008, FR-008a, FR-010, FR-011 with no new code path: feature 055 already
  wired the file-driven path; this slice deletes the flag-driven one.
- **Alternatives**: keep `engine_from_file` as an alias (rejected: two names for one fact).

## R6. `build`

- **Decision**: `build` runs `docker compose -p autonomous-bootstrap -f compose.yaml build dev`
  (plus `release` with `--release`). No `WITH_*`/`EXTRA_APT_PACKAGES` exports, no
  `compose.engine.yaml`, no `engine` service.
- **Rationale**: FR-008 (clarification 3: engine on demand only).

## R7. Dockerfile

- **Decision**: Remove global `ARG WITH_WEB`/`WITH_ANDROID`; the stages `cap-web-0|1`,
  `desktop-stage`, `cap-android-0|1`; in `base`, the `EXTRA_APT_PACKAGES`, `WITH_DOCKER`,
  `COMPOSE_VERSION`, `BUILDX_VERSION` ARGs and re-declared `ARG DOCKER_VERSION`, the
  extra-package `RUN` (and its `/etc/autonomous/apt-packages` record) and the docker-client
  `RUN` (and `/etc/autonomous/container-engine`). `base` becomes `FROM base-pre AS base` (or
  `base-pre` is folded back into `base`; the plan picks the fold, see below). The global
  `ARG DOCKER_VERSION=29.9.2` stays for `FROM docker:${DOCKER_VERSION}-dind-rootless AS engine`.
  Kept: base-packages block and record, ssh known hosts, `scripts/android-emulator` copy.
- **Fold `base-pre` into `base`**: chosen. `base-pre` existed only so the capability stages
  could branch off it; with them gone a single `base` stage is simpler. Stage names `base`,
  `toolchain`, `dev`, `build`, `release`, `engine` are unchanged, so `docker-bake.hcl` targets
  and `compose.yaml` targets are unaffected.
- **`android-emulator` helper**: stays in the base (it is not capability content and the
  android recipe does not install it; removing it would change what an android target gets,
  FR-015). Only its two hint messages change to name `image.capabilities.android`.
- **Alternatives**: keep empty `-0` stages (rejected: dead blocks that look like a path, US2).

## R8. Recipes stay byte-identical

- **Decision**: Do not edit `scripts/capabilities/*.sh`, not even their header comments that
  say "Installs what `build --web` does" or "Pins equal the Dockerfile ARG defaults".
- **Rationale**: `target_image.py` reads each in-use recipe's bytes into the generated build
  context and the plan hash (`capability_inputs`), and FR-015 says recipes are unchanged. (The
  rebuilt base has a new image ID, and the base ID is a hash input, so every target image is
  re-tagged once after the next `build` anyway; that is ordinary 053 behaviour for any base
  rebuild, not something this slice adds. SC-006 is about wrapper output and container
  arguments for the same images.) The stale comments are
  recorded here and in the plan as a known, accepted wording drift; the registry module
  `scripts/capabilities.py` is not hashed and its "order of the base blocks in the Dockerfile"
  comment is reworded.
- **Verification**: `target_image_py_test` tag fixtures stay green unchanged.

## R9. Pin guards (FR-015a, FR-015b)

- **Decision**:
  - `capability_recipes_test`: replace "every recipe pin equals the Dockerfile ARG default"
    with (a) the Dockerfile declares no `PLAYWRIGHT_VERSION`, `COMPOSE_VERSION`,
    `BUILDX_VERSION`, `ANDROID_*` ARG and its only capability ARG is the global
    `DOCKER_VERSION`; (b) FR-015b: Dockerfile global `ARG DOCKER_VERSION=` equals
    `DOCKER_VERSION=` in `scripts/capabilities/docker.sh`, failing with both values named.
  - `ci_fixture_guard_test`: Playwright has no recipe pin (the web recipe takes the version
    only from the file, `${PLAYWRIGHT_VERSION:?}`), so "fixture pin equals Dockerfile ARG"
    becomes "fixture pin is an exact `MAJOR.MINOR.PATCH`" plus "the Dockerfile has no
    `PLAYWRIGHT_VERSION`". This is the one pin FR-015a cannot compare against a recipe; it is
    recorded as a known narrowing, not a gap: the file is the only Playwright source by design.
- **Alternatives**: add a default Playwright pin to `web.sh` (rejected: changes recipe bytes
  and the file schema's "required" semantics, FR-015).

## R10. Compose and bake

- **Decision**: `compose.yaml` dev and release `build.args` drop `WITH_WEB`, `WITH_DESKTOP`,
  `WITH_ANDROID`, `EXTRA_APT_PACKAGES`, `WITH_DOCKER`, `PLAYWRIGHT_VERSION`. Header comments of
  `compose.engine.yaml`, `compose.engine-viewer.yaml`, `compose.published-engine.yaml`,
  `compose.android.yaml`, `compose.desktop-viewer.yaml` name the file keys. `docker-bake.hcl`'s
  "never set" comment shrinks to `DOCKER_VERSION` (the others no longer exist);
  `ci_bake_guard_test` keeps asserting bake sets none of the removed names.
- **Rationale**: compose interpolation was the only path from the shell into these args.

## R11. Smoke checks

- **Decision**: every flag-built smoke path moves to a fixture target file written by the
  smoke function into its temp target (same shape as `test/fixtures/ci_target/.autonomous.toml`):
  - `us5` (web/desktop) and `us6` (android) image checks (`build_caps --build-arg WITH_*`) →
    a fixture declaring the capability, built with `target_image.py ensure` on the local base;
    same assertions. `build_caps` is removed; `us5`'s "no capability options" image is the
    plain local base.
  - `engine` smoke and `published-identity` step 1 (`--docker`) → a fixture with `docker = true`,
    started without the flag; step 14 ("without `--docker`") becomes "file without `docker`".
  - `sysdeps`: the `/etc/autonomous/apt-packages` half is deleted (FR-007); the
    `base-apt-packages` half stays.
  - `capabilities` scenario f (`docker = true` plus `--docker`) becomes "plus `--docker` is
    refused with exit 2 naming `image.capabilities.docker`"; the precondition that the base was
    built without flags becomes an assertion (the base can no longer carry them).
  - `base_apt_packages_guard_test` takes its package grammar from `scripts/target_file.py`
    `APT_RE` (same regex) instead of the removed wrapper `add_apt`.
  - a new `retired-flags` smoke hook (added to the dispatcher and to `all`) runs each refusal against a real wrapper with no stub and
    asserts no container/image/volume/network delta (SC-001).

## R12. Elixir side

- **Decision**: no behaviour change under `lib/`. `ContainerEngine` and
  `Web.ContainerEngineView` moduledocs and the `ConfigLive` comment that say "started with
  `--docker`" are reworded to "started with the engine sidecar (`image.capabilities.docker`)".
  `ContainerEngine.requested?/0` still reads `AUTONOMOUS_CONTAINER_ENGINE` from the entrypoint.
- **Rationale**: the signal is the entrypoint export, unchanged.

## R13. Constitution

- **Decision**: an amendment is needed (FR-016): Principle III states
  the sidecar is created "through the explicit `--docker` option, or through `docker = true`".
  The amendment removes the option clause and adds "a build-time capability or package option"
  to Principle II's retired-settings list. Version **17.0.0** (MAJOR): it removes a permitted
  way to create the privileged sidecar, matching the 063 (16.0.0) and 039 (7.0.0) precedents
  for removed operator paths. Sync Impact Report prepended per Governance.
- **Rationale**: Principle VII and Governance: the constitution must not describe a path the
  code refuses.
- **Alternatives**: PATCH (rejected: removing an operator-facing path is not a clarification).

## R14. Documentation scope

- **Decision**: rewrite `docs/container.md` (system packages, volumes, published images,
  testing capabilities, Android, exit-code table), `docs/runbook.md`, `docs/enforcement.md`,
  `README.md`, `QUICKSTART.md`, `CLAUDE.md` (feature 037/046/055/057 paragraphs) and
  `.env.example` (the "Desktop capability" header points at `image.capabilities.desktop`; it
  already offers no capability or Playwright variable). Each surviving mention of a removed
  flag sits in a "Retired (feature 064)" note naming the key. `specs/0xx-*` history untouched.
