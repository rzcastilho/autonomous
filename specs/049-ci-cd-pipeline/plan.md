# Implementation Plan: CI/CD Pipeline — Checks, Build, and Image Releases

**Branch**: `049-ci-cd-pipeline` | **Date**: 2026-11-09 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/049-ci-cd-pipeline/spec.md`

## Summary

Add GitHub Actions automation. One workflow (`ci.yml`) runs four gates as separate
required checks on every pull request and every push to `main` or a `vX.Y.Z` tag:
`compile` (warnings as errors), `format`, `test` (hermetic default suite) — all on
the toolchain from `mise.toml` via `mise-action` — and `images`, which builds the
dev, release and engine images from one `docker-bake.hcl` (UID/GID 1000, web +
desktop + engine client) with a BuildKit layer cache and runs a headless runtime
check (`--network none`: entrypoint ready, three browsers, virtual display, viewer
port) on dev and release. A `publish` job, only on pushes and only after all four
gates pass, rebuilds release + engine from cache with OCI metadata, re-runs the
runtime check on the exact image it will push, and pushes to GHCR: `edge` +
`sha-<12>` from `main`, `X.Y.Z` + `sha-<12>` + `latest` from a tag whose version
matches `mix.exs`. Immutable tags are never overwritten; moving tags move only
after all immutable pushes succeed. A scheduled `retention.yml` prunes
commit-tag-only images older than 30 days. The operator wrapper gains
`release --published <ref>` (pull, refuse early with exits 79–82, UID/GID 1000
only) and an identity-image fallback so `stop`/`port`/`viewer`/`remote` work
without local images. Research: [research.md](research.md).

## Technical Context

**Language/Version**: GitHub Actions YAML; POSIX `sh` (wrapper, runtime check, publish script); Python 3.11+ stdlib (`scripts/ci/registry.py`, as `scripts/volumes.py`); HCL (`docker-bake.hcl`); Elixir 1.20.2 / OTP 28.5.0.6 via mise for the gates and the guard tests

**Primary Dependencies**: GitHub-hosted `ubuntu` x86_64 runners; actions `actions/checkout`, `actions/cache`, `jdx/mise-action`, `docker/setup-buildx-action`, `docker/login-action` (all pinned by commit SHA); Docker Buildx bake; GHCR. No new Hex dependency, no Elixir runtime change

**Storage**: N/A — no Mnesia change (schema v9). Registry holds images; host file `~/.autonomous/published-release` holds the last published reference

**Testing**: ExUnit default suite (text guards for workflows/bake, `registry.py` tables, wrapper and runtime-check scripts against `StubDocker`); real verification in CI runs and `quickstart.md`

**Target Platform**: GitHub Actions Linux x86_64; operators on Linux Docker Engine / Docker Desktop with host UID/GID 1000:1000 for published images

**Project Type**: OTP application + container tooling + CI configuration (single project)

**Performance Goals**: warm-cache PR run (all four gates incl. images + runtime check) < 15 min (SC-003); decide-to-pullable release < 30 min (SC-005)

**Constraints**: one version pin (`mise.toml`, Dockerfile defaults); zero model spend and no model credential in CI; no registry write or secret on PRs or forks; immutable `X.Y.Z`/`sha-…`; runtime check reaches no network; wrapper byte-identical without `--published`

**Scale/Scope**: 2 workflows, 1 composite action, 1 bake file, 3 scripts (`registry.py`, `image-runtime-check.sh`, `publish-images.sh`), 2 compose overlays, wrapper edits, 5 test files, docs (runbook, container, QUICKSTART, README, CLAUDE.md)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment |
|---|---|
| I. Pure core, isolated contracts | PASS — no `lib/` change. Decision logic of the new scripts (tag plan, retention classification) is pure and tested by table; registry/API I/O sits in thin wrappers. |
| II. Fail loud at boundaries | PASS — version mismatch, existing version tag, lookup error and push error fail the release with a per-tag report; wrapper refuses before creating anything with distinct exit codes naming the reference and cause; retention stops at the first failed delete; unreachable Git deps fail naming the dep. No silent fallback except FR-010's clean rebuild after an unusable cache, which is itself logged. |
| III. Container-bounded execution | PASS — no session behaviour change. Runtime check runs unprivileged, `--network none`, no engine, no host socket, no credential. Published release/engine images are the same Dockerfile stages; the engine stays rootless and is the only privileged container. No credential baked into a layer. |
| IV. Cost transparency; drain, don't kill | PASS — CI never runs a session; `integration`/`census` excluded; spend zero. |
| V. Human-in-the-loop | N/A. |
| VI. Idiomatic Elixir/OTP | N/A for runtime; new tests follow existing `StubDocker`/`volumes_py_test` patterns. |
| VII. Operator surfaces tell the truth | PASS — wrapper messages use the real flags, references, ids and commands; release summary reports what was and was not published. No console change. |
| Tech stack | PASS — no runtime dependency, DB or frontend build. Python stdlib script follows the `volumes.py` precedent. CI services are tooling, not runtime. |
| Quality & Test Discipline | PASS — CI enforces exactly this section: mise toolchain, warnings as errors, hermetic default suite, opt-in suites excluded. |

No constitution amendment (spec Assumptions). Post-design re-check (after Phase
1): unchanged — all PASS.

## Project Structure

### Documentation (this feature)

```text
specs/049-ci-cd-pipeline/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── workflows.md
│   ├── runtime-check.md
│   └── wrapper-published.md
├── checklists/requirements.md
└── tasks.md             # /speckit-tasks (not created here)
```

### Source Code (repository root)

```text
.github/workflows/ci.yml                 # NEW: compile, format, test, images, publish
.github/workflows/retention.yml          # NEW: daily prune of sha-only images > 30 days
.github/actions/mix-setup/action.yml     # NEW: mise-action + deps/_build cache + clean fallback
docker-bake.hcl                          # NEW: dev/release/engine targets, published args + OCI labels
scripts/ci/registry.py                   # NEW: version | tags | retention (pure modes + API mode)
scripts/ci/image-runtime-check.sh        # NEW: prepare/start/entrypoint/browsers/display/viewer/stop
scripts/ci/publish-images.sh             # NEW: wave 1 immutable, wave 2 moving, summary table
scripts/autonomous                       # --published on release; exits 79–82; identity_image fallback
compose.published.yaml                   # NEW overlay: release image from registry
compose.published-engine.yaml            # NEW overlay: engine image from registry (--docker only)
docs/runbook.md, docs/container.md, QUICKSTART.md, README.md, CLAUDE.md   # FR-021

