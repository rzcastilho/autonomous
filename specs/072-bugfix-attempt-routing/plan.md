# Implementation Plan: Bugfix Attempt Outcome Routing

**Branch**: `072-bugfix-attempt-routing` | **Date**: 2026-12-19 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/072-bugfix-attempt-routing/spec.md`

## Summary

Amend feature 070's bugfix transition table with two routes ahead of row 11 and make every attempt's
ending durable and visible:

- **US1** — record each attempt ending (and each re-fix) as an outcome entry on the feature run (store
  schema v14), rendered only through `BugfixOutcome`, on Mission Control, the drawer, Run Detail, the
  `bugfix:` report line, the log and the PR body.
- **US2** — row **10a**: a test report whose only non-passing checks are tests the fix itself added or
  changed (marked `[fix-test: <path>]`, confirmed against this attempt's net diff from the fork point),
  with an explicit `Reassess: no`, goes back to `fix` of the same attempt with no revert, bounded by
  `run.bugfix.max_refixes` (0–3, default 1; 0 ⇒ 070 routing).
- **US3** — row **10b**, opt-in (`run.bugfix.accept_deferred`, default off): reproduction and regression
  pass in session and every other non-passing check is an accepted deferral ⇒ `:done` with a
  verify-after-merge annotation. An `environment` deferral of a declared capability (067 registry) or a
  committed project dependency is refused.
- **US4** — operator guidance is scoped to the resumed phase of the resumed attempt (plus its re-fix
  `fix` when resumed at `test`); runbook states it.

Approach (research R1–R11): decisions stay in the pure table (`Bugfix.next/3` gets `bugfix_route`,
`owned`, `deferred` signals); two new pure modules (`BugfixRoute`, `DeferralGuard`) with thin edge scans;
`BugReport` parses the new markers; the runner archives `fix.md`/`test.md` on a re-fix and writes the
outcome in the same boundary transaction as the checkpoint. Constitution 18.4.0 → **19.0.0**.

## Technical Context

**Language/Version**: Elixir 1.20.2 / Erlang OTP 28.5.0.6 (`mise.toml`); Python ≥ 3.11 stdlib for
`scripts/target_file.py`

**Primary Dependencies**: Jido / `jido_harness` v3 (unchanged), Phoenix LiveView (console), Mnesia (store)

**Storage**: Mnesia store, schema **v13 → v14** (`Store.Migrations`, one append transform)

**Testing**: ExUnit (`mise exec -- mix test`), `FakeAcp` scripted sessions, Python validator tests,
`run_defaults_parity_test`; opt-in `--include integration` for a real bug run

**Target Platform**: Linux container (`scripts/autonomous`), macOS host for development

**Project Type**: single Elixir application (orchestrator + LiveView console)

**Performance Goals**: N/A — one extra `git diff --name-only` and a bounded read of a handful of
manifest files per `test` boundary

**Constraints**: pure decision surface (Principle I); bugfix prompts byte-identical to 071 when
`max_refixes = 0` and `accept_deferred = false`; sdd byte-identical always; pre-v14 records render as before

**Scale/Scope**: ~12 lib modules touched, 2 new pure + 2 edge modules, 4 prompt fragments, 1 migration,
~15 new report fixtures

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment | Status |
|---|---|---|
| I. Pure core, isolated contracts | Routing stays in `Bugfix.next/3`; new inputs are signals built at the edge (`BugfixRoute.Scan`, `DeferralGuard.Scan`); `BugReport` remains the only reader of report wording; capability knowledge reused from `Capability` (067). | PASS |
| II. Fail loud at boundaries | Unknown/malformed markers ⇒ absent, never inferred; a deferral without category or subject is refused; new settings validated on both validators and at start (`{:preflight, …}`); a git failure while archiving ⇒ `{:failed, {:commit_failed, _}}`. | PASS |
| III. Container-bounded | No new file written into a target outside the 070 report dir; no environment change. Deferral guard reads tracked files only. | PASS |
| IV. Cost; drain, don't kill | Re-fix sessions are ordinary phase attempts, cost-accounted. Drain checked at the re-fix boundary exactly as at `:cont`/next-attempt; nothing consumed by a drain (069). | PASS |
| V. Human-in-the-loop | **Amendment required.** Today: "a test result that is not a `verified` … start[s] a reassessment" and "a bugfix feature MUST NOT reach `:done` without a confirmed `verified` result". US2 adds a bounded re-fix below the verification gate (no revert, same attempt); US3 adds an opt-in, recorded, surfaced (report, console, PR body checklist) `done` for post-merge-only checks — the same shape as 3.0.0/4.0.0's `proceed`. Bump **19.0.0 (MAJOR)**; text drafted in Complexity Tracking. | PASS with amendment (FR-024) |
| VI. Idiomatic Elixir/OTP | Pure functions over parsed reports; no new processes. | PASS |
| VII. Operator surfaces tell the truth | Single renderer (`BugfixOutcome`); mono for checks/paths/categories, sans for causes; `done` stays `done` with a decoration; no new status color; empty list renders nothing (pre-072 identical). | PASS |
| Quality & Test Discipline | New pure modules >90% coverage; parity sweep for SC-005/SC-006; real run opt-in only. | PASS |
| Development Workflow | Re-fix is below the verification gate, not a retry past a gate diversion; exhaustion still escalates. Bullet amended. | PASS with amendment |

**Post-design re-check (after Phase 1)**: unchanged — the design adds no dependency, no process, no
target write; the only gate relaxation is the one recorded in Complexity Tracking.

## Project Structure

### Documentation (this feature)

```text
specs/072-bugfix-attempt-routing/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── bugfix-transitions.md     # Bugfix.next/3 v2 (rows 10a, 10b) + runner handling
│   ├── test-report-markers.md    # Reassess field, [fix-test: …], [deferred: …]
│   └── operator-interface.md     # console, report, log, PR body, settings, prompts, runbook rule
├── checklists/requirements.md
└── tasks.md                      # /speckit-tasks
```

### Source Code (repository root)

```text
lib/autonomous/
├── bugfix.ex                     # rows 10a/10b, cause terms, default_max_refixes/0, valid_max_refixes?/1
├── bug_report.ex                 # Reassess field, per-check fix_tests/deferral/kind
├── bugfix_route.ex               # NEW pure: test_only?/2 (report, deferred — [] until US3), owned/2, failing_checks/1
├── bugfix_route/scan.ex          # NEW edge: attempt change set (fork point diff minus keep prefixes)
├── deferral_guard.ex             # NEW pure: accept/3 (categories, Capability.match/2, dependency hits)
├── deferral_guard/scan.ex        # NEW edge: tracked manifest/lockfile subject search
├── bugfix_outcome.ex             # public cause_text/1, 4-tuple + :test_only, verify_after_merge_text/1
├── bugfix_note.ex                # PR "Earlier attempts" + "Verify after merge"; report_line/2 with outcomes
├── bug_dir.ex                    # archive_names/3 (fix.refix-<k>.md, test.refix-<k>.md)
├── feature_runner.ex             # {:refix,_} handling, outcome writes, verify_after_merge, refix in step_opts, log
├── actions/run_feature_phase.ex  # owned/deferred signals, refix evidence, resume_prompt_for/3 (resume_attempt)
├── actions/init_feature.ex       # resume_attempt into agent state
├── feature_agent.ex              # schema: resume_attempt
├── phase_request.ex              # bug_test_markers / bug_test_deferred / bug_fix_tests / bug_refix fragments
├── run_defaults.ex, run_context.ex, setting_source.ex, config.ex   # max_refixes, accept_deferred
├── autonomous.ex                 # start options, preflight, record defaults, bugfix_note context, resume refix
├── report.ex                     # bugfix: line causes, {:done, :verify_after_merge}, new preflight reasons
├── store/{migrations,records,schema,writer,export}.ex  # v14 fields, payload :bugfix_outcome/:verify_after_merge
├── console_hydration.ex, console_read_model.ex          # carry outcomes/refix/annotation
└── web/
    ├── components/core_components.ex   # bugfix_sublabel with latest cause / re-fix
    ├── components/feature_drawer.ex
    ├── live/mission_control_live.ex
    ├── live/run_detail_live.ex         # data-bugfix-outcomes, data-verify-after-merge
    ├── live/trigger_live.ex            # two new bug-fix options
    ├── run_defaults_view.ex, run_settings_view.ex
