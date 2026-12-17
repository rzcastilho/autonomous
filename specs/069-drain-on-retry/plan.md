# Implementation Plan: Drain is honoured at every retry

**Branch**: `069-drain-on-retry` | **Date**: 2026-12-16 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/069-drain-on-retry/spec.md`

## Summary

A pending drain (026) must stop every re-dispatch, not only the one after a successful chunk.
Two decision points miss it today:

1. `Chunking.next/2` (pure): the continuation rows 1/3/5 (`:exhausted` with or without progress,
   transient `:error`) and row B (first backgrounding) dispatch the same scope again without
   looking at `drain?`. The fix adds the drain check inside those paths, after every terminal
   check they already make (non-transient error, no-progress limit, second backgrounding, session
   ceiling), so a real failure still wins (clarification Q1).
2. `PhaseStep.run_with_retry/11` (edge): the phase retry for a transient failure, a backgrounded
   command, outstanding work or an unfilled template ignores the drain; only the session-death
   retry checks it. The fix suppresses those retries under a drain and marks the returned agent
   `terminal_reason: {:halted, :superseded}`, which `FeatureRunner.terminal_override/1` already
   honours (clarification Q2). `AnalyzeRunner` passes that halt through before it consults
   `Remediation.next/2`, so an analyze or remediation session cut by the drain halts instead of
   gating or failing.

3. `FeatureRunner.remediation_with_retry/8` (edge, pre-phase remediation on `resume`): its
   transient retry ignores the drain, and `maybe_run_remediation/6` enters the phase loop after a
   successful remediation without a drain check. Under a drain both return a superseded halt
   (FR-011), through the same `{:halted, :superseded, agent}` triple `loop/12` already returns.

Session death under a drain keeps its 034 outcome everywhere. `SessionRetry.once/2` and
`Remediation.next/2` already honour the drain; they get a pinning test each (FR-009). No store,
console, prompt or configuration change.

## Technical Context

**Language/Version**: Elixir 1.20.2 / OTP 28.5.0.6 (`mise.toml`)

**Primary Dependencies**: Jido / `jido_harness` (unchanged); none added

**Storage**: Mnesia store, schema v12, unchanged

**Testing**: ExUnit (`mise exec -- mix test`); pure decision-table tests plus runner tests on `FakeAcp`

**Target Platform**: Linux container (orchestrator release / dev console)

**Project Type**: OTP application (control plane)

**Performance Goals**: A drain ends within the current session's deadline plus grace (`Workers.Bound`)

**Constraints**: "Drain, don't kill" (Principle IV): never interrupt a running session

**Scale/Scope**: 3 decision sites changed (`Chunking`, `PhaseStep`, `FeatureRunner` pre-phase remediation) + 1 pass-through (`AnalyzeRunner`); docs for 015/026

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment |
|---|---|
| I. Pure Core, Isolated Contracts | PASS. The chunk-loop change is in the pure `Chunking.next/2` table and is tested as a table. The phase-retry change reads `Workers.drain_requested?/0` at the edge (`PhaseStep`), where the session-death retry already reads it. |
| II. Fail Loud at Boundaries | PASS. Every named failure stays ahead of the drain (FR-002); the drain never masks a failure reason. |
| III. Container-Bounded Execution | N/A. |
| IV. Cost Transparency; Drain, Don't Kill | PASS, and the feature makes the code meet it: "no new work is released" now covers retry and continuation sessions. The running session is never interrupted. No amendment: the principle already states the rule; the code fell short of it. |
| V. Human-in-the-Loop Escalation | PASS. Missing-dependency escalation stays ahead of the drain (row M, `PhaseStep` drift/dependency rows unchanged). |
| VI. Idiomatic Elixir/OTP | PASS. Function-head and `cond` changes only; no process. |
| VII. Operator Surfaces Tell the Truth | PASS. The halt is the existing `{:halted, :superseded}`, rendered by every surface already; the chunk roll-up text (`rollup_text(:halted, _, :superseded)`) is reused. |
| Quality & Test Discipline | PASS. One test per new drain row, one per kept failure-over-drain row, a no-drain parity sweep, and pinning tests for the sites that already comply. |

No violations, so Complexity Tracking stays empty.

**Post-design re-check (after Phase 1)**: PASS. No new reason term, status, store field or
signal key; `drain?` already exists in `Chunking.signals()`. `terminal_reason` is the existing
seam between runners and `FeatureRunner` (015, 017, 026).

## Project Structure

### Documentation (this feature)

```text
specs/069-drain-on-retry/
├── plan.md              # This file
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output (decision-table deltas)
├── quickstart.md        # Phase 1 output
├── contracts/
│   ├── chunking-drain.md     # Chunking.next/2 row order with the drain rows
│   └── phase-retry-drain.md  # PhaseStep retry under a drain, AnalyzeRunner pass-through
├── checklists/requirements.md
└── tasks.md             # Phase 2 output (/speckit-tasks)
```

### Source Code (repository root)

```text
lib/autonomous/
├── chunking.ex          # continue/3 and background_retry/2 gain drain?; moduledoc rows
├── phase_step.ex        # run_with_retry/11: drain suppresses every retry, marks the halt
├── analyze_runner.ex    # pass a PhaseStep drain halt through before Remediation.next/2
└── feature_runner.ex    # pre-phase remediation: drain suppresses the transient retry and the target phase

test/autonomous/
├── chunking_test.exs        # row 7 describe: new drain rows, failure-wins rows, parity sweep
├── phase_step_test.exs      # retry suppressed under drain for the four retryable states
├── analyze_runner_test.exs  # analyze/remediation drain halt passes through
├── chunk_runner_test.exs    # exhausted session + drain → no second dispatch, resume position
├── feature_runner_test.exs  # phase drain halt + resume; pre-phase remediation under drain
├── supersession_drain_test.exs # Workers.drain/1 returns :ok within the bound
├── session_retry_test.exs   # pinning: drain suppresses the death retry (already true)
└── remediation_test.exs     # pinning: drain halts the loop (already true)

specs/015-implement-phase-chunking/contracts/chunking.md   # table rows
specs/026-drain-superseded-runner/data-model.md            # signal-extension row
docs/runbook.md                                            # drain section
CLAUDE.md                                                  # one feature section
```

**Structure Decision**: Single OTP project; changes stay in the three modules that own the
retry decisions. No new module.

## Complexity Tracking

None.
