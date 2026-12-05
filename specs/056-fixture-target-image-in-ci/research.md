# Research: Fixture target image in CI (056)

No `NEEDS CLARIFICATION` remained in the spec after the 2026-11-23 clarify session. The
items below are the design decisions planning had to make, each checked against the code on
this branch (stacked on 055).

## R1 — Where the fixture lives

- **Decision**: `test/fixtures/ci_target/` holds `.autonomous.toml` and the manager file
  `bin/fixture-tool`. The directory is passed as `--repo` to the same scripts a start uses.
- **Rationale**: `target_file.py check` and `target_image.py ensure` take any absolute
  directory as the target checkout; they read `<repo>/.autonomous.toml` and the manager
  `files` relative to it (`load_target_file/1`, `file_ok/4`). The drift warning runs
  `git -C <repo> ls-files/diff`, which works in a subdirectory of the orchestrator's own
  checkout, so a committed fixture produces no warning. `test/fixtures/` is already the
  home of hermetic inputs, and no wrapper path reads it (the wrapper reads only
  `--target`). The repository root has no `.autonomous.toml`, and must keep none, so the
  orchestrator's own checkout is never mistaken for a configured target (FR-001).
- **Alternatives**: repository root `.autonomous.toml` (rejected: it would configure the
  orchestrator repo as a target, which FR-001 forbids); `scripts/ci/fixture/` (rejected:
  `scripts/` is shipped tooling, not test input).

## R2 — Which builder builds the fixture

- **Decision**: the fixture build step sets `BUILDX_BUILDER: default` in its `env`.
  `target_image.py` is not changed.
- **Rationale**: the `images` job runs `docker buildx create --name ci --driver
  docker-container --use`. With that builder selected, `docker build` (an alias of
  `buildx build`) cannot resolve `FROM autonomous-release:ci` from the local image store
  and does not load its result, so the fixture build would fail for a reason unrelated to
  the change under test. `BUILDX_BUILDER=default` selects the `docker` driver for that one
  process only; the bake step keeps the `ci` builder and its local layer cache. The argv
  of `target_image.py` stays fixed, as its contract requires (FR-022).
- **Alternatives**: `docker buildx use default` as a separate step (rejected: changes the
  builder for every later step, invisible at the build step); a `--builder` option in
  `target_image.py` (rejected: changes an operator-facing contract for a CI-only need);
  building the fixture through bake (rejected: FR-006 requires the generation path the
  wrapper uses).

## R3 — How the workflow drives build, start, checks and cleanup

- **Decision**: `scripts/ci/image-runtime-check.sh` gains a kind `fixture` and four
  subcommands: `build fixture <dir> <base>`, `manager fixture <tool>`, `package fixture
  <pkg>`, `docker fixture`. `start fixture` takes no image argument: it uses the tag that
  `build` recorded. `stop fixture` also removes the fixture's target images by label.
- **Rationale**: the script already owns per-kind state (`$BASE/<kind>/container`), the
  `ok|FAIL <step> <kind> (<uid>:<gid>)` line shape (FR-014), the account shim (`dexec`)
  for a non-default identity, and the always-run `stop`. Recording the tag in
  `$BASE/fixture/image` keeps it out of `GITHUB_ENV` and lets `stop` clean up even when
  `start` never ran (FR-015). The existing `browsers`, `display`, `viewer` and
  `entrypoint` code runs unchanged with the new kind (FR-011).
- **Alternatives**: a separate `fixture-check.sh` (rejected: duplicates the identity
  shim, line shape and state handling); passing the tag through `GITHUB_ENV` (rejected:
  a second state channel, and `stop` would need it too).

## R4 — Identity of the fixture container

- **Decision**: kind `fixture` uses `AUTONOMOUS_CHECK_ANY_IDENTITY` (default `1003:1004`)
  with the same validation as `release-any` (numeric, not root, not `1000:1000`).
- **Rationale**: FR-010 and the spec's Assumptions name that identity. It also proves
  the target layer's `chmod -R a+rX /opt/autonomous` and the manager path work for an
  identity the base image never created.

## R5 — The fixture's manager

- **Decision**: manager `fixture`, `install = ["mkdir -p /opt/toolchain/fixture/bin"]` (the validator requires `install` and `run`), `files = ["bin/fixture-tool"]` (a committed POSIX
  `sh` script printing `fixture-tool 1`), `run` installs it with
  `install -D -m 0755 bin/fixture-tool /opt/toolchain/fixture/bin/fixture-tool`, and
  `path = ["/opt/toolchain/fixture/bin"]`. No network.
- **Rationale**: the check must prove what the generation path does for every manager:
  `COPY` of the declared file, `run` in `TARGET_ROOT`, the `path` entry in `PATH` and
  `AUTONOMOUS_TARGET_PATH`, the permissions step and its check, and execution by a
  non-root identity. A network-free manager proves all of it, cannot flake (spec edge
  case: no retry is added), adds seconds to the build, and depends on nothing in the
  base. The spec allows any small deterministic installer (Assumptions).
