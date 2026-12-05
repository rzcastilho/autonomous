# Implementation Plan: Volumes in the target file

**Branch**: `058-volumes-in-target-file` | **Date**: 2026-11-24 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/058-volumes-in-target-file/spec.md`

## Summary

Move the feature 041 volume declaration from the host-only
`${XDG_CONFIG_HOME:-~/.config}/autonomous/targets/<segment>/volumes.toml` into a top-level
`[[volume]]` table of the tracked `.autonomous.toml`. `scripts/target_file.py` becomes the one
reader: `check` validates volumes with the existing 041 rules plus two cross-table rules (one setter
per variable across managers and volumes; no manager `path` inside, equal to, or containing a volume
`path`), in one block, before anything exists. The volume CLI (`plan|show|select`) moves from
`volumes.py` into `target_file.py volumes …`; `volumes.py` becomes a library. The wrapper refuses a
start when the segment still has a host `volumes.toml` (exit 2, right after the identity lookup),
refuses `volumes --init` (exit 2), drops the location guard, and writes the applied overlay under the
state root. Volume names, labels, mounts, environment and the Configuration group are unchanged, so
existing volumes are reused and the target image tag is unaffected. Constitution amendment 12.0.0
(Principle III limit (7)).

## Technical Context

**Language/Version**: POSIX sh (`scripts/autonomous`); Python >= 3.11 stdlib (`tomllib`) for
`scripts/target_file.py` / `scripts/volumes.py`; Elixir 1.20.2-otp-28 (one console text change + tests).

**Primary Dependencies**: Docker + Compose (unchanged); no new dependency.

**Storage**: No store change (schema stays v10). Host file moves: overlay to
`$state_root/volumes/<segment>/applied.compose.json`.

**Testing**: ExUnit hermetic tests driving the Python scripts and the wrapper (`StubDocker`):
`target_file_py_test`, `volumes_py_test`, `container_volumes_cli_test`,
`container_target_file_cli_test`, `container_target_image_cli_test`, `config_live_volumes_test`;
`VolumesCase` support helper. By-hand smoke `scripts/container-smoke.sh volumes`.

**Target Platform**: Linux host running the container wrapper; Docker Desktop paths unchanged.

**Project Type**: CLI wrapper + host-side validators for an OTP application.

**Performance Goals**: N/A. One extra `python3` call per start (`volumes plan` now runs even with
no entries); no extra docker call.

**Constraints**: All violations in one block before any image/container/network/volume (SC-004);
no-volume start argv byte-identical to 057; volume names/labels byte-identical to 041 (FR-012);
target image tag independent of `[[volume]]` (FR-008).

**Scale/Scope**: ~4 scripts, ~6 test files, 1 LiveView text line, docs (container, runbook,
enforcement, README, CLAUDE.md), constitution.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|-----------|--------|------|
| I. Pure core, isolated contracts | Pass | No `lib/` logic change. Validation stays in host scripts; Elixir reads only `AUTONOMOUS_VOLUMES` (unchanged contract). |
| II. Fail loud at boundaries | Pass | Retired surface (host file, `volumes --init`) refused by name with the replacement in the message, never ignored at start. Every violation reported in one block. |
| III. Container-bounded execution | **Violation → amended** | Limit (6) says the file "MUST NOT name a device, a privilege, a mount, or recipe content". A `[[volume]]` names a container mount path. Resolved by amendment 12.0.0 (below), same pattern as 053/055. Limit (1) holds: read from operator checkout only (research R10). Limit (3) holds: nothing written into the target. |
| IV. Cost transparency; drain, don't kill | N/A | |
| V. Human-in-the-loop escalation | N/A | |
| VI. Idiomatic Elixir/OTP | Pass | Only a template string and tests change in Elixir. |
| VII. Operator surfaces tell the truth | Pass | Configuration group names `<target>/.autonomous.toml` as the declaration; the text "edits to volumes.toml…" becomes "edits to .autonomous.toml apply at the next start". |

### Amendment 11.0.0 → 12.0.0 (MAJOR)

Principle III, in the target-file bullet:

- (6) last sentence becomes: "Apart from (7), the file MUST NOT name a device, a privilege, a mount,
  or recipe content; …".
- New limit (7): "The file may declare named volumes (`[[volume]]`). The orchestrator creates each
  one as a Docker named volume labelled with the target segment, mounts it only into agent services
  (never the engine sidecar), at a validated container path that is not a protected path (the
  target repository, the state root, the orchestrator source and install, the agent configuration),
  and never as a host path or bind mount. A volume entry may set only non-reserved variables and
  `PATH` directories inside its own path."

Sync Impact Report prepended; CLAUDE.md, `docs/container.md`, `docs/runbook.md`,
`docs/enforcement.md` updated in the same change.

**Post-design re-check**: Pass with the amendment. Design adds no privilege, device, socket or host
mount; the engine sidecar is untouched; no session gains any variable it does not get today.

## Project Structure

### Documentation (this feature)

```text
specs/058-volumes-in-target-file/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── target-file-volumes.md
│   ├── target-file-py.md
│   └── wrapper-cli.md
├── checklists/
└── tasks.md             # /speckit-tasks
```

### Source Code (repository root)

```text
scripts/
├── target_file.py            # check: + [[volume]] + cross-table rules; new `volumes plan|show|select`
├── volumes.py                # library only: validate() index keys + ctx setters/manager_paths; CLI, parse, starter removed
├── autonomous                # step 6a host_volumes_refusal; volumes --init refused; volumes/reset-cache via target_file.py;
│                             #   volumes_declaration_path + guard removed; overlay under $state_root/volumes/<segment>/
└── container-smoke.sh        # `volumes` subcommand writes [[volume]] into the target file; host-file refusal check

lib/autonomous/web/live/config_live.ex   # declared-volumes note text (volumes.toml → .autonomous.toml)

test/support/volumes_case.ex             # write [[volume]] into the target file; host-file helper for refusal tests
test/autonomous/
├── target_file_py_test.exs              # volume rules, cross-table rules, one-block ordering
├── volumes_py_test.exs                  # library functions; `volumes plan|show|select` via target_file.py
├── container_volumes_cli_test.exs       # start, step 6a, --init, volumes/reset-cache/stop reading scope, overlay path
├── container_target_file_cli_test.exs   # volume violations exit 2 before any docker call
├── container_target_image_cli_test.exs  # tag unchanged on a [[volume]]-only edit
├── web/config_live_volumes_test.exs     # declaration path + note text
└── (container_*_cli_test with XDG fixtures: adjust only where they seeded volumes.toml)

docs/container.md, docs/runbook.md, docs/enforcement.md, README.md, CLAUDE.md
.specify/memory/constitution.md          # 12.0.0
```

**Structure Decision**: Existing layout. The change is confined to the host scripts, their tests,
one console string and docs; no new module, no store or Elixir contract change.

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Principle III (6): file names a mount | Volumes must live in the tracked file so every operator gets the same ones (spec US1, SC-001) | Keeping the host file is the problem the spec removes; a capability-style switch with orchestrator-owned paths cannot express per-target cache locations. Amendment (7) keeps the safety bounds (named, labelled, agent services only, protected paths refused). |
| Host-file check after the identity lookup (one ephemeral container, and the pull on `--published`) | The file is per segment and only the image derives the segment | Recomputing the segment outside Elixir duplicates a contract (031); refusing on any segment's file breaks the "other target ignored" edge case (research R4). |
