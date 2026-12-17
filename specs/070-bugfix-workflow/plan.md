# Implementation Plan: Bugfix workflow

**Branch**: `070-bugfix-workflow` (developed on `claude/determined-thompson-bgrlx6`) | **Date**: 2026-12-17 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/070-bugfix-workflow/spec.md`

## Summary

A single-spec feature can be started as a **bugfix**: four phases, assess → review → fix → test,
that drive Spec Kit's bundled `bug` extension (`speckit-bug-assess|fix|test`) plus our own Opus
review session, inside a bounded re-assess loop. Today's spec-driven workflow (`sdd`) stays
byte-identical.

Approach (research R1–R12):

1. **Pure core.** `Pipeline` keeps its sdd table; the shared session gates move into
   `Pipeline.session_gate/3` (pure refactor pinned by a parity sweep), and workflow-aware
   `phases/1`, `first/1`, `phase?/2`, `parse/2`, `step_of/2` are added. A new pure table
   `Bugfix.next/3` applies those session gates, then the bugfix gates, and can return
   `{:reassess, cause}` (`contracts/bugfix-transitions.md`). `BugReport` (pure) is the only reader
   of the upstream report formats (`contracts/bug-reports.md`); `BugDir` (pure) names the
   per-attempt directories.
2. **Edge.** `FeatureRunner.loop` picks the table by `feature.workflow` and handles `{:reassess, _}`:
   it commits the boundary, enforces the attempt limit, reverts the failed attempt's source
   (`Worktree.revert_attempt/4`, keeping `.specify/bugs/`), records the checkpoint, checks the drain,
   and continues at assess of the next attempt. `RunFeaturePhase.classify_gate/4` parses the
   attempt's report into signals. `PhaseRequest` builds the four prompts.
3. **Configuration and storage.** New harness defaults and routable keys for the four phases,
   `[run.bugfix] max_attempts` in both validators, a `RunContext`/`SettingSource` key, and store
   schema v13 (`workflow`, `bugfix_attempt` ×2).
4. **Start and preflight.** `run_spec/2` `workflow:` option (refused elsewhere), console option
   group, and a preflight check for the extension's skills.
5. **Surfaces.** A reason renderer (`BugfixOutcome`), a workflow-aware phase strip and resume
   select, a Run Detail chip, a run-report line, and a PR note (`BugfixNote`). Each one is
   nil/`""` when the feature is sdd.
6. **Constitution 18.4.0** (MINOR): Principle V bugfix gates, and the Development Workflow loop
   bullet (R12).

## Technical Context

**Language/Version**: Elixir 1.20.2 / OTP 28.5.0.6 (`mise.toml`); Python ≥ 3.11 stdlib (`scripts/target_file.py`)

**Primary Dependencies**: Jido / `jido_harness` v3 over ACP (unchanged), Phoenix LiveView (console); none added. Target-side: Spec Kit `bug` extension 1.0.2 (Spec Kit ≥ 0.9.5)

**Storage**: Mnesia store, schema v12 → **v13** (three appended attributes)

**Testing**: ExUnit (`mise exec -- mix test`): pure table and parser tests, runner tests on `FakeAcp`, store migration test, parity tests (run defaults, harness catalog, init schema), design contract guard; opt-in `--include integration` contract test against the real extension

**Target Platform**: Linux container (orchestrator release / dev console)

**Project Type**: OTP application (control plane) with a LiveView console

**Performance Goals**: A bugfix attempt is at most 4 sessions plus retries (SC-005); a drain ends within the current session's deadline plus grace (SC-006)

**Constraints**: sdd byte-identical (SC-001); orchestrator writes no file into the target and installs nothing (Principle III); the only writes to a worktree are commits, including the new revert commit; Principle I purity for the tables and parsers

**Scale/Scope**: about 6 new modules (`Bugfix`, `BugReport`, `BugDir`, `BugfixOutcome`, `BugfixNote`, migration step), 4 new prompts, roughly 25 touched modules, 3 docs, constitution, CLAUDE.md

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment |
|---|---|
| I. Pure Core, Isolated Contracts | PASS. The decision tables (`Pipeline`, `Bugfix`), the report parsers (`BugReport`) and the directory naming (`BugDir`) are pure and take signals as arguments. The upstream report wording is confined to `BugReport`, and the skill folder name to the harness description (`skill_dir` field, R2). |
| II. Fail Loud at Boundaries | PASS. Unknown `workflow`, out-of-range `max_attempts`, a misplaced `workflow:` option and missing bug skills are each refused at the edge, by name, before anything is created. Unparseable reports become the existing missing/unfilled artifact failures; no default verdict is invented. |
| III. Container-Bounded Execution | PASS. Nothing is written into the target checkout and the extension is never installed (FR-021). In the worktree the orchestrator only commits, now including a revert commit that restores or removes files; it adds no file of its own. |
| IV. Cost Transparency; Drain, Don't Kill | PASS. Every session of every attempt is recorded with its cost. The drain is checked at every phase boundary and at the reassess boundary, after the revert (contract step 5). |
| V. Human-in-the-Loop Escalation | **AMENDED** (18.4.0, applied before implementation). New gates: invalid ⇒ escalate; open questions ⇒ escalate; the review stand-in, plus a bounded reassessment, with exhaustion ⇒ escalate; never done without confirmed `verified`. For bugfix sessions, `## NEEDS HUMAN` is read from the attempt's `needs-human.md` instead of `spec.md`. The amendment adds rules and weakens none, hence MINOR. |
| VI. Idiomatic Elixir/OTP | PASS. No new process. The tables are function heads with guards; the loop state gains one field. |
| VII. Operator Surfaces Tell the Truth | PASS. Every new reason has a plain-language rendering on every surface. Escalations stops showing raw terms for these reasons. The attempt number is visible wherever the phase is. |
| Development Workflow | **AMENDED** (18.4.0, applied before implementation). Name the bugfix workflow, and state that its reassessment loop sits below the review gate the way auto-remediation sits below the analyze gate. A reject on the last attempt is the diversion that is never retried past. |
| Quality & Test Discipline | PASS. The pure modules are covered by table and fixture tests (>90%); runner behaviour is tested through `FakeAcp` and the existing seams; the real-extension test is opt-in. |

