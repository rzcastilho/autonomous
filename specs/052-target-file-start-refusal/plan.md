# Implementation Plan: Target file and start refusal

**Branch**: `052-target-file-start-refusal` | **Date**: 2026-11-20 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/052-target-file-start-refusal/spec.md`

## Summary

Every `shell`, `console` and `release` start reads `.autonomous.toml` from the
`--target` checkout's working tree and validates it on the host before anything
is created. A missing file exits `83` and names `scripts/autonomous init`. An
invalid file lists every violation, each with its key, and exits `2`. A valid
file that differs from its committed version (or a declared manager file that
does) prints one warning per file and the start proceeds. A valid file has no
other effect in this slice.

Approach: one new stdlib Python script, `scripts/target_file.py` (subcommand
`check`), beside `scripts/volumes.py`, reusing its reserved-variable and path
rules by loading it as a sibling module. `scripts/autonomous` gets one function,
`target_file_check`, called right after `resolve_target` in `shell` and
`console|release`. The published root-identity check (80) moves ahead of it; the
pull and the label check stay after it. The Elixir application is not changed.
Constitution 8.0.0 → 9.0.0 (Principle III), with `CLAUDE.md` and the three docs
updated in the same change. Existing wrapper CLI tests and the smoke targets
gain a minimal `version = 1` file so they keep passing.

## Technical Context

**Language/Version**: POSIX `sh` (wrapper), Python ≥ 3.11 stdlib (`tomllib`), Elixir 1.20.2-otp-28 (tests only)

**Primary Dependencies**: none new. Host `git` (already required for exit 4), host `python3` (already required by the wrapper)

**Storage**: N/A. The file is read only; nothing is written

**Testing**: ExUnit, run through `mise exec -- mix test`. Python script tests via `System.cmd("python3", ["-I", ...])` (pattern of `volumes_py_test.exs`); wrapper tests via `Autonomous.StubDocker` (pattern of `container_volumes_cli_test.exs`)

**Target Platform**: Linux host running Docker Engine + Compose v2

**Project Type**: CLI wrapper + host-side validator inside an Elixir/OTP project

**Performance Goals**: validation adds well under one second to a start (one TOML parse, at most a handful of `git diff` calls)

**Constraints**: no image, container, network, volume or store record before validation passes (FR-014/FR-020); stdlib only (FR-021); no Elixir change; default test suite stays hermetic

**Scale/Scope**: one file per target, version 1 schema, one `[image]` table

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|---|---|---|
| I. Pure Core, Isolated Contracts | Pass | No Elixir change. The validator is host-side, outside the pure core. |
| II. Fail Loud at Boundaries | Pass | The file is validated at the edge, before any side effect; all violations listed; missing file refused with its own code. |
| III. Container-Bounded Execution | **Violation, resolved by amendment** | 8.0.0 says the orchestrator "MUST NOT depend on" a configuration file in a target. This feature makes a start depend on `.autonomous.toml`. FR-022 amends III to 9.0.0 in the same change (see Complexity Tracking). The file is read from the operator checkout only, never from a feature worktree, so a session cannot change its own environment. |
| IV. Cost Transparency | Pass | Not touched. |
| V. Human-in-the-Loop | Pass | Not touched. |
| VI. Idiomatic Elixir/OTP | Pass | No Elixir code. |
| VII. Operator Surfaces | Pass | No console change in this slice. |
| Technology Stack | Pass | No new runtime dependency; Python stdlib is already a wrapper requirement (feature 041). |
| Quality & Test Discipline | Pass | New tests are hermetic (temp repos, stub `docker`). |
| Development Workflow | Pass | The orchestrator still adds no file to a worktree. |

**Post-design re-check**: unchanged. The design adds no Elixir module, no store
change, no docker call before validation, and reads only the operator checkout.

## Project Structure

### Documentation (this feature)

```text
specs/052-target-file-start-refusal/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── target-file-format.md   # schema v1 + violation output
│   └── wrapper-cli.md          # start sequence, exit codes, warnings
└── tasks.md                    # /speckit-tasks (not created here)
```

### Source Code (repository root)

```text
scripts/
├── autonomous                  # + target_file_check; published root check split out; exit 83 in header
├── target_file.py              # NEW: `check --repo <path>`; stdlib; loads volumes.py as sibling
├── volumes.py                  # unchanged (reused: reserved_reason, VAR_RE, path_problem, check_python)
└── container-smoke.sh          # make_target commits a minimal .autonomous.toml

test/support/
├── target_file_case.ex         # NEW: temp git repo + run_target_file/2 helper
└── stub_docker.ex              # unchanged

test/autonomous/
├── target_file_py_test.exs           # NEW: schema rules, all-violations, warnings
├── container_target_file_cli_test.exs # NEW: 83/2 refusal, zero docker side effects, check order, non-requiring commands
├── target_file_apt_grammar_test.exs  # NEW: guard — apt regex identical in wrapper and target_file.py
├── container_volumes_cli_test.exs    # + minimal target file in setup
├── container_engine_cli_test.exs     # + minimal target file in setup
├── container_published_cli_test.exs  # + minimal target file in setup; 80/83 ordering cases
└── container_remote_cli_test.exs     # checked: needs no change (remote/rpc never require the file)

.specify/memory/constitution.md  # 9.0.0, Principle III, Sync Impact Report
CLAUDE.md, docs/container.md, docs/runbook.md, docs/enforcement.md
```

**Structure Decision**: host-side shell + Python, mirroring feature 041
(`volumes.py` + wrapper functions). No `lib/` change.

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Principle III (8.0.0): orchestrator depends on a configuration file in the target | The target's environment must be declared once, tracked with the target, and reviewed like code (macro spec). This slice is the gate the later image slices build on. | Keep the host-only `volumes.toml` pattern: not tracked, not reviewable, per operator. Keep build flags (`--apt`): per operator, lost between hosts. Make the file optional: leaves two ways to describe a target and no gate. Amending III to 9.0.0 (FR-022) removes the violation instead of carrying it. |
