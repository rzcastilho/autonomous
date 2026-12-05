# Implementation Plan: Declared environment in the console

**Branch**: `054-declared-environment-in-console` (stacked on `053-target-image-build`) | **Date**: 2026-11-22 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/054-declared-environment-in-console/spec.md`

## Summary

The Configuration page gains a read-only "declared environment" group: the target
image tag printed at start, the declared system packages, each manager (name,
files, exported path directories, exported variables) and the setup step count.
An operator answers "is Go in this image, and from which file?" without opening
build output.

Approach: `scripts/target_image.py ensure` already loads `.autonomous.toml` and
computes the tag. It gains one option, `--declared-out <file>`, and writes the
declared environment (JSON, `version: 1`) from that same `Plan`, on both the reuse
and the build path, before it prints the tag. The wrapper's `target_image_ensure`
reads the file into `AUTONOMOUS_DECLARED_ENV` and exports it, and
`compose.target-image.yaml` passes the variable through by name to the `dev`,
`console` and `release` services. In the VM, `config/runtime.exs` captures the
value into app env and deletes it from the OS environment at boot, exactly like
the 048 publishing variables, so no session inherits it and the value is fixed
for the life of the VM. A pure decoder, `Autonomous.DeclaredEnvironment`, and a
pure view module, `Autonomous.Web.DeclaredEnvironmentView`, follow the
`AppliedVolumes`/`VolumesView` pattern. `ConfigLive` renders the group once per
mount; manager `env` values pass through `CredentialMask` first. Absent,
malformed or unknown-version data renders "unavailable" with a reason. No store
change (schema v10), no new dependency, no constitution amendment.

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 (decoder, view, `ConfigLive`, `runtime.exs`), Python ≥ 3.11 stdlib (`target_image.py`), POSIX `sh` (wrapper)

**Primary Dependencies**: none new. `Jason` (already in tree) decodes the JSON; Phoenix LiveView renders the group

**Storage**: none in Mnesia (schema stays v10). One host file per segment, `$HOME/.autonomous/target-images/<segment>/declared.json` (0600, atomic), next to `build.log`

**Testing**: ExUnit through `mise exec -- mix test`. Decoder and view: pure unit tests. Page: `Phoenix.LiveViewTest` (pattern of `config_live_volumes_test.exs`). Boot capture: pattern of `publish_env_capture_test.exs`. Python: `target_image_py_test` (`--declared-out` on reuse and build). Wrapper: `Autonomous.StubDocker` records the exported variable on compose calls. Real engine by hand: `scripts/container-smoke.sh target-image`

**Target Platform**: Linux host, Docker Engine + Compose v2; the release and dev containers

**Project Type**: Elixir/OTP control plane with a LiveView console and a host-side CLI wrapper

**Performance Goals**: no measurable start cost (one small file write and read). Page mount adds one JSON decode of a few KB

**Constraints**: no session launch env or inherited env change (FR-007, SC-006). No crash on absent or bad data (FR-009). No new design literal (FR-017). No TOML parser in Elixir, no read of `.autonomous.toml` in the VM (FR-001)

**Scale/Scope**: typically 0–30 packages, 1–5 managers, 0–20 setup steps; the JSON is a few KB, far below the 128 KiB per-variable exec limit

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|---|---|---|
| I. Pure Core, Isolated Contracts | Pass | `DeclaredEnvironment.parse/1` and `DeclaredEnvironmentView.state/2` are pure. The only reads are at the edge: `DeclaredEnvironment.current/0` (one app-env read) and `CredentialMask.pairs/0` in `ConfigLive`. |
| II. Fail Loud at Boundaries | Pass | The producer (`target_image.py`) writes only data it derived from a validated file. On the consumer side the group is an observability display, not an input carried inward: bad data is shown as "unavailable" with a named reason, never hidden, never partially rendered, never used by any decision. The start itself still fails loud on a bad file (052/053, unchanged). |
| III. Container-Bounded Execution | Pass | The VM reads no target file; the wrapper reuses the parse that 053 already does on the host. The variable is deleted from the VM's OS env at boot, so no session receives it (launch env unchanged). No file is written into the target. |
| IV. Cost Transparency; Drain, Don't Kill | N/A | No run, cost or drain path touched. |
| V. Human-in-the-Loop Escalation | N/A | No gate touched. |
| VI. Idiomatic Elixir/OTP | Pass | Tagged tuples, `with`, multi-clause view functions, `@spec` on public functions. No process added. |
| VII. Operator Surfaces Tell the Truth | Pass | Real identifiers (`.autonomous.toml`, `AUTONOMOUS_DECLARED_ENV`, the tag, file names) in mono; the "unavailable" state is a status report naming why. The group says it shows the configuration at start (the receipt: the tag printed at start). Existing tokens and classes only; design contract guard passes with no new exception. |
| Technology Stack / Persistence | Pass | No dependency, no store change, no JS. |

No violation; Complexity Tracking stays empty.

**Post-design re-check (after Phase 1)**: unchanged — Pass on every row. The design
adds two pure modules, one `runtime.exs` capture, one producer option, one overlay
passthrough line per service and one LiveView group; none crosses a principle.

## Project Structure

### Documentation (this feature)

```text
specs/054-declared-environment-in-console/
├── plan.md              # This file
├── research.md          # Phase 0
├── data-model.md        # Phase 1
├── quickstart.md        # Phase 1
├── contracts/
│   ├── declared-environment.md   # JSON v1, variable, boot capture, decoder
│   ├── wrapper-cli.md            # target_image.py --declared-out, overlay passthrough
│   └── configuration-group.md    # the Configuration page group (markup contract)
└── tasks.md             # Phase 2 (/speckit-tasks, not created here)
```

### Source Code (repository root)

```text
scripts/
├── target_image.py                  # ensure: --declared-out <file> (write from Plan, reuse + build)
└── autonomous                       # target_image_ensure: pass --declared-out, export AUTONOMOUS_DECLARED_ENV
compose.target-image.yaml            # AUTONOMOUS_DECLARED_ENV passthrough on dev/console/release
config/runtime.exs                   # capture into :declared_environment, System.delete_env (outside :test gate)

lib/autonomous/
├── declared_environment.ex          # NEW pure decoder: parse/1, current/0, structs
└── web/
    ├── declared_environment_view.ex # NEW pure view state: state/2, labels
    └── live/config_live.ex          # mount assign + declared_environment_group/1

test/autonomous/
├── declared_environment_test.exs              # NEW decoder (every unavailable case, ignore unknown keys)
├── web/declared_environment_view_test.exs     # NEW view (order, masking, empty notes)
├── web/config_live_declared_env_test.exs      # NEW page (rows, unavailable, other groups unchanged)
├── publish_env_capture_test.exs               # extend: AUTONOMOUS_DECLARED_ENV captured + deleted
├── session_env_inheritance_test.exs           # extend: never in a launch env
├── target_image_py_test.exs                   # extend: --declared-out on reuse and build, no commands
└── container_target_image_cli_test.exs        # extend: variable exported; other commands do not
test/support/stub_docker.ex                    # record AUTONOMOUS_DECLARED_ENV on compose calls

scripts/container-smoke.sh           # target-image section: variable visible to the VM, not to a session
docs/container.md, docs/runbook.md, CLAUDE.md   # one paragraph each
```

**Structure Decision**: Existing single-project layout. The Elixir side mirrors
feature 041 (`AppliedVolumes` + `Web.VolumesView` + one `ConfigLive` group); the
host side extends feature 053's single entry point (`target_image.py ensure`) and
its overlay rather than adding a script or an overlay file.

## Complexity Tracking

No constitution violation to justify.
