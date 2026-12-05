# Research: CI/CD Pipeline — Checks, Build, and Image Releases

**Feature**: 049-ci-cd-pipeline | **Date**: 2026-11-09 | **Spec**: [spec.md](spec.md)

Facts below were read from the repository on 2026-11-09 (`Dockerfile`,
`compose*.yaml`, `scripts/autonomous`, `scripts/container-entrypoint.sh`,
`config/config.exs`, `test/test_helper.exs`, `mix.exs`, `mise.toml`). Claims about
third-party services are marked **(verify at implement)** where they could not be
checked offline.

## R1 — Automation platform and workflow shape

**Decision**: GitHub Actions, one workflow `.github/workflows/ci.yml` triggered by
`pull_request` (to `main`), `push` (to `main`), and `push` of tags `v*.*.*`; plus a
second workflow `.github/workflows/retention.yml` (schedule + `workflow_dispatch`).
Jobs in `ci.yml`: `compile`, `format`, `test`, `images` (all events) and `publish`
(push events only, `needs` all four).

**Rationale**: The repo is on GitHub under `rzcastilho` (spec Assumptions). One
workflow means gates run once per commit; `publish` is a dependent job, so FR-014
(publish only after gates and image builds pass for that exact commit) is enforced
by the job graph, not by a second workflow polling statuses. Separate jobs give one
status check per gate (FR-007, FR-009).

**Alternatives considered**: separate `release.yml` (gates would run twice on a
`main` push, or need cross-workflow status lookups); one job with steps per gate
(only one required check, a failing format step hides whether tests pass).

## R2 — Toolchain in CI (FR-002)

**Decision**: `jdx/mise-action` reads the repository's `mise.toml`; every step runs
`mise exec -- mix …`. The mise data directory is cached keyed on
`hashFiles('mise.toml')`. No Elixir/OTP version literal appears in any workflow.

**Rationale**: `mise.toml` is the only version source (constitution Technology
Stack; Dockerfile comment "FR-010"). `erlef/setup-beam` needs its own version
inputs (or `.tool-versions`), which would be a second pin.

**Risk**: mise builds Erlang from source on Linux unless a precompiled build is
available **(verify at implement)**; a cold run can take 10–20 min. The cache makes
it a once-per-pin cost. SC-003 (15 min) is stated for a warm cache.

**Alternatives considered**: running the Mix gates inside the CI-built dev image
(serialises gates behind the slowest image build; SC-003 at risk); `setup-beam`
(second pin).

## R3 — Mix gates and caching (FR-003..FR-010)

**Decision**:

- `compile`: `mise exec -- mix compile --warnings-as-errors` (dev env). `mix.exs`
  already sets warnings as errors; the flag is belt and braces.
- `format`: `mise exec -- mix format --check-formatted` (prints the unformatted
  files).
- `test`: `mise exec -- mix test` — `test_helper.exs` already excludes
  `:integration` and `:census`; the workflow passes no `--include`. Test failures
  are printed by ExUnit with file:line. No retry wrapper (Edge Case: flaky tests stay
  visible).
- A local composite action `.github/actions/mix-setup` does: checkout is done by
  the caller; mise-action; restore `deps` + `_build` with key
  `mix-${os}-${hashFiles('mise.toml')}-${hashFiles('mix.lock')}-${MIX_ENV}`
  (exact key only, no prefix `restore-keys`, so a stale `_build` is never
  restored); `mix deps.get` + `mix deps.compile`; if either fails with a restored
  cache, delete `deps` and `_build` and run both once more from clean (FR-010
  fallback). A failure from clean fails the job, naming the dependency (Mix prints
  it; Git-SHA deps that cannot be fetched fail here — Edge Case).
- Concurrency: `group: ci-${{ github.event.pull_request.number || github.ref }}`,
  `cancel-in-progress: ${{ github.event_name == 'pull_request' }}` (FR-008; a
  `main` or tag run is never cancelled mid-publish).

**Hermeticity**: `config/config.exs` `:test` block pins `transcript_root`,
`autonomous_root` (Mnesia) under `System.tmp_dir!()` and a credentialed answer for
facade tests; `test_helper.exs` removes the store dir on exit. Nothing reads
`~/.autonomous`. Any test that fails only on the runner is a defect to fix in the
test, not a CI exception (Edge Case). Git-using tests run `git init` in tmp dirs; if
a test needs a commit identity it must set it itself — surfaced, not patched in
the workflow.

