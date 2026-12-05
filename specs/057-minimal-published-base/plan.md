# Implementation Plan: Minimal published base

**Branch**: `057-minimal-published-base` (stacked on `056-fixture-target-image-in-ci`) | **Date**: 2026-11-23 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/057-minimal-published-base/spec.md`

## Summary

The published release image is one fixed flavor with browsers, a display stack and a container
client, so every pull pays for needs of single targets. This slice removes `WITH_WEB`,
`WITH_DESKTOP`, `WITH_DOCKER` and the `dev.autonomous.variants` label from `docker-bake.hcl`.
The Dockerfile defaults then build a minimal base with no Dockerfile change. The runtime check
stops passing `AUTONOMOUS_DISPLAY_VIEWER=1` to non-fixture kinds, because the entrypoint refuses
it without `Xvfb` (research R2). It also gains a `minimal` step that proves absence (browsers,
container client, display, Android, `sudo`, `mise`, capability variables) and presence (git, gh,
claude, node, python3, ssh, pinned host keys, default package record) on `release` and
`release-any`. CI runs `browsers`/`display`/`viewer` only on the spec 056 fixture. CI also drops
the variants summary step; sizes come from the existing `### Published images` table. Docs tell
targets to declare `web`, `desktop` or `docker` under `[image.capabilities]`. Nothing under
`lib/` changes.

## Technical Context

**Language/Version**: HCL (bake), POSIX `sh` (runtime check), GitHub Actions YAML; Elixir
1.20.2-otp-28 for guard tests only.

**Primary Dependencies**: Docker + buildx on the `ubuntu-latest` runner; existing `Dockerfile`
stages (unchanged); spec 056 fixture (`test/fixtures/ci_target/`).

**Storage**: N/A. No Mnesia/store change (schema stays v10).

**Testing**: ExUnit default suite: `ci_bake_guard_test`, `ci_workflow_guard_test`,
`image_runtime_check_cli_test` (all edited, `StubDocker` seam). Real-image proof via the `images`
job and quickstart §2–4.

**Target Platform**: GitHub Actions `images` and `publish` jobs; GHCR.

**Project Type**: CI pipeline + container build definition + shell tooling.

**Performance Goals**: Release image smaller than the previous flavor (SC-003, read from the
publish table). `images` stays within `timeout-minutes: 60`. The fixture build now installs all
three recipes on a bare base (research R10); the PR records the measured duration.

**Constraints**: FR-013: `Dockerfile`, local build flags, `compose.yaml` and
`scripts/autonomous` stay unchanged. Runtime checks stay `--network none`, no credentials. Only
GitHub-owned SHA-pinned actions.

**Scale/Scope**: 1 bake edit, 1 workflow edit (−10 steps, +3), 1 script edit (start env, +1
subcommand), 3 test files, 2 docs + `CLAUDE.md`.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment |
|---|---|
| I Pure Core, Isolated Contracts | No `lib/` change. Pass. |
| II Fail Loud at Boundaries | The `minimal` step prints every failing group with what it found. A target that needs a capability and declares none gets no silent install; `--viewer` without `desktop` and `--docker` without a client still refuse loudly (exits 2 and 5, unchanged). Pass. |
| III Container-Bounded Execution | Capabilities now reach a published start only through orchestrator-owned recipes switched on in `.autonomous.toml`, which is exactly limit (6). No new mount, device, privilege or socket. The engine sidecar is unchanged. The base gets no `sudo`. Pass. |
| IV Cost Transparency; Drain, Don't Kill | N/A (no sessions). |
| V Human-in-the-Loop | N/A. |
| VI Idiomatic Elixir/OTP | Guard tests only; pure file reads plus `StubDocker`; `mix format`. Pass. |
| VII Operator Surfaces | No console change. The CI summary drops a static text block, and the size table stays. CI lines keep the `ok|FAIL <step> <kind> (<uid>:<gid>)` shape. Pass. |
| Quality & Test Discipline | Default suite stays hermetic: no Docker, no network. Pass. |
| Development Workflow / Governance | No amendment. CI rules unchanged (`GITHUB_TOKEN` only, `packages: write` only in `publish`, no `pull_request_target`). Pass. |

**Post-design re-check**: still pass. R2 removes an environment variable from CI containers
only. R3 adds one read-only `docker exec` and `docker inspect`. R8 records a misleading exit-5
hint for `--published --docker` without `docker = true`. It is a wording gap in an existing
loud refusal, not a violation. It is left to a follow-up per FR-013.

## Project Structure

### Documentation (this feature)

```text
specs/057-minimal-published-base/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── build-definition.md    # bake args/labels after the slice + guarded invariants
│   ├── runtime-check.md       # start env change + new `minimal` step
│   └── workflow.md            # images/publish step deltas + guarded invariants
├── checklists/requirements.md
└── tasks.md                   # /speckit-tasks
```

### Source Code (repository root)

```text
docker-bake.hcl                     # EDIT: args = UID, GID only; drop variants label; header comment
scripts/ci/image-runtime-check.sh   # EDIT: viewer env only for fixture; `minimal release|release-any`
.github/workflows/ci.yml            # EDIT: images: drop browsers/display/viewer on dev, release,
                                    #       release-any; add minimal release|release-any.
                                    #       publish: drop browsers/display/viewer, add minimal
                                    #       release, delete the variants summary step

test/autonomous/
├── ci_bake_guard_test.exs          # EDIT: args exactly UID/GID; no WITH_* and no variants label;
│                                   #       "published flavor builds web in" test inverted
├── ci_workflow_guard_test.exs      # EDIT: browsers/display/viewer fixture-only; minimal on
│                                   #       release/release-any (images) and release (publish);
│                                   #       no variants step / text
└── image_runtime_check_cli_test.exs # EDIT: viewer env only for fixture; minimal ok/FAIL/usage

docs/container.md, docs/runbook.md  # EDIT: minimal base + migration; summary wording
CLAUDE.md                           # EDIT: one feature-057 paragraph
```

Untouched on purpose (FR-013): `Dockerfile`, `compose*.yaml`, `scripts/autonomous`,
`scripts/container-entrypoint.sh`, `scripts/target_image.py`, `scripts/target_file.py`,
`scripts/capabilities*`, `scripts/ci/publish-images.sh` (its table already reports sizes),
`scripts/ci/registry.py`, `scripts/container-smoke.sh`, `test/fixtures/ci_target/`, everything
under `lib/`.

**Structure Decision**: The base content is decided by the bake file alone (research R1). Every
CI behaviour goes through the existing runtime-check script, so line shape, identity shim and
always-run cleanup stay shared (R3, R4).

## Complexity Tracking

No constitution violations to justify.
