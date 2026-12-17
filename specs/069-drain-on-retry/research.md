# Research: Drain is honoured at every retry

All findings are from reading `origin/main` at `4059757`.

## R1 — Where a retry or continuation session can start

| Site | Retry kinds | Drain check today |
|---|---|---|
| `Chunking.next/2` row D (`died_retry/3`) | session death | yes (fails by name) |
| `Chunking.next/2` row B (`background_retry/2`) | first backgrounding | **no** |
| `Chunking.next/2` rows 1/3/5 (`continue/3`) | transient error, exhausted ± progress | **no** |
| `Chunking.next/2` row 7 (`decide_next/3`) | next scope after `:ok` | yes |
| `PhaseStep.run_with_retry/11` | death | yes (`retry_allowed?/0`) |
| `PhaseStep.run_with_retry/11` | transient, backgrounded, outstanding work, unfilled template | **no** |
| `FeatureRunner.remediation_with_retry/8` | death (`SessionRetry.once/2`) | yes |
| `FeatureRunner.remediation_with_retry/8` | transient | **no** |
| `FeatureRunner.maybe_run_remediation/6` → `loop/12` | target phase after remediation | **no** |
| `FeatureRunner.loop/12` `{:cont, _}` | next phase | yes |
| `AnalyzeRunner` (`Remediation.next/2` row 4) | next remediation / re-analyze | yes |
| `AnalyzeRunner` remediation session | death (`SessionRetry.once/2`) | yes |
| `Init.Session` | death (`SessionRetry.once/2`, `drain?: false`) | N/A (no run, no supersession) |

Decision: change the five **no** rows. Rationale: each one starts a session with a fresh deadline,
which is exactly what breaks the drain bound (`Workers.Bound`). Alternatives considered: a single
check in `Workers.session_started/1` that refuses to start — rejected, it would turn a drain into a
session failure deep inside an action, with no named halt and no clean record.

## R2 — Order of the drain rows inside `Chunking.next/2`

Decision: keep every existing terminal row ahead of the drain; put the drain check *inside* the
re-dispatch helpers, after their own terminal checks and before the dispatch:

- `continue/3`: non-transient error (row 2) and no-progress limit (row 4) are already ahead in
  `next/2`; inside `continue_dispatch/1` the order becomes ceiling → drain → dispatch.
- `background_retry/2` → `background_retry/3`: second backgrounding → ceiling → drain → dispatch.

Rationale: clarification Q1 (a failure wins over the drain), and the ceiling row is "a failure"
too. Alternatives considered: one new `cond` row ahead of rows 1/3/5 — rejected, it would put the
drain ahead of the ceiling check that lives inside `continue_dispatch/1`.

## R3 — What state the halted decision returns

Decision: the state as it stands after the session's fold (plan refreshed, `no_progress` updated
as `continue/3` would), without `dispatch_same/2`'s `attempt`/`sessions_used` increments.
Rationale: no session was dispatched, so nothing is consumed (spec edge case "a drain-suppressed
retry is not counted"). `ChunkRunner.loop/4` ignores the state on `{:halted, :superseded, _}`.

## R4 — How a suppressed phase retry becomes a halt

Decision: `PhaseStep` returns the agent with `state.terminal_reason = {:halted, :superseded}` when
it suppressed a retry because of the drain. `FeatureRunner.terminal_override/1` already maps a
`{:halted, _}` terminal reason ahead of `Pipeline.next/3` (015/017/026 seam), and
`checkpoint_for({:halted, :superseded}, phase, st)` records `phase: <this phase>`, so resume runs
that phase again (US4 scenario 2). `AnalyzeRunner` must check the same field before calling
`Remediation.next/2`, because its row for `outcome: :error, step: :analyze` would gate (and the
gate would then fail the feature) before the drain row is reached.

Alternatives considered: move the drain row of `Remediation.next/2` ahead of its error rows —
rejected, a genuine analyze/remediation error under a drain would then be reported as superseded
(violates FR-002's intent).

The session-death path keeps `retry_reason/1 → nil` under drain (034), so a death still fails by
name and never sets the halt.

## R5 — Resume position after an implement drain halt

Finding: `FeatureRunner.checkpoint_for({:halted, :superseded}, :implement, st)` writes a checkpoint
without `implement_chunk`, and `Store.Writer.write_checkpoint/3` writes every column, so the
`implement_chunk` written at the last `:ok` boundary is cleared. On resume `ChunkRunner.start_ref/2`
gets `nil`, and `resolve_position/2` → `TaskPlan.locate(plan, nil)` falls back to the first
incomplete task phase (FR-025 of 015), which is the interrupted one. `sessions_used` restarts at 0
(no `implement_chunk`), the same as today's boundary drain.

Decision: no code change for FR-005; add a `ChunkRunner` test that pins it (halt mid-scope, resume,
first dispatch is the interrupted task phase). If the test shows otherwise, fix in `ChunkRunner`.

## R6 — Pre-phase remediation halt

Decision: in `remediation_with_retry/8`, the transient-retry branch gains `not drain?`; when the
drain suppresses it, return the agent marked as drained. `maybe_run_remediation/6` returns
`{:halted, agent}` when a drain is pending after the remediation (suppressed retry *or* success),
and the caller turns it into `{:halted, :superseded, agent}`. No checkpoint is written on this
path today for a remediation failure either; the existing checkpoint (the resume target phase)
stays, so a later resume starts at the same phase. Missing-dependency and genuine failures keep
`remediation_terminal/1`.

## R7 — `Workers.drain/1` bound

Finding: `Workers.Bound.wait_ms/3` uses the deadline of the session the worker last announced
(`Workers.session_started/1`). With no further session started, the worker exits after the current
session plus finalize work, inside the bound. No change to the bound (spec Out of Scope).