priv/prompts/
├── bug_test_markers.md, bug_test_deferred.md, bug_fix_tests.md, bug_refix.md   # NEW
scripts/target_file.py                  # run.bugfix.max_refixes (0–3), accept_deferred (bool)
.specify/memory/constitution.md         # 19.0.0
docs/runbook.md, docs/workflow.md       # re-fix, verify after merge, guidance rule
CLAUDE.md                               # 072 section

test/
├── autonomous/{bugfix,bug_report,bugfix_route,deferral_guard,bugfix_outcome,bugfix_note}_test.exs
├── autonomous/feature_runner_bugfix_{refix,deferred,outcomes}_test.exs
├── autonomous/actions/run_feature_phase_test.exs     # guidance scoping
├── autonomous/store/migration_v14_test.exs           # v14
├── autonomous/web/…                                   # surfaces
└── fixtures/bug_reports/                              # new fixtures (contracts/test-report-markers.md)
```

**Structure Decision**: single Elixir application; changes are additive to the 070 modules plus two
pure/edge pairs following the `NeedsHuman` / `NeedsHuman.Scan` pattern.

## Complexity Tracking

| Deviation | Why Needed | Simpler Alternative Rejected Because |
|---|---|---|
| Principle V relaxed: a bugfix may reach `:done` without `verified` (US3), and a non-verified test may skip reassessment (US2) — constitution 19.0.0 | r000021/106: a bug whose acceptance is only observable after merge exhausts every time; r000020/105: a sound fix is reverted for a wrong new test. | Keeping the MUST: guaranteed exhaustion for a whole class of bugs. Making 10b default-on: lowers the `done` bar silently. Chosen: opt-in, recorded with source, refused when the environment could have run the check, surfaced as a PR checklist, never a new status — the 3.0.0/4.0.0 `proceed` pattern. Re-fix: bounded (default 1, 0 disables), no revert only when the orchestrator confirms ownership from git. |

Draft amendment (Principle V, bugfix paragraph — constitution 18.4.0 has four bullets there). The first
draft bullet below replaces the test-result clause of **bullet 2** (the review bullet: "…and a test result
that is not a `verified` backed by passing reproduction, new-test and regression checks start a
reassessment…"; the reject/fix-reassess clauses and the attempt-limit sentences of bullet 2 stay), stated as
its own bullet after bullet 2; the second draft bullet replaces **bullet 4** ("a bugfix feature MUST NOT reach
`:done` without a confirmed `verified` result"). Bullets 1 and 3 are unchanged:

> - a test result that is not a `verified` backed by passing reproduction, new-test and regression
>   checks starts a reassessment, except: when the only non-passing checks are tests the fix itself
>   added or changed (confirmed against the attempt's own changes) and the report states the assessment
>   holds, `fix` runs again in the same attempt without revert, bounded per attempt by a per-run re-fix
>   limit (0–3, default 1; 0 restores the reassessment exactly). A re-fix never consumes an attempt and is
>   recorded with the attempt;
> - a bugfix feature MUST NOT reach `:done` without a confirmed `verified` result, except where the run
>   has opted into **verify after merge** (off by default): reproduction and regression passed in session,
>   every other non-passing check is deferred under a fixed post-merge category, and no deferral blames
>   something the declared environment provides. The deferred checks MUST be recorded durably and surfaced
>   to the run report, the console and the PR body as a checklist; this is a decoration on `:done`, never
>   a status of its own.
>
> Every ended attempt's cause MUST be recorded durably and shown on every surface that shows the attempt.
