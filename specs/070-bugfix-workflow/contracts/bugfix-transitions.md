# Contract: `Bugfix.next/3` (pure) and the runner's handling

`Bugfix.next(phase, outcome, signals)` where `phase ∈ [:assess, :review, :fix, :test]`, returns

```elixir
{:cont, next_phase} | {:reassess, cause} | {:done, :done}
| {:escalated, reason} | {:halted, reason} | {:failed, reason}
```

## Precedence

Rows are checked in order; the first match wins.

| # | Phase | Condition | Transition |
|---|---|---|---|
| 0 | any | `Pipeline.session_gate/3` returns a terminal (missing dependencies, branch drift, session death, backgrounded, outstanding work, `:error`, missing artifact — an unfilled report arrives as `missing_artifact: "<file> (unfilled template)"` after PhaseStep's one retry, as today) | that terminal, unchanged |
| 1 | assess, review | `out_of_scope != []` (paths changed outside `.specify/bugs/`, research R6b) | `{:failed, {:bugfix_scope, phase, paths}}` |
| 2 | assess | `bug.verdict == :invalid` | `{:escalated, {:bugfix_invalid, bug.invalid_reason}}` |
| 3 | assess | `bug.open_questions != []` | `{:escalated, {:needs_human, {:bugfix_questions, qs}}}` |
| 4 | assess | otherwise | `{:cont, :review}` |
| 5 | review | `bug.decision == :reject` | `{:reassess, {:rejected, bug.reasons}}` |
| 6 | review | `:approve` | `{:cont, :fix}` |
| 7 | fix | `bug.reassess?` | `{:reassess, {:reassess, bug.deviations}}` |
| 8 | fix | `bug.status in [:partial, :not_applied]` | `{:escalated, {:bugfix_fix_status, status}}` |
| 9 | fix | `:applied` | `{:cont, :test}` |
| 10 | test | `bug.result == :verified and bug.unconfirmed == []` | `{:done, :done}` |
| 11 | test | otherwise | `{:reassess, {:test, effective_result, bug.unconfirmed}}` |

`effective_result` is `:partial` when `verified` was downgraded by unconfirmed checks.

## Before every bugfix session (`RunFeaturePhase`, edge)

Remove from the working tree the attempt's report of this phase and of every later phase
(`BugDir.clear_from/3`), so the upstream command never finds an existing report (research R6a).

## Runner handling of `{:reassess, cause}` (`FeatureRunner`, edge)

1. Boundary commit `speckit: <id> checkpoint after <phase>` (as for `:cont`).
2. `attempt == limit` ⇒ terminal `{:escalated, {:bugfix_exhausted, attempt, cause}}`.
3. `cause` is `{:reassess, _}` or `{:test, _, _}` ⇒ `Worktree.revert_attempt/4`, keeping what the
   orchestrator put on the branch (`.specify/bugs/`, the feature's bug report file, its
   attachments directory); a failing git
   command ⇒ `{:failed, {:bugfix_revert_failed, detail}}`. `{:rejected, _}` ⇒ no revert (no source changed).
4. Record checkpoint `%{phase: :assess, bugfix_attempt: attempt + 1, status: :in_progress}`.
5. `Workers.drain_requested?/0` ⇒ `{:halted, :superseded}`.
6. Store unwritable ⇒ existing halt.
7. Recurse at `:assess`, `attempt + 1`.

## Invariants (tested)

- No row returns `{:done, _}` except row 10.
- A `{:reassess, _}` at the limit never starts a session.
- Rows 1, 2, 3 and 5 never run fix in that attempt; row 1 guarantees assess and review changed
  no source.
- Every sdd transition: `Pipeline.next/3` before and after the `session_gate/3` extraction returns
  the same result for the full existing table (parity sweep).
