# Contract: operator interface (amends 070 `contracts/operator-interface.md`)

All wording comes from `BugfixOutcome` (`describe/1` for reasons, new public `cause_text/1` for causes,
new `verify_after_merge_text/1`). No surface composes its own (FR-002). A spec-driven feature, and a bug
fix with no ended attempt, render byte-identically to 071 (FR-007, FR-023).

## Console

| Surface | Today (070) | 072 |
|---|---|---|
| Mission Control row, feature drawer (`bugfix_sublabel`) | `attempt 2/3` | `attempt 2/3 · attempt 1 ended: <cause_text>` (latest outcome with `refix == 0`; a re-fix in progress adds ` · re-fix 1/1`) |
| Run Detail chip (`data-workflow="bugfix"`) | `bug fix · attempt 2` | same chip + `data-bugfix-outcomes` list: one `<li data-attempt data-refix data-route>` per outcome, newest last, text `attempt 1 ended (reassess): <cause_text>` / `attempt 1 re-fix 1: <cause_text>` |
| Run Detail, done with annotation | — | `data-verify-after-merge` block: heading `verify after merge`, one row per check: check (mono), `category` (mono), reason (sans) |

Cause text is prose (sans); check names, paths and categories are mono (Principle VII). Long causes
ellipsize in the row/drawer sublabel (`.cell-truncate`), full text in Run Detail. No new color token; no
new status. Hydration (`ConsoleHydration`) carries `bugfix_outcomes`, `bugfix_refix` and
`verify_after_merge` from the store, so a restart shows the same lines (US1 AS3).

## Status report (`Report.format_status/1`)

```
bugfix: 014 attempts=2 · attempt 1 ended: review rejected the assessment: root cause not in cited code
bugfix: 015 attempts=1 · re-fix 1: test failure confined to the fix's own tests: New / updated tests
bugfix: 016 attempts=1 · done, verify after merge: CI leg duration under 10 min (ci)
```

One `bugfix:` line per bug fix (070), extended by ` · ` + each outcome in order (FR-004). An exhausted
feature lists every attempt (US1 AS6). Terminal reason rendering: `{:done, :verify_after_merge}` ⇒
`done — verify after merge (<n> checks)`.

## Log (FR-005)

```
[info] bugfix 014: attempt 1 ended (reassess): review rejected the assessment: …
[info] bugfix 015: attempt 1 re-fix 1: test failure confined to the fix's own tests: New / updated tests
[info] bugfix 014: attempt 2 ended (exhausted): test result partial (unconfirmed: Regression suite)
```

## PR body (`BugfixNote.pr_note/1`, `## Bug fix` section)

Appended after the report list, only when present:

```markdown
Earlier attempts:
- attempt 1 ended: review rejected the assessment: …
- attempt 2 re-fix 1: test failure confined to the fix's own tests: …

### Verify after merge

These checks could not run before merge. Confirm each, then tick it:

- [ ] CI leg duration under 10 min — `ci`: only observable on the CI runner
```

## Settings

`run.bugfix.max_refixes` (0–3, default 1), `run.bugfix.accept_deferred` (default `false`) in
`.autonomous.toml`; run options `bugfix_max_refixes:`, `bugfix_accept_deferred:` on `run/1`,
`run_spec/2`; console Trigger "Kind of work: bug fix" exposes both under their real names. Configuration
run-defaults group and Run Detail settings show both with `data-source` (059), only for a run holding a
bugfix feature.

## Resume guidance (FR-022) — runbook text

> Guidance given to `resume/2` or `continue_run/1` with `:prompt` on a bug fix reaches only the sessions
> of the phase you resume, in the attempt you resume: resumed at `test` of attempt 1, the `test` session
> and any re-fix `fix`/`test` of attempt 1 receive it; resumed at `fix`, every `fix` session of that
> attempt does. No session of a later attempt receives it — a new attempt starts from a reverted tree,
> and the earlier attempt's reports are its evidence.

## Prompts (bugfix sessions only)

| Session | Added when | Fragment |
|---|---|---|
| `test` | `max_refixes > 0` | `bug_test_markers.md` — `Reassess` field, `[fix-test: <path>]` |
| `test` | `accept_deferred` | `bug_test_deferred.md` — categories, `[deferred: …]`, bring up and use the declared capabilities (named by the existing capability note) and install from the committed lockfile before deferring; reproduction and regression are never deferred; with the container engine on, `environment` is never accepted |
| `fix` | `max_refixes > 0` | `bug_fix_tests.md` — list every test file added or changed in `fix.md` |
| `fix` (re-fix) | `bugfix_refix > 0` | `bug_refix.md` — read `test.refix-<k>.md`, address its failing checks, keep the rest of the fix |

All placed before `session_budget.md`. With both settings at their "off" values (`0`, `false`) every
bugfix prompt is byte-identical to 071.
