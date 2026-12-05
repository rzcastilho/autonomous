# Implementation Plan: Published Images for Any Host Identity

**Branch**: `050-published-runtime-uid` | **Date**: 2026-11-09 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/050-published-runtime-uid/spec.md`

## Summary

One published release image (and engine image) must run under any non-root host
UID/GID chosen at start, so operators never build locally. The wrapper already
passes the host identity (`AUTONOMOUS_UID`/`GID` → compose `user:`); what breaks
today is the image: no account entry for the UID, a home and a release temp
directory only UID 1000 can write, and an engine sidecar whose rootless account
is baked at 1000.

Approach (research.md):

- **Agent container stays non-root.** The entrypoint's new first step answers
  account lookups for an unknown UID with `nss_wrapper` (per-instance `passwd` /
  `group` under `/tmp`, `LD_PRELOAD`; ignored by setuid binaries, so no privilege
  path). `/home/autonomous` becomes `1777`, `/app/tmp` is pre-created `1777`.
  No-op whenever the UID has an entry — every local build (R1–R3).
- **Engine sidecar** (published `--docker` only, spec Amendment 2026-11-09): a
  root prelude in the already-privileged sidecar registers the operator's UID/GID
  as `rootless` plus subordinate ranges, then `su-exec`s to it before the rootless
  daemon starts; wired only through `compose.published-engine.yaml` (R4, R5).
- **Wrapper**: drop the 1000:1000 refusal; refuse root (exit 80, before any docker
  call); read the new `dev.autonomous.identity=any` label; images without it keep
  spec 049 behaviour on 1000:1000 and are refused elsewhere (R6, R7).
- **CI**: the image check adds kind `release-any` (default `1003:1004`) running
  every release step plus new `identity` and `worktree` steps, boots overlapped
  to stay inside the +5% budget (R8, R11).

## Technical Context

**Language/Version**: POSIX `sh` / bash (wrapper, entrypoint, CI script), busybox
`sh` (engine prelude), Dockerfile (BuildKit), Compose v2 YAML, HCL (bake); Elixir
1.20.2-otp-28 only for the hermetic test suite. No `lib/` change.

**Primary Dependencies**: Debian `libnss-wrapper` (release/base image), Alpine
`su-exec` (engine image). Both distro packages, pinned by the base image tags.

**Storage**: N/A — no store change (schema stays v9). Generated files under the
container's `/tmp`.

**Testing**: ExUnit hermetic CLI/guard tests (`container_published_cli_test`,
`image_runtime_check_cli_test`, `ci_bake_guard_test`, `ci_workflow_guard_test`,
`container_engine_guard_test`) with `StubDocker`; CI `images` job runtime check;
manual quickstart for the engine sidecar (needs `--privileged`, which the CI check
forbids).

**Target Platform**: Linux Docker hosts with standard (non-remapped) bind-mount
identity; GHCR-published images; CI runner `ubuntu-latest`.

**Project Type**: CLI wrapper + container images + CI workflow (no runtime app
change).

**Performance Goals**: SC-008 — release image ≤ 3148 MiB, warm `images` job ≤ 10m04s.

**Constraints**: FR-012 byte-identical non-published argv/output; FR-016 no added
privilege in the agent container; CI check unprivileged, `--network none`, no
credentials, publishes nothing.

**Scale/Scope**: ~8 files changed (Dockerfile, entrypoint, wrapper, two scripts,
one overlay, bake, ci.yml) + 1 new script + 5 test files + docs.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment |
|---|---|
| I. Pure core, isolated contracts | PASS — no `lib/` change. Identity decisions are table-driven in the wrapper (data-model.md) and covered by hermetic tests. |
| II. Fail loud at boundaries | PASS — root host and pre-feature reference refused before any container/network/volume with messages naming identity, reference and remedy; entrypoint dies naming the UID:GID if account files cannot be produced; engine prelude refuses UID/GID 0 by name; CI lines name step, kind and identity. |
| III. Container-bounded execution | PASS — agent container still non-root, no capability, device or socket added (FR-016). The only root code runs in the engine sidecar, which III already allows to be privileged; its daemon still runs rootless as the operator's UID; no host engine socket. Publishing credentials untouched. |
| IV. Cost transparency; drain, don't kill | N/A — no session/run behaviour change. |
| V. Human-in-the-loop | N/A. |
| VI. Idiomatic Elixir/OTP | N/A for runtime; tests follow `StubDocker` patterns. |
| VII. Operator surfaces tell the truth | PASS — wrapper messages, usage header and exit table describe the new rule; docs say only Android, `--apt`, agent root stay local-only (FR-018). No console change. |
| Tech stack | PASS — two distro packages, no new runtime language or service. |
| Quality & Test Discipline | PASS — hermetic default suite; CI proves the property on every PR. |

No constitution amendment: no wording assumes a single image identity (R10).
Spec amended (engine root prelude) before design — see spec Amendment 2026-11-09.

**Post-design re-check (after Phase 1)**: unchanged — all PASS. The engine
prelude is confined to `compose.published-engine.yaml`; `container_engine_guard_test`
keeps asserting that only `engine` is privileged and gains a check that no agent
service gets `user: 0`.

## Project Structure

### Documentation (this feature)

```text
specs/050-published-runtime-uid/
├── plan.md              # This file
├── research.md          # Phase 0 (R1–R11)
├── data-model.md        # Phase 1
├── quickstart.md        # Phase 1
├── contracts/
│   ├── wrapper-published.md   # wrapper checks, exit 80, engine overlay
│   ├── image-identity.md      # image build/runtime behaviour, engine prelude
│   └── runtime-check.md       # CI kind release-any, identity/worktree steps
├── checklists/
└── tasks.md             # Phase 2 (/speckit-tasks)
```

### Source Code (repository root)

```text
Dockerfile                         # base: libnss-wrapper, home 1777; release: /app/tmp 1777;
                                   # engine: su-exec + engine-identity.sh