## R4 — Image build definition shared by CI and release

**Decision**: add `docker-bake.hcl` at the repo root with targets `dev`, `release`,
`engine` (contexts and Dockerfile targets as in `compose.yaml` /
`compose.engine.yaml`) and a group `ci` = all three. Fixed args: `UID=1000`,
`GID=1000`, `WITH_WEB=1`, `WITH_DESKTOP=1`, `WITH_DOCKER=1`; `WITH_ANDROID`,
`EXTRA_APT_PACKAGES`, `WITH_AGENT_ROOT` left at Dockerfile defaults (off).
`PLAYWRIGHT_VERSION` and `DOCKER_VERSION` are NOT set in the bake file — the
Dockerfile default is the one pin. Variables `VERSION`, `REVISION`, `CREATED`,
`SOURCE` feed OCI labels (R7). CI calls
`docker buildx bake -f docker-bake.hcl ci --load` with `--set *.cache-from/to`.

**Rationale**: FR-020/FR-020a need CI and release to build exactly the same
options; one file states them once. A guard test checks the bake file against
`compose.yaml` build args (same arg names; no version pins duplicated).

**Alternatives considered**: bake reading `compose.yaml` directly (needs
`AUTONOMOUS_*` interpolation variables, args come from env — fragile);
`docker/build-push-action` per target with inline args (three copies of the args).

## R5 — Layer cache (FR-013)

**Decision**: BuildKit `type=gha` cache, `mode=max`, one scope per target
(`scope=dev|release|engine`). PR runs read and write it; caches written on `main`
are readable by PRs (GitHub cache scoping by base branch).

**Risk**: the repository cache quota (10 GB per repository by default
**(verify at implement)**) is tight for three images that include browsers; eviction
makes a run cold, not wrong. Mitigation if measured too slow: registry cache
(`type=registry`) written only by `main`, read by same-repo PRs.

**Runner disk**: loading dev + release (browsers in both) plus the toolchain stage
may exceed the free disk of a standard runner; the `images` job first removes
preinstalled SDKs it does not use (`/usr/share/dotnet`, `/usr/local/lib/android`,
`/opt/ghc`) and reports `df -h`.

## R6 — Headless runtime check (FR-013a..c)

**Decision**: `scripts/ci/image-runtime-check.sh` (POSIX sh), one subcommand per
reported step so each is a separate workflow step (FR-013a):
`start <dev|release> <image>`, `entrypoint`, `browsers`, `display`, `viewer`,
`stop`. The instance container runs with `--network none` (FR-013c: nothing beyond
the runner is reachable); probes run inside it with `docker exec`.

- Fixture: a throwaway git repo and state root under `$RUNNER_TEMP`, owned
  `1000:1000` (`sudo chown`), mounted at the same path inside and out (as
  `compose.yaml` does).
- `release`: `AUTONOMOUS_SECRET_KEY_BASE` is a fresh random 64-hex value;
  `AUTONOMOUS_DISPLAY_VIEWER=1` makes the entrypoint start Xvfb, x11vnc and
  websockify (entrypoint step 6). Command `release`.
- `dev`: ENTRYPOINT is `/workspace/scripts/container-entrypoint.sh`, so the checkout
  is mounted at `/workspace`, with named volumes for `_build`/`deps`. The dev
  entrypoint runs `mix deps.get` (network) when `deps/.autonomous_lock_hash` does
  not match `mix.lock`. So `start dev` first runs the image's `identity` command
  **with** network to fill the volumes (this is build preparation and is reported
  as its own step `prepare`), then starts `console` with `--network none`; the
  second boot finds the marker and only runs an offline `mix compile`.
- `entrypoint`: polls `curl -fsS -o /dev/null http://127.0.0.1:4000/` inside the
  container (any HTTP status = up, as `wait_for_console` treats it) until a bound
  (default 300 s), failing early if the container exits; prints the last log lines
  on failure.
- `browsers`: `node` with the global `playwright` (`NODE_PATH` is set in the image)
  launches `chromium`, `firefox`, `webkit` headless, each loads
  `data:text/html,<title>ok</title>` and checks the title; one result line per
  browser.
- `display`: `DISPLAY=:99 xdpyinfo` (or the `/tmp/.X11-unix/X99` socket) inside the
  container.