- **Alternatives**: `mise` with a pinned tool (rejected: network download, slower, and
  a mise outage would fail CI for reasons unrelated to the change); an npm package
  (rejected: network, and it couples the manager check to the `web` recipe's Node.js).

## R6 — The fixture's system package and setup step

- **Decision**: `apt = ["jq"]`; `setup = ["jq --version && fixture-tool"]`.
- **Rationale**: `jq` is in none of the base's apt lists (`Dockerfile` base, desktop,
  release stages; `scripts/apt/base-packages`), so the `packages:` step really installs
  something and the `package` check cannot pass on the base alone. It is small. The
  setup step uses the package and the manager tool, which proves the documented order
  (capabilities, packages, managers, setup) and that the manager `PATH` is in effect at
  build time.

## R7 — Playwright version guard (FR-004)

- **Decision**: the fixture pins `web = { playwright = "1.49.1" }`. A default-suite test
  asserts it equals `ARG PLAYWRIGHT_VERSION=` in `Dockerfile`, naming both values on
  failure.
- **Rationale**: the `web` recipe takes the version as a required parameter and has no
  default of its own (`scripts/capabilities/web.sh`). The pin a recipe follows "by
  default" is the `Dockerfile` ARG: `capability_recipes_test` already holds every recipe
  pin equal to the `Dockerfile` ARG defaults, and `docker-bake.hcl` forbids overriding
  it. Equality keeps the fixture build on the same browser set the release base already
  carries.

## R8 — Android

- **Decision**: `android` stays off. No measurement is run in this slice.
- **Rationale**: the Android recipe needs an SDK, a system image and an emulator
  (several GB). The `images` job already builds three images within `timeout-minutes:
  60` and frees disk to fit them. The spec's default holds until a measurement says
  otherwise; enabling it later is a fixture-only change. The local smoke script
  (`scripts/container-smoke.sh capabilities`) keeps covering it.

## R9 — Python on the runner

- **Decision**: the validation and build steps call `python3 -I scripts/target_file.py`
  and `python3 -I scripts/target_image.py` on the runner. Implementation confirms the
  runner's `python3` is ≥ 3.11 on the first CI run. If it is older, the job adds
  `actions/setup-python` pinned by commit SHA (GitHub-owned, recorded in
  `action-pins.md`) before the validation step.
- **Rationale**: FR-005 requires the validator an operator start uses, and both scripts
  need `tomllib`. When Python is too old they already exit 2 with
  `needs python3 >= 3.11 (tomllib)`, so the failure is loud, not silent.
- **Alternatives**: running the validator inside a pulled Python image (rejected: an
  extra registry dependency before any build).

## R10 — Segment, state root and collision safety

- **Decision**: segment `ci-fixture-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}`;
  state root `$BASE/fixture/state` (under `RUNNER_TEMP`). Container name
  `autonomous-ci-fixture`.
- **Rationale**: `target_image.py` locks per segment under the state root and, after a
  build, removes the segment's other images that no container uses. A fixed segment on
  a shared runner could let one job delete another job's fixture image. A per-run
  segment makes the image repository `autonomous-target-ci-fixture-<run>-<attempt>`
  distinct per job, and `stop` removes exactly the images labelled
  `dev.autonomous.segment=<segment>`. The container name follows the existing
  `autonomous-ci-<kind>` pattern and differs from every existing kind (spec edge case).

## R11 — Placement in the job and time budget

- **Decision**: the validation step runs right after checkout (before "Build dev,
  release and engine images"). The fixture block (build, start, entrypoint, browsers,
  display, viewer, manager, package, docker, stop) runs after the `release` and
  `release-any` stop steps. `timeout-minutes` stays 60; implementation records the
  measured job duration on a cold cache in the PR, and raises the limit once, with
  that measurement, only if needed (SC-007).
- **Rationale**: the fixture image is built on `autonomous-release:ci`, which must exist
  first. Running it after the other kinds stop frees their containers' memory and keeps
  the existing steps exactly where they are (FR-011). The fixture build reuses the
  release image's browser download (the recipe skips browsers already present in
  `PLAYWRIGHT_BROWSERS_PATH`), so the expected added time is the `docker` recipe
  download, the `jq` install and the final layers.

## R12 — Cache independence (FR-009)

- **Decision**: the fixture build uses the `default` builder's local store only; the
  runner starts clean, and `stop fixture` removes the image. No `actions/cache` entry
  stores fixture layers.
- **Rationale**: a cold and a warm run differ only in how the release base was built,
  which the bake cache already governs; the fixture build itself never reads a cache an
  earlier run left.
