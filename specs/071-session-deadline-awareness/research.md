# Research: Session Deadline Awareness and Post-Mortem (071)

Every decision below was taken from reading the code at `d26a2f9` (main after 070). No
`NEEDS CLARIFICATION` remains.

## R1 — Where tool-call input is lost today

**Finding.** `Harness.Events` already merges late input: `tool_call` arrives with empty
`rawInput` (harness contract Q5) and the command comes on non-terminal `tool_call_update`s.
`remember_input/3` keeps the merged map, and the terminal `tool_result` event carries it as
`"input"`. But:

- non-terminal updates emit **no** normalized event, so nothing downstream learns the input
  before the call returns;
- `ConversationEntry.from_event(:tool_result)` keeps `call_id`, `output` and `is_error` and
  **drops `"input"`**;
- the `:tool_call` entry was written with the empty input, so `ToolSummary` renders `Bash()`;
- a call still running at session end never gets a terminal update, so its input is never
  recorded anywhere.

**Decision.** Add one normalized event, `:tool_input` (`%{"call_id", "input"}`), emitted by
`Events` whenever an update (terminal or not) changes a call's merged input to a different,
non-empty map. On a terminal update the `:tool_input` event comes **before** the
`:tool_result`. The recorder writes one `tool_input` entry per such event. The live view and the
saved file then both carry the command as soon as the harness sends it.

**Alternatives rejected.**
- *Put `input` on the `tool_result` entry only.* A call that never returns would still have no
  input, which is the exact case the issue is about (FR-002).
- *Rewrite the earlier `tool_call` entry.* The file is append-only, and entries have already
  been broadcast with their `seq`.
- *Emit every non-terminal update as an entry.* Updates also carry progress noise. Writing only
  when the input changes keeps the file small.

## R2 — Conversation file format: additive, stays version 3

**Decision.** No version bump. Two additive changes:

1. a new entry kind `tool_input`;
2. an optional `running` list on the `end` entry body.

`ConversationFile` keeps writing version 3. Files written before 071 contain neither, so they
read and render as before (FR-005, SC-005). If older code reads a 071 file,
`ConversationEntry.decode/1` turns the unknown kind into `:other`. That is a raw row, not a
refusal. A bump to 4 would make every pre-071 reader refuse 071 files
(`{:unsupported_version, 4}`) for no gain.

**Alternative rejected.** Format 4. The 065 bump was needed because the vocabulary changed.
This change only adds to it.

## R3 — Which calls are "still running", and since when (conversation side)

**Decision.** The recorder keeps `open_calls` (`call_id → %{name, input, started_at}`):

