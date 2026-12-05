# Implementation Plan: Fixture target image in CI

**Branch**: `056-fixture-target-image-in-ci` (stacked on `055-capabilities-in-target-image`) | **Date**: 2026-11-23 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/056-fixture-target-image-in-ci/spec.md`

## Summary

CI builds no target image today, so a capability recipe or base change that breaks target
builds reaches an operator first. This slice commits one fixture target
(`test/fixtures/ci_target/`: `web`, `desktop`, `docker`, one offline manager, `jq`, one
setup step). The `images` job validates it with `target_file.py` before any build. After the
existing release checks, it builds the fixture on `autonomous-release:ci` through the
unchanged `target_image.py ensure`. It then runs the existing `browsers`/`display`/`viewer`
checks plus new `manager`, `package` and `docker` checks under `1003:1004`, and always
removes the fixture container, state and images. All of it is driven by a new `fixture` kind
in `scripts/ci/image-runtime-check.sh`. Nothing is pushed, `publish` is untouched, and
nothing under `lib/` changes.

## Technical Context

**Language/Version**: POSIX `sh` (runtime check), Python ≥ 3.11 stdlib (existing
`target_file.py`/`target_image.py`, unchanged), GitHub Actions YAML; Elixir 1.20.2-otp-28
for the guard tests only.

**Primary Dependencies**: Docker + buildx on the `ubuntu-latest` runner (`default` builder for
the fixture build, research R2); existing `docker-bake.hcl` `ci` group.

**Storage**: N/A. No Mnesia/store change (schema stays v10). Runner temp state only
(data-model.md).

**Testing**: ExUnit default suite: `ci_workflow_guard_test` (extended),
`image_runtime_check_cli_test` (extended, `StubDocker`), new `ci_fixture_guard_test`.
Real-image proof via the `images` job and quickstart §3–4.

**Target Platform**: GitHub Actions `images` job (Linux, `ubuntu-latest` runner).

**Project Type**: CI pipeline + shell tooling around an existing CLI.

**Performance Goals**: `images` stays within `timeout-minutes: 60` on a cold cache (SC-007).
The duration is measured and recorded in the PR.

**Constraints**: runtime checks run with `--network none`, no credentials, no sockets, no
published ports. The fixture build has default network (as the bake build). No push, no
registry reference. Only GitHub-owned, SHA-pinned actions. `target_image.py` argv is
unchanged.

**Scale/Scope**: 1 fixture dir (2 files), 1 workflow job edit (+11 steps), 1 shell script
edit (+1 kind, +4 subcommands), 3 test files, 3 docs touched.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment |
|---|---|
| I Pure Core, Isolated Contracts | No `lib/` change (FR-021). Pass. |
| II Fail Loud at Boundaries | An invalid fixture fails at the validation step with every violation. A build failure names the step and the 40-line tail. Each check prints `FAIL` with its cause. `stop` is the only step that never fails. Pass. |
| III Container-Bounded Execution | The fixture is not an operator target. The orchestrator never reads it (wrapper reads only `--target`), and no file is written into any target. Fixture commands run only inside the image build, as root, with no host path, credential or privilege: the generation path is unchanged. The `docker` capability adds no sidecar in CI. The check runs the client only, with no daemon and no socket. The repo root keeps no `.autonomous.toml`. Pass. |
| IV Cost Transparency; Drain, Don't Kill | N/A (no sessions). |
| V Human-in-the-Loop | N/A. |
| VI Idiomatic Elixir/OTP | Guard tests only. They are pure file reads plus the existing `StubDocker` seam, and `mix format` applies. Pass. |
| VII Operator Surfaces | No console change. CI lines keep the `ok|FAIL <step> <kind> (<uid>:<gid>)` shape. Pass. |
| Quality & Test Discipline | Default suite stays hermetic: no Docker, no network. Python is called only as in the existing `target_file_py_test`. Pass. |
| Development Workflow / Governance | No amendment needed. CI rules hold: GitHub-owned SHA-pinned actions, `GITHUB_TOKEN` only, `packages: write` only in `publish`/retention, no `pull_request_target`. Pass. |

**Post-design re-check**: still pass. R2 (`BUILDX_BUILDER=default` as step env) and R3 (new
`fixture` kind in the existing script) add no dependency, no action and no privilege. R9's
fallback (`actions/setup-python`) would be GitHub-owned and SHA-pinned if needed.

## Project Structure

### Documentation (this feature)

```text
specs/056-fixture-target-image-in-ci/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── runtime-check.md       # fixture kind + build/manager/package/docker subcommands
│   └── workflow-images.md     # new images-job steps and guarded invariants
└── tasks.md                   # /speckit-tasks
```

### Source Code (repository root)

```text
test/fixtures/ci_target/
├── .autonomous.toml               # NEW: the fixture target file (data-model.md)
└── bin/fixture-tool               # NEW: manager file, sh, 0755

scripts/ci/image-runtime-check.sh  # EDIT: kind fixture; build|manager|package|docker; start/stop fixture
.github/workflows/ci.yml           # EDIT: images job only (validation step + fixture block)

test/autonomous/
├── ci_fixture_guard_test.exs      # NEW: fixture validates (python3 -I target_file.py), caps,
│                                  #      manager/apt/setup shape, Playwright == Dockerfile ARG
├── ci_workflow_guard_test.exs     # EDIT: validation precedes builds; fixture steps named,
│                                  #       in images only; args match fixture; rules hold
└── image_runtime_check_cli_test.exs  # EDIT: fixture usage errors, build ok/FAIL, manager/
                                      #       package/docker ok/FAIL, stop with no state

docs/container.md, docs/runbook.md # EDIT: CI fixture section (what it proves, local repro)
CLAUDE.md                          # EDIT: one feature-056 paragraph
```

Untouched on purpose: `scripts/target_image.py`, `scripts/target_file.py`,
`scripts/capabilities*`, `scripts/autonomous`, `Dockerfile`, `docker-bake.hcl`,
`scripts/ci/publish-images.sh`, `scripts/ci/registry.py`, `.github/workflows/retention.yml`,
the `publish` job, everything under `lib/` (FR-017, FR-018, FR-021, FR-022).

**Structure Decision**: the fixture lives with the other hermetic inputs under
`test/fixtures/`. All CI behaviour goes through the existing runtime-check script as a new
kind, so line shape, identity shim, state and always-run cleanup are shared with the
existing kinds (research R1, R3).

## Complexity Tracking

No constitution violations to justify.
