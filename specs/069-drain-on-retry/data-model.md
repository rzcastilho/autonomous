# Data Model: Drain is honoured at every retry

No store, record, signal or reason type changes. The feature changes decision tables only.

## Entities used (unchanged)

- **`drain?` signal** — `Chunking.signals()` optional key (026), absent ⇒ `false`. Read by
  `ChunkRunner` from `Workers.drain_requested?/0` after each chunk session.
- **`ChunkState`** — loop state. On the new drain halts it is returned without a dispatch, so
  `attempt` and `sessions_used` are not incremented (research R3).
- **`terminal_reason`** — agent-state field, `{:halted, :superseded}` on a drain halt. Already
  produced by `ChunkRunner.halt/3` and `AnalyzeRunner.halt/4`; now also by `PhaseStep` when it
  suppresses a retry.
- **Checkpoint** — for a phase-level drain halt, `phase` = the interrupted phase (existing
  `checkpoint_for/3` terminal clause). For an implement drain halt, `implement_chunk` is `nil`, so
  resume uses the first incomplete task phase (research R5).

## Decision-table deltas

### `Chunking.next/2` (contract: [contracts/chunking-drain.md](contracts/chunking-drain.md))

| Situation | `drain?: false` (unchanged) | `drain?: true` before 069 | `drain?: true` after 069 |
|---|---|---|---|
| branch drift | fail `branch_drift` | same | same |
| session died, first | dispatch same | fail `session_died` | same |
| missing dependency | escalate | same | same |
| backgrounded, first | dispatch same | dispatch same | **halt superseded** |
| backgrounded, second | fail `backgrounded_command` | same | same |
| `:error`, non-transient | fail `session_error` | same | same |
| `:exhausted`, no progress, streak reaches limit | fail `stuck_task_phase` | same | same |
| `:exhausted` ± progress / transient `:error`, ceiling reached | fail `session_ceiling` | same | same |
| `:exhausted` ± progress / transient `:error`, below ceiling | dispatch same | dispatch same | **halt superseded** |
| backgrounded, first, ceiling reached | fail `session_ceiling` | same | same |
| `:ok`, ceiling reached | fail `session_ceiling` | same | same |
| `:ok` | next scope | halt superseded | same |

### `PhaseStep` retry (contract: [contracts/phase-retry-drain.md](contracts/phase-retry-drain.md))

| Retry reason | `drain? false` | `drain? true` before 069 | `drain? true` after 069 |
|---|---|---|---|
| branch drift / missing dependency | no retry | same | same |
| session died | retry once | no retry (fails by name) | same |
| backgrounded / transient / outstanding / unfilled | retry | retry | **no retry, `terminal_reason: {:halted, :superseded}`** |
| retries exhausted (`retries == 0`) | no retry | same | same |

### `FeatureRunner` pre-phase remediation

| Outcome | `drain? false` | `drain? true` after 069 |
|---|---|---|
| died, first | retry once | no retry, failure by name (unchanged) |
| transient error, retries left | retry | **halt superseded** |
| missing dependency | escalate | same |
| genuine error | fail remediation | same |
| success | run target phase | **halt superseded, no phase started** |
