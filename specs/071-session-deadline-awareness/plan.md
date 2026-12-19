# Implementation Plan: Session Deadline Awareness and Post-Mortem

**Branch**: `071-session-deadline-awareness` | **Date**: 2026-12-19 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/071-session-deadline-awareness/spec.md`

## Summary

A session cut by its deadline currently leaves no trace of what it was running. Three things
cause that:

- tool-call input arrives on late `tool_call_update`s and is never recorded;
- the deadline outcome collapses to `{phase, :error}`;
- the session is never told its time budget.

This plan adds:

1. **Input recording (US1).** A new normalized event, `:tool_input`, from `Harness.Events`,
   written as a `tool_input` conversation entry. The recorder tracks open calls and lists them,
   with their input and start time, in the `end` entry (`running`). The format stays 3; the
   change is additive.
2. **Deadline reason (US2).**
   - `PhaseSession` tracks open calls from the fold Task's forwarded tool events (pure
     `RunningCalls`). On a cut it puts `%{deadline_ms, running}` on `PhaseResult.deadline`.
   - A new `:deadline` signal gives `{:deadline_exceeded, where, d}` through
     `Pipeline.session_gate/3`, Chunking row 4 and the remediation failure paths.
   - One pure renderer, `DeadlineOutcome`, serves the run report, Run Detail, Mission Control,
     Runs and Escalations. The conversation status line derives the same sentence from the `end`
     entry alone.
   - Retry and escalation are unchanged.
3. **Deadline-aware prompts (US3).**
   - A budget block (end time in UTC, total minutes) goes last in every builder.
   - The headless note gets the one-third rule and loses "explicit long timeout".
   - The bugfix report phases get an early-draft block.
4. **Capability check (US4).** Two opt-in probes (Q6: input at permission time; Q7: `steer`
   mid-turn), recorded in `docs/harness-contract.md`. No runtime change.

## Technical Context

**Language/Version**: Elixir 1.20.2 on OTP 28.5.0.6 (`mise.toml`); Python 3 for the test-only
fake ACP agent.

**Primary Dependencies**: `jido_harness` v3 (GitHub SHA pin, unchanged), `claude-agent-acp`
0.70.0 (unchanged), Phoenix LiveView (console). No new dependency.

**Storage**: Mnesia store **v13, unchanged**. The new reason terms go into the existing reason
fields. The conversation file is **format 3, unchanged**: a new entry kind and an optional `end`
key (research R2).

**Testing**: ExUnit through `mise exec -- mix test`, using the `FakeAcp` fake agent
(late-input shape and `sleep_ms` steps already supported). The real-CLI probes are opt-in under
`--include integration`.

**Target Platform**: The orchestrator container (`scripts/autonomous`); host for development.

**Project Type**: Single Elixir/OTP application with a LiveView console.

**Performance Goals**:
- One extra message per tool event to the action process. Drained on every exit, so the mailbox
  is bounded by the session.
- One extra entry per input change.

**Constraints**:
- The deadline stays inside `PhaseSession` (no outside kill).
- Recording must not change outcomes (FR-006).
- Retry and escalation are unchanged (FR-011).
- Pre-071 records and files must render byte-identically (SC-005).
- Shell caps are unchanged (FR-018).

**Scale/Scope**: About 15 modules touched, 2 new pure modules (`RunningCalls`,
`DeadlineOutcome`), 2 new prompt files, 1 edited prompt, and 1 doc section pair.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.* Against constitution
18.4.0.

| Principle | Check | Result |
|---|---|---|
| I. Pure core, isolated contracts | New logic is pure (`RunningCalls`, `DeadlineOutcome`, the `Events` translation, the gate clauses). The harness contract is still read only in `Harness`/`Harness.Events`; the probes live under `test/`. Gate signals are extracted upstream (`PhaseResult.put_deadline/2`) and passed in. | PASS |
| II. Fail loud at boundaries | No new input surface. `Chunking.failure_sentence/1` stays exhaustive (new clause, no catch-all). The format reader still refuses versions above 3. | PASS |
| III. Container-bounded execution | No permission, env or shell-cap change (FR-018). Session deadlines are "not containment" and keep their value. No new file is written into a target: the draft report is a file the phase already owns. | PASS |
| IV. Cost transparency; drain, don't kill | The deadline mechanism, grace and `call_timeout/1` are unchanged; cost of a cut session is still folded. Drain rules (069) are untouched. | PASS |
| V. Human-in-the-loop | No gate is relaxed. A draft report is never a pass (the deadline gate precedes report parsing). Retry, reassessment and escalation are unchanged. | PASS |
| VI. Idiomatic Elixir/OTP | The `GenServer` recorder stays a thin shell (open-call bookkeeping is map updates). Decisions live in pure modules with `@spec`. No blocking added to callbacks. | PASS |
| VII. Operator surfaces tell the truth | Replaces `inspect/1` fallbacks for this reason with a sentence in system vocabulary (`deadline exceeded`, the real command). The sentence is traceable to the conversation file (the receipt). No new token, color or animation. | PASS |
| Persistence | No schema change. The conversation file stays owner-only, outside the target, and additive, with no version bump (research R2). | PASS |
| Quality | `warnings_as_errors`. The pure modules are unit-tested. Real-CLI probes are opt-in. | PASS |

**Post-design re-check (after Phase 1):** PASS. The FR-015 `analyze` exception below is now part
of the spec (amended at `/speckit-analyze`); it is not a constitution violation.

## Project Structure

### Documentation (this feature)

```text
specs/071-session-deadline-awareness/
├── plan.md              # This file
├── research.md          # Phase 0 (R1–R10)
├── data-model.md        # Phase 1
├── quickstart.md        # Phase 1
├── contracts/
│   ├── conversation-recording.md   # US1
│   ├── deadline-reason.md          # US2
│   ├── session-prompt.md           # US3
│   └── harness-probe.md            # US4
└── tasks.md             # Phase 2 (/speckit-tasks)
```

### Source Code (repository root)

```text
lib/autonomous/
├── harness/events.ex             # US1: emit :tool_input on input change
├── conversation_entry.ex         # US1: tool_input kind
├── conversation_recorder.ex      # US1: open_calls, end.running
├── running_calls.ex              # NEW (US2): pure open-call tracker
├── deadline_outcome.ex           # NEW (US2): pure renderer
├── phase_session.ex              # US2: forward tool events, drain, cut → deadline_exceeded/3
├── phase_result.ex               # US2: deadline field, deadline_exceeded/3, put_deadline/2
├── pipeline.ex                   # US2: session_gate deadline clause
├── chunking.ex, chunk_runner.ex  # US2: row 4 deadline reason, signal lift
├── actions/run_feature_phase.ex  # US2: deadline signal
├── actions/run_remediation.ex, actions/run_auto_remediation.ex   # US2
├── analyze_runner.ex, feature_runner.ex                          # US2: remediation reasons
├── report.ex                     # US2: format_reason clause
├── phase_request.ex              # US3: budget block, draft block, :now option
├── prompts.ex                    # US3: registry
└── web/
    ├── conversation_class.ex, conversation_rows.ex, session_status.ex   # US1/US2
    └── live/run_detail_live.ex, mission_control_live.ex, runs_live.ex  # US2

