# Contract: GitHub Actions workflows

Files: `.github/workflows/ci.yml`, `.github/workflows/retention.yml`,
`.github/actions/mix-setup/action.yml`, `docker-bake.hcl`.
Guarded by `ci_workflow_guard_test.exs` and `ci_bake_guard_test.exs`.

## `ci.yml`

```yaml
on:
  pull_request: { branches: [main] }
  push: { branches: [main], tags: ['v*.*.*'] }
permissions: { contents: read }
concurrency:
  group: ci-${{ github.event.pull_request.number || github.ref }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
```

| Job (status check name) | Runs on | Steps (each its own result) | Fails when |
|---|---|---|---|
| `compile` | all events | checkout · mix-setup · `mise exec -- mix compile --warnings-as-errors` | any warning or error |
| `format` | all events | checkout · mix-setup · `mise exec -- mix format --check-formatted` | any unformatted file (named in the log) |
| `test` | all events | checkout · mix-setup (`MIX_ENV=test`) · `mise exec -- mix test` | any failing test (ExUnit file:line) |
| `images` | all events | checkout · free disk · buildx setup · `bake ci --load` (gha cache) · runtime check `dev` (prepare, start, entrypoint, browsers, display, viewer, stop) · runtime check `release` (start, entrypoint, browsers, display, viewer, stop) | any build or runtime step fails |
| `publish` | `push` only; `needs: [compile, format, test, images]` | see below | see data-model Release |

Invariants:

- No Elixir/OTP version literal; toolchain from `mise.toml` via `jdx/mise-action`.
- `mix test` has no `--include`; no `continue-on-error`; no retry.
- No step references `ANTHROPIC_*`, `CLAUDE_CODE_OAUTH_TOKEN`, `GH_TOKEN`, an SSH
  agent, or a host login.
- Every `uses:` is a local path (`./.github/actions/...`) or pinned `@<40-hex>`
  with the release in a trailing comment.
- No `pull_request_target`.

### `publish` job

```yaml
if: github.event_name == 'push'
permissions: { contents: read, packages: write }
```

1. Compute `kind`, `commit_tag`, and for tags `version`; `registry.py version`
   must equal the tag's `X.Y.Z` (else fail, nothing built).
2. `docker/login-action` to `ghcr.io` with `GITHUB_TOKEN`.
3. `docker buildx bake -f docker-bake.hcl release engine --load` with
   `VERSION`, `REVISION`, `CREATED`, `SOURCE` set, `--provenance=false`, gha cache read.
4. Runtime check on the loaded release image (same script as `images`).
5. `scripts/ci/publish-images.sh <kind> <commit_tag> [<version>]`: wave 1 immutable
   tags for both images, then wave 2 moving tag; writes the result table to
   `$GITHUB_STEP_SUMMARY`; non-zero unless every row is `published` or `kept`.

## `.github/actions/mix-setup`

Inputs: `mix-env` (default `dev`). Steps: `jdx/mise-action` (install from
`mise.toml`, cache on); `actions/cache` for `deps` and `_build` with key
`mix-${{ runner.os }}-${{ hashFiles('mise.toml') }}-${{ hashFiles('mix.lock') }}-<mix-env>`
and no `restore-keys`; `mix deps.get && mix deps.compile`, and on failure after a
cache hit: `rm -rf deps _build` and run both once more. Second failure fails the
step.

## `docker-bake.hcl`

```hcl
variable "VERSION"  { default = "dev" }
variable "REVISION" { default = "" }
variable "CREATED"  { default = "" }
variable "SOURCE"   { default = "https://github.com/rzcastilho/autonomous" }

group "ci" { targets = ["dev", "release", "engine"] }

target "_published" {
  context    = "."
  dockerfile = "Dockerfile"
  args = { UID = "1000", GID = "1000", WITH_WEB = "1", WITH_DESKTOP = "1", WITH_DOCKER = "1" }
  labels = {
    "org.opencontainers.image.version"  = VERSION
    "org.opencontainers.image.revision" = REVISION
    "org.opencontainers.image.source"   = SOURCE
    "org.opencontainers.image.created"  = CREATED
    "dev.autonomous.uid"                = "1000"
    "dev.autonomous.gid"                = "1000"
    "dev.autonomous.variants"           = "web,desktop,docker"
  }
}
target "dev"     { inherits = ["_published"], target = "dev",     tags = ["autonomous-dev:ci"] }
target "release" { inherits = ["_published"], target = "release", tags = ["autonomous-release:ci"] }
target "engine"  { inherits = ["_published"], target = "engine",  tags = ["autonomous-engine:ci"] }
```

Never sets `WITH_ANDROID`, `EXTRA_APT_PACKAGES`, `WITH_AGENT_ROOT`,
`PLAYWRIGHT_VERSION`, `DOCKER_VERSION` (Dockerfile defaults are the single pin).

## `retention.yml`

```yaml
on:
  schedule: [{ cron: '17 3 * * *' }]
  workflow_dispatch: { inputs: { dry_run: { type: boolean, default: true } } }
permissions: { contents: read, packages: write }
concurrency: { group: retention, cancel-in-progress: false }
```

One job: `python3 scripts/ci/registry.py retention --user rzcastilho --package
autonomous-release --package autonomous-engine --max-age-days 30 [--apply]`
(`--apply` on schedule, and on dispatch when `dry_run` is false). Report to
`$GITHUB_STEP_SUMMARY`.

## `scripts/ci/registry.py` (stdlib, python ≥ 3.11)

| Subcommand | Input | Output | Exit |
|---|---|---|---|
| `version --mix mix.exs` | file | `X.Y.Z` | 1 if not exactly one `version: "X.Y.Z"` |
| `tags --kind edge\|version --sha <40hex> [--version X.Y.Z]` | args | JSON `{immutable: [...], moving: "edge"\|"latest"}` | 2 on bad args |
| `retention --versions-json <file> --now <iso> --max-age-days N` | JSON (API shape) | JSON `{delete: [...], keep: [{id, reason}]}` | 0 (pure) |
| `retention --org … --package … [--apply]` | REST API via `GITHUB_TOKEN` | report | 1 on first failed delete (stops) or API error |

Classification (pure): `delete` ⇔ `tags ≠ []` ∧ ∀t ∈ tags: `t ~ ^sha-[0-9a-f]{12}$`
∧ `age > max-age-days`. Reasons for keep: `protected` (any other tag),
`young`, `untagged`.

## Branch protection (manual, documented)

Required checks on `main`: `compile`, `format`, `test`, `images`. Applied once by a
maintainer (spec Assumptions).