The amendments were applied to `.specify/memory/constitution.md` before implementation (analyze
remediation), so no task runs against the old wording. Complexity Tracking stays empty.

**Post-design re-check (after Phase 1)**: PASS with the two amendments above. The design adds no
lifecycle status: bugfix outcomes use `:done`, `:escalated`, `:halted` and `:failed`. It adds no
retry past an escalation: rows 2, 3 and 8 and exhaustion are terminal. sdd paths call no new code
except the `session_gate/3` extraction, which the parity sweep pins.

## Project Structure

### Documentation (this feature)

```text
specs/070-bugfix-workflow/
├── plan.md              # This file
├── research.md          # Phase 0 output (R1–R12)
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/
│   ├── bugfix-transitions.md   # Bugfix.next/3 table + runner reassess handling
│   ├── bug-reports.md          # BugReport parsing contract (upstream + review.md)
│   └── operator-interface.md   # run_spec/resume options, [run] keys, console, PR note
├── checklists/requirements.md
└── tasks.md             # Phase 2 output (/speckit-tasks)
```

### Source Code (repository root)

```text
lib/autonomous/
├── pipeline.ex               # session_gate/3 extracted; phases/1, first/1, phase?/2, parse/2, step_of/2
├── bugfix.ex                 # NEW pure: next/3 transition table
├── bug_report.ex             # NEW pure: parse_assessment/review/fix/test, confirmed checks
├── bug_dir.ex                # NEW pure: slug/path/file/evidence/latest_attempt
├── bugfix_outcome.ex         # NEW pure: describe/1 for the new reason terms
├── bugfix_note.ex            # NEW pure: pr_note/1, report_line/2
├── feature.ex                # workflow field
├── feature_runner.ex         # table choice, {:reassess, _} handling, attempt in loop/checkpoint/record
├── phase_step.ex             # pass bugfix_attempt into the phase.run signal
├── actions/run_feature_phase.ex  # classify_gate clauses for bugfix phases; needs-human file per workflow
├── phase_request.ex          # prompt/4 clauses assess/review/fix/test; fixed-environment variant
├── needs_human/scan.ex       # missing_dependencies/2 takes the file to scan
├── worktree.ex               # revert_attempt/4
├── target_preflight.ex       # workflow: option, bug-skill check
├── harness_description.ex    # skill_dir field; default keys += 4
├── harness_route.ex, config.ex   # routable / routed phases += 4
├── run_defaults.ex, run_context.ex, setting_source.ex  # run.models.*, [run.bugfix], bugfix_max_attempts
├── single_spec.ex            # workflow: on build/3
├── recovery.ex, recovery/reconcile.ex, recovery/evidence.ex  # workflow-aware boundaries, attempt fallback
├── store/{schema,records,writer,query,export,migrations}.ex  # v13
├── coordinator.ex, report.ex # bugfix report key/lines; BugfixOutcome in format_reason
├── pr_text.ex                # BugfixNote before Issue note
├── console_read_model.ex, console_hydration.ex, console_history.ex
└── web/
    ├── components/{core_components,feature_drawer}.ex   # workflow/attempt attrs
    └── live/{trigger,mission_control,pipeline_dag,run_detail,escalations,config}_live.ex
lib/autonomous.ex             # run_spec workflow option; refusals; resume :from per workflow; store_features; pr_text context

priv/prompts/bug_assess.md, bug_review.md, bug_fix.md, bug_test.md, fixed_environment_bugfix.md
priv/prompts/init_schema.md   # [run.bugfix]
priv/harnesses/claude.json    # skill_dir; models.defaults assess/review/fix/test
scripts/target_file.py        # RUN_PHASES, RUN_KEYS/RUN_BUGFIX, HARNESS_DEFAULT_KEYS, HARNESS_ROUTE_KEYS, skill_dir

test/autonomous/  bugfix_test, bug_report_test, bug_dir_test, bugfix_outcome_test, bugfix_note_test,
                  pipeline_test (parity sweep), feature_runner_bugfix_test, worktree_revert_test,
                  target_preflight_test, run_spec_workflow_test, store/migration_v13_test,
                  run_defaults_parity_test (+cases), harness_catalog_parity_test, web/* bugfix cases
test/fixtures/bug_reports/    # upstream-format fixtures
test/support/harnesses/stub.json
test/integration/bugfix_contract_test.exs   # opt-in

.specify/memory/constitution.md   # 18.4.0
docs/runbook.md, docs/workflow.md, docs/harness-contract.md, CLAUDE.md
```

**Structure Decision**: Single OTP project. Bugfix logic lives in new pure modules beside
`Pipeline`/`Remediation`; the edge changes stay in the modules that already own each concern.

## Complexity Tracking

None. The two constitution amendments are part of the feature (see Constitution Check).