- added when it writes a `tool_call` entry (`started_at` = that entry's `at`);
- the input is updated on each `tool_input`;
- the call is removed on `tool_result`.

At `close/4` the `end` body gets
`"running" => [%{"call_id", "name", "input", "started_at"}]`, ordered by `started_at`, and only
when at least one call is open. Every outcome gets it: deadline, drain, session death and
completed (US1 AS2). The list goes through the same `emit/2` path as every entry, so it is
masked by `CredentialMask` (FR-003). The input already went through
`ConversationEntry.strip_binary/1` when it was recorded.

Running time is `end.at − started_at`. Both are in the file, so it can be computed from the
conversation alone (FR-008a), even when the 500-entry window no longer holds the `tool_call`
entry.

## R4 — Which call is "still running", and since when (outcome side)

**Finding.** The terminal reason is built in the action from `PhaseResult`, not from the
conversation capture. Capture can be `not_captured`, and FR-006 forbids recording from changing
an outcome, so the reason must not depend on the recorder. Two more problems:

- `PhaseResult` events have no timestamps;
- on a cut, the partial result is `nil` when the fold Task does not finish within the 10 s grace.

**Decision.** `PhaseSession.announce_events/3`, which already runs inside the fold Task and
reports `:seen` to the parent, also forwards each `:tool_call`, `:tool_input` and `:tool_result`
to the parent as `{marker, :tool, event, System.monotonic_time(:millisecond)}`.

- `drain/2` folds these messages into a new pure `Autonomous.RunningCalls` value. `drain/2`
  runs on **every** exit path, so the action process mailbox never keeps them.
- On a cut, `cut/4` passes `RunningCalls.last(calls, now)` to
  `PhaseResult.deadline_exceeded/3`. That returns `%{name, command, running_ms}`, or `nil`.

This works whatever the partial result is.

`RunningCalls.last/2` takes the most recently started open call. If that call's input is empty,
it returns `nil`: the reason names no command rather than an empty one (spec edge case). The
`command` is:

- for `Bash`, the full `input["command"]`;
- otherwise `ToolSummary.summary(name, input)`.

The command is masked by `CredentialMask` with the current pairs before it leaves `PhaseSession`
(FR-009).

**Alternative rejected.** Read the running call from the `ConversationRef` returned by
`ConversationSite.reduce/2`. That would make the outcome depend on capture.

## R5 — The deadline reason and where it is decided

**Decision.**

- A new `PhaseResult` field, `deadline`: `nil`, or `%{deadline_ms, running}`, set only by
  `deadline_exceeded/3`.
- Each action that classifies a session adds the signal `deadline: d`. These are
  `RunFeaturePhase`, `RunAutoRemediation` and `RunRemediation`. The signal is added next to the
  existing signal pipeline (`PhaseResult.put_deadline/2`), so a phase's own signals are kept.
- `Pipeline.session_gate/3` gets one clause, after session death and before the
  backgrounded-command clause:
  `gate(phase, :error, %{deadline: %{} = d}) → {:failed, {:deadline_exceeded, phase, d}}`.
  Bugfix row 0 is `session_gate/3`, so bugfix phases get it with no other change.

This is placed after session death because a dead session is not a deadline (spec edge case).
It also never coexists with drift (drift is checked first and short-circuits classification).

**Retry and escalation unchanged (FR-011).**

- `PhaseStep.retry_reason/1` does not read `:deadline`. A deadline result still follows its
  existing branches: transient only when its text matches the server-drop markers, as today.
- The terminal status stays `:failed`. Only the reason term changes, from `{phase, :error}` to
  `{:deadline_exceeded, phase, d}`.
- No module matches on `{phase, :error}` as a shape (checked: only `Pipeline` produces it).

**Remediation.** `AnalyzeRunner.remediation_failure/2` and
`FeatureRunner.remediation_failure_reason/1` gain a clause that mirrors 034:
`{:deadline_exceeded, {:remediation, n}, d}`.

## R6 — Implement chunks

**Finding.** A deadline-cut chunk is classified `:exhausted` (`ChunkRunner.classify_outcome/1`,
`PhaseResult.exhausted?/1`). It is re-dispatched with progress, and it ends terminal only through
Chunking row 4: `{:stuck_task_phase, ref, limit}`. The turn limit is retired (065), so
`:exhausted` now means only "cut by the deadline".

**Decision.**

- `ChunkRunner` lifts `last_signals[:deadline]` into the chunk signals, as it does for
  `session_died`.
- Chunking row 4 keeps its condition and its moment, and so its retry behaviour (FR-011). When
  the signal is present, it returns `{:deadline_exceeded, ref, Map.put(d, :no_progress, limit)}`
  instead of `{:stuck_task_phase, ref, limit}`.
- Without the signal (a pre-065 `error_max_turns` replay), row 4 is unchanged.
- `Chunking.failure_sentence/1` is exhaustive by design and gets the matching clause.
- `d.deadline_ms` is the chunk's scaled deadline (`max(Chunking.deadline_ms/2, ctx.timeout)`):
  that is the value `PhaseSession.run/3` received.

**Alternative rejected.** Leave `stuck_task_phase` and show the deadline only on the chunk's
attempt row. That would break FR-007 for the most common long-command case, the implement test
run.

## R7 — One renderer for every surface

**Decision.** A new pure `Autonomous.DeadlineOutcome` (the analogue of `PublishOutcome` and
`BugfixOutcome`):

- `describe/1` returns the reason sentence, or `nil` for any other term;
- `phrase/2` builds `deadline exceeded after N min (last command still running for M min: <cmd>)`;
- `minutes/1` (whole minutes; `<1 min` under 60 s);
- `shorten/1` (first line, at most 120 characters, then `…`; same cap as the
  backgrounded-command reason).

Callers:

- `Report.format_reason/1`, the run report;
- the `format_reason/1` chain in `RunDetailLive`;
- `describe_reason/1` in `MissionControlLive` and `RunsLive`. Today they fall back to
  `inspect/1`; they gain `DeadlineOutcome.describe/1`;
- `EscalationsLive.reason_text/1`, which goes through `Report.format_reason/1`.

`where` is rendered like `session_died`:

- `<phase>`;
- `task-phase N "title"` for a chunk;
- `remediation attempt n`.

**Status line.** `SessionStatus` folds the `end` entry through `ConversationRows.outcome/1`. For
`status: "deadline"` with a non-empty `running`, the outcome text becomes
`deadline exceeded · last command still running for M min: <cmd>`. That uses the same
`DeadlineOutcome.minutes/1` and `shorten/1`, with M from `end.at − started_at`. The chip stays
the existing deadline chip.

## R8 — Telling the session its budget (US3)

**Decision.**

- A new prompt block, `priv/prompts/session_budget.md`, with `{{END_UTC}}` and `{{BUDGET_MIN}}`.
- It is appended **last** by `PhaseRequest.build/3`, `build_remediation/3` and `build_init/1`.
  Those three builders cover every session: phase, chunk, bugfix phase, describe, both
  remediations and init (FR-012).
- The deadline is the `deadline_ms` the builder already resolves (the chunk passes its scaled
  value).
- The end time is `now + deadline_ms`, rounded **down** to the minute, written
  `YYYY-MM-DD HH:MM UTC`. The budget is `div(deadline_ms, 60_000)`.
- `now` is a builder option (`:now`, default `DateTime.utc_now/0`), so tests pin it.

The request is built just before `PhaseSession.run/3` starts the clock, so the stated end time
is never later than the real one.

**Headless note (FR-013/FR-014).** `priv/prompts/headless_rule.md` loses
"pass an explicit long `timeout`". In its place:

- write or update the phase's report or artifact before starting any command expected to take
  more than about a third of the time left before the end time;
- never start a command that cannot finish before the end time;
- if you pass a `timeout`, keep it below the time left.

The budget block repeats only the last rule, so phases without the headless note (`specify`,
`clarify`, `plan`, `tasks`, `analyze`, `describe`, remediation) still get it.

**Shell caps unchanged (FR-018).** `ShellTimeouts.for_deadline/1` and the request env are
untouched.

## R9 — Early draft reports (FR-015) and the `analyze` exception

**Decision.**

- A new block, `priv/prompts/report_draft.md` (`{{REPORT_FILE}}`), is appended to the bugfix
  `assess`, `review`, `fix` and `test` prompts, naming that phase's report file
  (`BugDir.file/3`).
- `RunFeaturePhase.clear_reports/3` still clears this attempt's report before each session, so a
  retry starts clean.
- The deadline gate runs in `session_gate/3`, ahead of report parsing, so a draft left by a cut
  session is evidence and never a pass (US3 AS4).

**`analyze`.** `analyze` is read-only by contract (`priv/prompts/analyze.md`: "do not modify any
files"). Its report is its final JSON message, which a cut session can never deliver, and it
runs no long command. A file draft would break its read-only rule, so `analyze` gets **no**
draft block, only the budget block. FR-015 and US3 AS3 were amended at
`/speckit-analyze` to exclude `analyze`; plan.md Complexity Tracking records the decision.

## R10 — Harness capability check (US4)

**Static finding at the pinned SHA.**

- `Jido.Harness.Session.steer/3` exists.
- The ACP transport sends `_session/steering` only when the agent advertised steering
  (`steering: nil`, otherwise `{:error, :unsupported}` →
  `RequestValidator.unsupported(state, :steer)`).
- For the permission request: `Events` builds the `:permission` event from
  `approval_requested.payload["tool_call"]`. Q5 already records that it carries no `_meta`.
  Whether it carries `rawInput.command` has not been observed.

**Decision.**

- Two probes go into the opt-in `test/integration/harness_contract_test.exs`, next to Q1–Q5.
  They are written to the same observation JSON:
  - **Q6**: record the `rawInput` of the `approval_requested` tool call for a `Bash` command;
  - **Q7**: call `Session.steer/3` during a turn that is running a `sleep`, and record the reply
    and whether the text reached the model.
- The answers, with the observation, go to `docs/harness-contract.md` as Q6 and Q7.
- `lib/autonomous/harness.ex` is not changed, and no session message is sent outside the probe
  (FR-018).

The probe lives under `test/`, so the harness-boundary guard (`lib/` only) still holds.
