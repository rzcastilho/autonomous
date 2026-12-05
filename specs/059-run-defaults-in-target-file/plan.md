# Implementation Plan: Run defaults in the target file

**Branch**: `059-run-defaults-in-target-file` (stacked on `058-volumes-in-target-file`) | **Date**: 2026-11-24 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/059-run-defaults-in-target-file/spec.md`

## Summary

Add a `[run]` table to `.autonomous.toml` holding the target's run defaults: `plan_stack`,
`models.<phase>`, `analyze.*` (auto-remediation), `clarify.*` (interactive clarify) and `limits.*`.
`scripts/target_file.py check` validates it with the same rules as the run options, in the one
violation block, before anything exists. A new `target_file.py run-defaults` prints the validated table
as JSON v1; the wrapper hands it to the container as `AUTONOMOUS_RUN_DEFAULTS` (same path as the 054
declared environment). At boot, `RunDefaults.boot!/0` decodes it strictly (refusing to boot on any bad
key) and writes each value into the app env key its `Config` accessor already reads. The existing
resolution then gives the required order with no new branch: run option (`RunContext.capture`) →
recorded (`RunContext.merge`) → file (app env) → default; a live model edit still wins for the
container's life. Sources are labelled by a pure `SettingSource`, stored per run in a new
`speckit_run_settings.sources` attribute (schema v10 → v11), and shown on Configuration and Run
Detail. `AUTONOMOUS_PLAN_STACK` is refused at boot naming `run.plan_stack`. The image hash already
ignores `[run]`. A parity test holds the Python and Elixir rules equal.

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 (via `mise exec`); Python >= 3.11 stdlib (`tomllib`) for
`scripts/target_file.py`; POSIX sh (`scripts/autonomous`).

**Primary Dependencies**: Phoenix LiveView (console), Mnesia (store), Jason (decode). No new dependency.

**Storage**: Mnesia store schema **v10 → v11** — append `speckit_run_settings.sources`
([contracts/store-schema-v11.md](contracts/store-schema-v11.md)).

**Testing**: ExUnit. New: `run_defaults_test`, `run_defaults_parity_test` (drives `target_file.py`
and `RunDefaults.decode/1` from one case table), `setting_source_test`, `store/migration_v11_test`.
Extended: `target_file_py_test`, `run_context_test`, `live_config_test`, `report_test`,
`web/run_settings_view_test`, `web/config_live_test`, `container_target_file_cli_test`,
`container_target_image_cli_test` (tag unchanged on a `[run]`-only edit),
`session_env_inheritance_test` (`AUTONOMOUS_RUN_DEFAULTS` never reaches a session), facade
resume/continue tests (sources rewrite).

**Target Platform**: Linux container (`scripts/autonomous`); host for `mix test`.

**Project Type**: OTP application + CLI wrapper + host-side validator.

**Performance Goals**: N/A. One extra `python3` call per start; one JSON decode at boot.

**Constraints**: No `[run]` ⇒ docker argv and every setting byte-identical to 058 (FR-010, SC-006
except the new `sources` attribute); every violation in one block, nothing created (SC-004); the
orchestrator never reads TOML (FR-013); image tag independent of `[run]` (FR-009); no new run setting
(FR-011).

**Scale/Scope**: 2 new pure modules (`RunDefaults`, `SettingSource`), ~10 touched modules
(`Application`, `RunContext`/facade capture & resume, `LiveConfig`, `Store.{Schema,Records,
Migrations,Writer,Export}`, `Report`, `RunSettingsView`, `ConfigLive`), `config/runtime.exs`,
`target_file.py`, `scripts/autonomous`, `compose.target-image.yaml`, docs (runbook, container,
CLAUDE.md).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|-----------|--------|------|
| I. Pure core, isolated contracts | Pass | `RunDefaults.decode/1` and `SettingSource` are pure; the only side effect (`boot!/0` → app env) sits at the application edge. `Config` accessors unchanged; decisions still take values as arguments. |
| II. Fail loud at boundaries | Pass | Host validation refuses every bad value in one block before anything exists; boot decode is strict and refuses naming the key (no ignore, no clamp). `AUTONOMOUS_PLAN_STACK` joins the retired-variable refusals with the replacement named. |
| III. Container-bounded execution | Pass | Read from the operator's `--target` checkout only, by the wrapper (limit 1); nothing written into the target (limit 3); `[run]` names no device, privilege, mount or recipe (limit 6). No session gains a variable (`AUTONOMOUS_RUN_DEFAULTS` deleted from the OS env in `runtime.exs`, guarded). No amendment needed. |
| IV. Cost transparency; drain, don't kill | N/A | No cost or drain path touched; `limits` change only deadlines the existing code already reads. |
| V. Human-in-the-loop escalation | Pass | Auto-remediation and interactive clarify stay per-run and recorded: a file value is captured into the run record with source `file`, so a parked run keeps it. A Critical still needs an exhausted loop plus an explicit `proceed`; a file-declared `proceed` is explicit, recorded and shown with its source, never a default. Constitution 12.0.1 (PATCH) states this reading in Principle V. |
| VI. Idiomatic Elixir/OTP | Pass | Tagged tuples from `decode/1`; `boot!/0` raises only at the boundary; existing option validators reused, not copied. |
| VII. Operator surfaces tell the truth | Pass | Every listed setting shows its value and real source label (`run option`, `recorded`, `file`, `default`, `live edit`) with dotted config keys (`run.analyze.auto_remediation_threshold`); after continue, record-taken values say `recorded`. |

**Post-design re-check**: Pass. Design adds no privilege, mount, session variable or gate; store change
is an append-only transform; no `Pipeline`/`Release` change.

## Project Structure

### Documentation (this feature)

```text
specs/059-run-defaults-in-target-file/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── target-file-run.md
│   ├── run-defaults-json.md
│   ├── store-schema-v11.md
│   └── console-sources.md
├── checklists/
└── tasks.md             # /speckit-tasks
```

### Source Code (repository root)

```text
scripts/
├── target_file.py            # TOP_KEYS + "run"; validate_run(); new `run-defaults` subcommand (JSON v1)
└── autonomous                # target_file_check: call run-defaults, export AUTONOMOUS_RUN_DEFAULTS when non-empty
compose.target-image.yaml     # AUTONOMOUS_RUN_DEFAULTS name passthrough (dev, console, release)
config/runtime.exs            # capture/delete AUTONOMOUS_RUN_DEFAULTS (outside :test gate);
                              #   AUTONOMOUS_PLAN_STACK case → retired refusal

