# Contract: `Chunking.next/2` with a pending drain (069)

Amends `specs/015-implement-phase-chunking/contracts/chunking.md` §2 and
`specs/026-drain-superseded-runner/data-model.md` "Signal extensions".

## Evaluation order (as implemented, first match wins)

| Order | Row | Condition | Decision |
|---|---|---|---|
| 1 | 0 (027) | `branch_drift` present | `{:failed, {:branch_drift, :implement, d}, s}` |
| 2 | D (034) | `session_died` present | already retried or `drain?` ⇒ `{:failed, {:session_died, ref, d}, s}`; ceiling ⇒ `{:failed, {:session_ceiling, c}, s}`; else dispatch same |
| 3 | M (063) | `missing_dependencies` present | `{:escalated, {:needs_human, {:missing_dependencies, names}}, s}` |
| 4 | B (032) | `backgrounded` non-empty | already retried ⇒ `{:failed, {:backgrounded_command, ref, cmds}, s}`; ceiling ⇒ `{:failed, {:session_ceiling, c}, s}`; **`drain?` ⇒ `{:halted, :superseded, s}`** (069); else dispatch same |
| 5 | 2 | `outcome == :error`, not transient | `{:failed, {:session_error, e}, s}` |
| 6 | 4 | `outcome == :exhausted`, no progress, `no_progress + 1 >= limit` | `{:failed, {:stuck_task_phase, ref, limit}, s}` |
| 7 | 1/3/5 | transient `:error`, or `:exhausted` | ceiling ⇒ `{:failed, {:session_ceiling, c}, s}`; **`drain?` ⇒ `{:halted, :superseded, s}`** (069); else dispatch same |
| 8 | boundary | anything else | `decide_next/3`: ceiling (6) ⇒ fail; `drain? and outcome == :ok` (7) ⇒ halt; rows 8–13 unchanged |

## Invariants

- **No drain, no change**: with `drain?` absent or `false`, every input produces the same decision
  as before 069.
- **No session under a drain**: with `drain?: true`, no input produces `{:dispatch, _, _}` after a
  session ended (any signals map with an `:outcome`).
- **Failures win**: every `{:failed, …}` and `{:escalated, …}` decision reachable with
  `drain?: false` is still produced with `drain?: true` for the same input. The drain only
  replaces dispatches.
- **No consumption**: on a 069 drain halt, `sessions_used` and `attempt` equal their values before
  the call; `no_progress` reflects the fold (`0` after progress, `+1` without).
- The first call of a loop (empty signals, no `:outcome`) is not a re-dispatch; its handling is
  unchanged (a drain requested before the first session is checked by the caller's boundary).

## Tests (in `test/autonomous/chunking_test.exs`, "row 7 — drain requested (026, 069)")

- halt on `:exhausted` with progress; on `:exhausted` without progress below the limit; on a
  transient `:error`; on a first backgrounding — for `{:task_phase, _}`, `{:sweep, _}` and
  `:whole_list` scopes.
- failure wins: drift, death, missing dependency, second backgrounding, non-transient error,
  no-progress limit, ceiling (continuation and background), each with `drain?: true`.
- parity: a generated sweep over outcome × progress × transient × backgrounded × ceiling-reached
  × limit-reached with `drain?: false` equals the same inputs with the key absent (unchanged rows).