test/autonomous/ci_workflow_guard_test.exs          # NEW
test/autonomous/ci_bake_guard_test.exs              # NEW
test/autonomous/ci_registry_py_test.exs             # NEW
test/autonomous/container_published_cli_test.exs    # NEW (StubDocker + stub `id`)
test/autonomous/image_runtime_check_cli_test.exs    # NEW (StubDocker)
```

**Structure Decision**: Single project. CI lives in `.github/`; CI-only scripts in
`scripts/ci/` (not copied into any image — the Dockerfile copies named files only);
operator changes follow the existing overlay pattern (`compose.engine.yaml`,
`compose.ssh-agent.yaml`) and wrapper exit-code convention.

## Implementation Notes

- `.dockerignore` already excludes `specs/` and `docs/`; `.github/` and
  `scripts/ci/` are harmless in the build context (no `COPY` names them). Add them
  to `.dockerignore` anyway to keep the context small.
- Wrapper host-identity check must be testable on a developer machine whose UID is
  not 1000: tests put a stub `id` first on `PATH` (same seam as stub `docker`).
- `container-smoke.sh`: release-shaped subcommands accept an optional published
  reference (passed through as `--published`) so SC-008 can be shown with the
  existing checks; default behaviour unchanged.
- Third-party action SHAs are resolved when writing the workflows (`gh api
  repos/<owner>/<repo>/git/ref/tags/<tag>`), never invented.
- Release notes (GitHub release body or job summary) state the published variants
  (`web,desktop,docker`) and the local-only ones (Android, `--apt`,
  `--agent-root`, UID/GID ≠ 1000) and report image sizes (Edge Cases, FR-020).
- Manual, documented one-time settings: required checks on `main`; package
  visibility private; repository Admin role on both packages (retention delete).

## Complexity Tracking

No constitution violations.