- `viewer`: `curl -fsS http://127.0.0.1:6080/vnc.html` inside the container.
- No engine sidecar, no `--with-login`, no SSH agent, no `GH_TOKEN`, no
  `ANTHROPIC_*` (FR-013c). The entrypoint's "no agent credentials" line is a
  warning and does not block.

**Alternatives considered**: `scripts/container-smoke.sh us5/us6` (needs a host
login and a full wrapper start; spec keeps smoke manual); publishing the port and
probing from the runner (needs a network; `--network none` is the stronger proof).

## R7 — Registry, names, tags, metadata (FR-015..FR-017, FR-025b)

**Decision**:

- Registry: GHCR, `ghcr.io/rzcastilho/autonomous-release` and
  `ghcr.io/rzcastilho/autonomous-engine`. Dev image never pushed.
- Tags: `main` push → `edge` + `sha-<12 hex>`; tag `vX.Y.Z` → `X.Y.Z` +
  `sha-<12 hex>` + `latest`. 12 hex chars: short enough to type, collision risk
  negligible for one repo.
- Labels (bake): `org.opencontainers.image.version` (`X.Y.Z` or `edge`),
  `.revision` (full SHA), `.source` (`https://github.com/rzcastilho/autonomous` —
  this also links the package to the repository), `.created` (RFC 3339 UTC),
  plus `dev.autonomous.uid=1000`, `dev.autonomous.gid=1000`,
  `dev.autonomous.variants=web,desktop,docker`.
- Provenance/SBOM attestations off (`--provenance=false --sbom=false`): they add
  untagged manifests to the package, which retention (R10) would otherwise have to
  reason about.
- Visibility: an org package created by a workflow on a private repository is
  private and inherits repository access **(verify at implement)**; the runbook
  tells maintainers to confirm visibility once (FR-017).

## R8 — Immutable tags and the commit tag on a version release (FR-016, FR-016a)

**Decision**: tags are pushed in two waves. Wave 1 (immutable): for each image,
check whether the tag exists (`docker buildx imagetools inspect`): absent → push;
version tag present → refuse the whole release (FR-016, scenario 3); commit tag
present → keep it untouched **if** its `revision` label equals this commit
(it was published by the `main` push of the same commit), else fail. Wave 2
(moving: `edge` or `latest`) runs only when wave 1 succeeded for both images, so
`latest`/`edge` never point at an incomplete set. A lookup error that is not
"not found" fails the run (fail safe, never "assume absent").

**Rationale**: a version tag is normally pushed on a commit already on `main`, whose
`sha-…` tag exists from the `edge` publish. Refusing would make every release
fail; overwriting would violate FR-016. Keeping it is correct because both images
are built from the same commit (SC-006 holds for both digests).

**Version check (FR-016a)**: `scripts/ci/registry.py version` reads the single
`version: "X.Y.Z"` literal from `mix.exs` (fails if there is not exactly one); the
`publish` job compares it with the tag before building anything.

**Report (FR-019)**: every push result goes to `$GITHUB_STEP_SUMMARY` as a table
(image, tag, published / kept / refused / failed, digest, size); the job fails if
any row is not published or kept.

## R9 — Credentials scope (FR-018, SC-007)

**Decision**: workflow-level `permissions: contents: read`. Only the `publish` job
gets `packages: write`; only `retention.yml` gets `packages: write` (deletion). No
`pull_request_target` anywhere. Login uses the job's `GITHUB_TOKEN`
(`docker/login-action`), never a stored PAT. Fork PRs never run `publish`
(`if: github.event_name == 'push'`) and receive a read-only token anyway. No
secret is a build arg (Dockerfile header). Third-party actions pinned by full
commit SHA (resolved at implement time) with the version in a comment.

## R10 — Retention (FR-016b, SC-009)

**Decision**: `retention.yml` runs daily and on `workflow_dispatch` (input
`dry_run`, default `true` for manual runs). `scripts/ci/registry.py retention`
lists versions of both packages via the REST API
(`GET /users/rzcastilho/packages/container/<name>/versions`, paginated), and
classifies each with a pure function:

- delete ⇔ tags non-empty, every tag matches `^sha-[0-9a-f]{12}$`, and
  `created_at` older than 30 days;