lib/autonomous/
├── run_defaults.ex           # NEW pure decode/keys/app_env + boot!/0, InvalidError
├── setting_source.ex         # NEW pure capture_sources/3, config_source/2
├── application.ex            # RunDefaults.boot!/0 before children
├── run_context.ex            # merge/2 also returns the record-taken keys
├── live_config.ex            # track :models_live_edited
├── report.ex                 # format_reason({:run_defaults_invalid, violations})
├── store/{schema,records,migrations,writer,export}.ex   # v11 sources; record_resume_sources/2
└── web/
    ├── run_settings_view.ex  # rows/2 with source
    └── live/{config_live,run_detail_live}.ex            # run defaults group + model chips; sources
lib/autonomous.ex             # capture sources at open_run; record_resume_sources on resume/continue/resume_run

test/autonomous/
├── run_defaults_test.exs, run_defaults_parity_test.exs, setting_source_test.exs   # NEW
├── store/migration_v11_test.exs                                                     # NEW
└── target_file_py_test, run_context_test, live_config_test, report_test,
    web/run_settings_view_test, web/config_live_test, container_target_file_cli_test,
    container_target_image_cli_test, session_env_inheritance_test (extended)

docs/runbook.md, docs/container.md, CLAUDE.md
```

**Structure Decision**: Existing layout. Two new pure modules under `lib/autonomous/`; the rest are
edits to the modules that already own each concern (validator, wrapper, boot config, store, console).

## Complexity Tracking

No constitution violation. One design choice worth naming:

| Choice | Why Needed | Simpler Alternative Rejected Because |
|--------|------------|-------------------------------------|
| Store v11 `sources` + rewrite of `sources` (only) on resume/continue | FR-014 and clarification 2: Run Detail shows the original source after the run ends, and `recorded` for record-taken values after a continue | Sources inside `settings` breaks the `RunSettingsView` allowlist and mixes value with metadata; never rewriting would never show `recorded`; rewriting values would change what a later continue keeps (out of scope) |
