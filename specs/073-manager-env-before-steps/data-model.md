# Data Model: Manager environment in effect during its own steps

No store, run-record, console or declared-environment change (store schema stays **v14**). The only
"data" touched is build-time.

## Manager declaration (`[[image.manager]]`, unchanged schema)

| Field | Type | Scope before 073 | Scope from 073 |
|---|---|---|---|
| `name` | string | label prefix | unchanged |
| `install` | [string] | runs without own `env`/`path` | runs **with** own `env` and `path` |
| `files` | [string] | copied to `/opt/autonomous/target/<rel>` | unchanged |
| `run` | [string] | runs without own `env`/`path` | runs **with** own `env` and `path` |
| `path` | [string] | prepended after own `run` | prepended **before** own `install` |
| `env` | {string: string} | set after own `run` | set **before** own `install` |

Validation (`target_file.py check`): unchanged — reserved names (`PATH`, `HOME`, …), capability
variable clashes (055), volume/manager overlap (058) are refused exactly as today.

## Plan inputs (hash → tag)

| Input | Change |
|---|---|
| `generator` (`G`) | `1` → `2` |
| base image ID, normalized `[image]`, manager file digests, capabilities | unchanged |

Effect: every target's tag changes once; the "what changed" categories read `image recipe`.

## Step table (`steps.json`)

Same labelled entries and BuildKit ordinals for any file; legacy ordinals shift for steps after a
moved `ENV` (computed, not stored anywhere persistent).

## Invariants (tested)

- I1: final image `ENV` set (names, values) and `PATH` equal pre-073 for the same file (FR-004).
- I2: a manager with neither `env` nor `path` emits no `ENV` and its steps keep the pre-073 sequence
  (FR-005).
- I3: for each manager, its `ENV` lines precede its first `install` `RUN` (or first `COPY`/`WORKDIR`
  when it has no `install`) and follow the previous manager's last `run` (FR-001, FR-002).