- keep otherwise — any version, `edge` or `latest` tag ⇒ protected; untagged
  versions are kept and counted (not in this feature's scope).

Deletes run one at a time; the first failure stops the run with a non-zero exit
(no further deletes). The report lists deleted, kept-protected, kept-young,
kept-untagged.

**Permission**: deleting org package versions with `GITHUB_TOKEN` needs the
repository to hold the Admin role on each package **(verify at implement)** — a
one-time manual setting documented in the runbook, like branch protection.

## R11 — Wrapper: starting from a published image (FR-022..FR-026)

**Decision**: new option `--published <ref>` on `release` only.

- Grammar: `X.Y.Z` | `edge` | `latest` | `sha-<12 hex>`; anything else exit 2.
- Registry prefix: `AUTONOMOUS_REGISTRY` (default `ghcr.io/rzcastilho`), so tests
  and forks can point elsewhere.
- Order, all before any container/network/volume exists: (1) parse — `--published`
  on any command but `release` → exit 79; with `--android`, `--apt` or
  `--agent-root` → exit 79 naming the option; (2) host `id -u`/`id -g` must be
  `1000`/`1000` else exit 80 naming both; (3) `docker pull` the release image (and
  the engine image with `--docker`): "manifest unknown"/"not found" → exit 81,
  "denied"/"unauthorized" → exit 82; each message names the full reference; (4)
  pulled image label `dev.autonomous.uid/gid` must be `1000` (defensive; exit 80).
- Compose: new overlays `compose.published.yaml` (release: `image:
  ${AUTONOMOUS_RELEASE_IMAGE}`, `AUTONOMOUS_IMAGE` env) and
  `compose.published-engine.yaml` (engine: `image: ${AUTONOMOUS_ENGINE_IMAGE}`),
  the latter only with `--docker`. Both keep `pull_policy: never` — the wrapper
  already pulled. Without `--published` no overlay is added and every call is
  byte-identical (FR-023).
- `engine_preconditions` checks the published engine image instead of
  `autonomous-engine:local`.
- `stop`, `port`, `viewer`, `remote` need an image only to derive the identity.
  Today they require `autonomous-dev:local` (or `-release:local`). New helper
  `identity_image`: dev local → release local → the reference in
  `$HOME/.autonomous/published-release` if present locally (written by a
  successful `--published` start) → exit 5 as today. Machines with local images
  see no change.
- Registry login is the operator's own `docker login ghcr.io` (FR-026); the wrapper
  never reads, writes or passes registry credentials.

**Why `--published` and not `--image`**: the wrapper already prints "image …
not found; run scripts/autonomous build" for local images; a distinct word keeps
the two failure families apart.

**Exit codes** (new, documented in the wrapper header): 79 published selection not
allowed with this command/option; 80 host identity is not 1000:1000; 81 published
image not found; 82 registry denied access.

## R12 — Tests

**Decision** (all in the default hermetic suite, no network, no Docker):

- `test/autonomous/ci_workflow_guard_test.exs` — text guards over
  `.github/workflows/*.yml`: no `pull_request_target`; top-level
  `contents: read`; `packages: write` only in `publish` and `retention`; no
  `--include`, `integration`, `census`, `ANTHROPIC_`, `CLAUDE_CODE_OAUTH_TOKEN`;
  no `elixir-version`/`otp-version`; every `uses:` is a local path or `@<40 hex>`;
  no `continue-on-error`, no retry wrapper around `mix test`; `cancel-in-progress`
  bound to `pull_request`.
- `test/autonomous/ci_bake_guard_test.exs` — `docker-bake.hcl` sets UID/GID 1000,
  `WITH_WEB/DESKTOP/DOCKER=1`, never `WITH_ANDROID`, `EXTRA_APT_PACKAGES`,
  `WITH_AGENT_ROOT`, `PLAYWRIGHT_VERSION`, `DOCKER_VERSION`; targets match
  Dockerfile stages.
- `test/autonomous/ci_registry_py_test.exs` — `registry.py version|tags|retention`
  tables (pure modes, JSON in/out), like `volumes_py_test.exs`.
- `test/autonomous/container_published_cli_test.exs` — real wrapper against
  `StubDocker`: exit codes 2/79/80/81/82, no `compose up`/`volume create` before a
  refusal, overlays added only with `--published`, byte-identical argv without
  it, `identity_image` fallback for `stop/port/viewer/remote`.
- `test/autonomous/image_runtime_check_cli_test.exs` — runtime-check script against
  `StubDocker`: `--network none` on the instance, one result line per step.