priv/prompts/
├── headless_rule.md              # US3: edited
├── session_budget.md             # NEW
└── report_draft.md               # NEW

test/
├── autonomous/…                  # unit and FakeAcp tests per contract
├── support/fake_acp/…            # scenario only if a new step shape is needed (none expected)
└── integration/harness_contract_test.exs   # US4: Q6, Q7 probes

docs/
├── harness-contract.md           # US4: Q6, Q7
└── runbook.md                    # deadline reason and status line (operator guide)
```

**Structure Decision**: This is the existing single-application layout. Every change lands in
modules that already own the concern; the two new modules are pure helpers beside their callers.

## Complexity Tracking

| Deviation | Why Needed | Simpler Alternative Rejected Because |
|---|---|---|
| `analyze` gets no draft-report block (research R9); FR-015 and US3 AS3 were amended at `/speckit-analyze` to exclude it | `analyze` is read-only by contract and reports only in its final message. A file draft would break its read-only rule. A cut session cannot deliver a message, and it runs no long command. | Writing a draft file in `analyze` contradicts `priv/prompts/analyze.md` and would add a file the analyze gate does not read. |
| Chunking row 4 returns `{:deadline_exceeded, ref, d}` in place of `{:stuck_task_phase, ref, limit}` when the last session was cut (research R6) | FR-007 requires a deadline reason for chunks. Since 065, `:exhausted` can only mean a deadline cut. | Annotating only the chunk attempt row leaves the run report saying "no progress" for the most common long-command failure (implement tests). The row condition and moment are unchanged, so retry behaviour is identical. |