docker-bake.hcl                    # _published label dev.autonomous.identity=any
compose.published-engine.yaml      # engine: user 0:0, prelude entrypoint, identity env
scripts/
├── autonomous                     # published_preflight: root refusal, identity label rule,
│                                  # usage/exit header
├── container-entrypoint.sh        # account_identity step (first)
├── engine-identity.sh             # NEW: engine root prelude
├── container-smoke.sh             # published-identity smoke (manual)
└── ci/image-runtime-check.sh      # kind release-any; identity, worktree subcommands
.github/workflows/ci.yml           # release + release-any steps, overlapped boots
test/autonomous/
├── container_published_cli_test.exs   # contract table cases
├── image_runtime_check_cli_test.exs   # release-any guard
├── ci_bake_guard_test.exs             # identity label
├── ci_workflow_guard_test.exs         # both kinds in images job
└── container_engine_guard_test.exs    # no agent service runs as uid 0
docs/container.md, docs/runbook.md, CLAUDE.md
specs/049-ci-cd-pipeline/{spec.md,contracts/wrapper-published.md}   # superseded notes
```

**Structure Decision**: Existing layout; one new script
(`scripts/engine-identity.sh`) next to the other container scripts.

## Risks

- **SC-008 time budget** (~29 s). Mitigation: overlapped boots (R8). If still
  over, measure per step and report on the PR; the budget is a spec limit, so an
  overrun is raised, not waived.
- **`nss_wrapper` + `LD_PRELOAD` in browsers/ERTS**: chromium sandbox helpers are
  setuid-less in Playwright's headless shell; any loader warning shows up in the
  `browsers`/`identity` steps under `release-any`.
- **Upstream `dind-rootless` assumptions** (`XDG_RUNTIME_DIR`, home layout): the
  prelude sets them explicitly; verified by quickstart §3 only (CI cannot run a
  privileged sidecar).

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Root prelude in the engine sidecar (spec assumption excluded root-start) | setuid `newuidmap` needs an account entry for the daemon's UID and ignores preload | Writable `/etc/passwd`/`/etc/subuid` lets a session remap the sidecar's root; pre-baked UID range is not "any"; 1000-only engine narrows FR-007. Operator chose the prelude; recorded as spec Amendment 2026-11-09. |
