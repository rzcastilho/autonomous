# Contract: `Bugfix.next/3` v2 (amends 070 `contracts/bugfix-transitions.md`)

`Bugfix.next(phase, outcome, signals)` returns

```elixir
{:cont, next_phase} | {:reassess, cause} | {:refix, {:test_only, checks}}
| {:done, :done} | {:done, {:verify_after_merge, deferred}}
| {:escalated, reason} | {:halted, reason} | {:failed, reason}
```

New signals, extracted at the edge (`RunFeaturePhase` for `bug`, `FeatureRunner` for the route):

| Signal | Built by | Meaning |
|---|---|---|
| `bug` (test) | `BugReport.parse_test/1` | 070 fields + `reassess`, per-check `fix_tests`, `deferral`, `kind` |
| `owned` | `BugfixRoute.Scan` → `BugfixRoute.owned/2` | `{:ok, paths}` every named fix-test path is in this attempt's changes, or `{:not_owned, paths}` |
| `deferred` | `DeferralGuard.Scan` → `DeferralGuard.accept/3` | list of deferred checks with `accepted?` / `refusal` |
| `bugfix_route` | `FeatureRunner` from `step_opts` | `%{refix_left: non_neg_integer, max_refixes: 0..3, accept_deferred: boolean}`; absent ⇒ `%{refix_left: 0, max_refixes: 0, accept_deferred: false}` |

## Precedence

Rows 0–10 are 070's, unchanged. Two rows are inserted before row 11.

| # | Phase | Condition | Transition |
|---|---|---|---|
| 0–9 | — | unchanged (070) | unchanged |
| 10 | test | `result == :verified and unconfirmed == []` | `{:done, :done}` |
| **10a** | test | `test_only?` (below) **and** `owned == {:ok, _}` **and** `refix_left > 0` | `{:refix, {:test_only, failing_checks}}` |
| **10b** | test | `accept_deferred` **and** `deferrable?` (below) | `{:done, {:verify_after_merge, accepted}}` |
| 11 | test | otherwise | `{:reassess, cause}` — the 070 3-tuple when no note applies, else `{:test, result, unconfirmed, notes}` |

`test_only?` (FR-008) is `BugfixRoute.test_only?(bug, deferred)` — `deferred` is the `deferred` signal (`[]`
when absent or when `accept_deferred` is off, so US2 alone passes `[]`). It holds iff all of:
1. `result != :verified or unconfirmed != []`;
2. at least one `:reproduction` and at least one `:regression` row exists, and every such row has
   `result == :pass` (a missing row makes it false — same rule as `deferrable?` 1);
3. the set of rows with `result != :pass`, minus rows carrying an **accepted** deferral, is non-empty and
   each such row has `fix_tests != []`;
4. `reassess == :no`.

`deferrable?` (FR-016) holds iff all of:
1. every `:reproduction` and `:regression` row exists and is `:pass` (a deferral on one of them is never
   accepted — it counts as not run);
2. every other row is `:pass` or carries an accepted deferral;
3. at least one row carries an accepted deferral.

`notes` for row 11 (recorded, rendered; never change routing): `not_owned: paths` when (1,2,4 of
`test_only?`) held but `owned` was `{:not_owned, paths}`; `refused: [{check, refusal}]` for each refused
deferral when `accept_deferred`; `refix_spent: true` when `test_only?` and `owned` held,
`refix_left == 0` **and** `max_refixes > 0` (a bound of 0 means re-fix is off: no note, the 070 3-tuple —
`bugfix_route` therefore also carries `max_refixes`; absent ⇒ `0`).

## Runner handling of `{:refix, cause}` (`FeatureRunner`, edge)

1. Boundary commit `speckit: <id> checkpoint after test`.
2. Archive `fix.md`, `test.md` of the attempt to `fix.refix-<k>.md`, `test.refix-<k>.md`
   (`k = bugfix_refix + 1`) and commit `speckit: <id> archive reports for re-fix <k>`; a git failure ⇒
   `{:failed, {:commit_failed, reason}}`.
3. **No revert.**
4. Record in one store transaction: the `test` attempt row, outcome
   `%{attempt: n, refix: k, route: :refix, cause: cause}`, checkpoint
   `%{phase: :fix, bugfix_attempt: n, bugfix_refix: k, status: :in_progress}`.
5. Log one info line (FR-005).
6. `Workers.drain_requested?/0` ⇒ `{:halted, :superseded}`; store unwritable ⇒ existing halt.
7. Recurse at `:fix` of attempt `n`, `bugfix_refix: k`; the `fix` request carries the re-fix evidence block.

## Runner handling of `{:reassess, cause}` (070 steps, plus)

Unchanged steps 1–7, and: the outcome `%{attempt: n, refix: 0, route: :reassess | :exhausted, cause}` is
written in the same transaction as the checkpoint (FR-001); the next attempt's checkpoint carries
`bugfix_refix: 0`; one info log line.

## Runner handling of `{:done, {:verify_after_merge, accepted}}`

As `{:done, :done}` (final report commit, done path), plus `verify_after_merge` annotation in the boundary
transaction; terminal reason `{:done, :verify_after_merge}`; status `:done`.

## Invariants (tested)

- Only rows 10 and 10b return `{:done, _}`; 10b only when `accept_deferred` is true.
- `refix_left == 0` and `accept_deferred == false` ⇒ `next/3` equals 070's `next/3` for every report in the
  070 corpus (parity sweep, SC-005); with no note, row 11's cause is the 070 3-tuple byte-for-byte.
- `max_refixes == 0` and `accept_deferred == false` ⇒ row 11's cause is the 070 3-tuple for **every** report,
  the 072 marker fixtures included (no `refix_spent` note; `not_owned` only arises with `refix_left > 0` routing
  considered, so it is likewise absent — the edge skips the `owned` scan when `max_refixes == 0`).
- A `{:refix, _}` never reverts and never changes `bugfix_attempt`.
- The re-fixes of one attempt never exceed `max_refixes` (property over sequences of reports).
- Row 0 (session gates, incl. the 071 deadline) is checked first for re-fix sessions as for any other.
- sdd: `Pipeline.next/3` untouched; `next/3` is only called for `workflow: :bugfix`.
