# Contract: Deadline end reason and its rendering (US2)

Covers: FR-007 to FR-011, SC-001 and SC-005. The terms are in data-model.md.

## 1. Capture (`PhaseSession`)

- `announce_events/3` forwards `:tool_call`, `:tool_input` and `:tool_result` to the parent
  with a monotonic millisecond stamp.
- `drain/2` folds them into `RunningCalls` on **every** exit path (ok, exit, cut), so the
  caller's mailbox never keeps them.
- On a cut: `PhaseResult.deadline_exceeded(partial, deadline_ms, RunningCalls.last(calls, now))`.
- The deadline still lives in `PhaseSession` only. `Harness.stop/1`, the 10 s grace and
  `call_timeout/1` are unchanged.

## 2. Gate placement

`Pipeline.session_gate/3` precedence after 071:

1. missing dependencies
2. branch drift
3. session death
4. **deadline** → `{:failed, {:deadline_exceeded, phase, d}}`
5. backgrounded command
6. outstanding work
7. other error → `{:failed, {phase, :error}}`
8. missing artifact

`Bugfix.next/3` row 0 calls `session_gate/3`, so it needs no change.

`Chunking.next/2` row 4: same condition and same position.
`{:stuck_task_phase, ref, limit}` becomes `{:deadline_exceeded, ref, Map.put(d, :no_progress, limit)}`
when `signals.deadline` is set. No other row reads `:deadline`.

Remediation: `{:deadline_exceeded, {:remediation, n}, d}` where `:remediation_failed` would have
been produced and the last signals carry `:deadline`. A session death still takes precedence.

Unchanged (FR-011): `PhaseStep.retry_reason/1`, `SessionRetry.once/2`, the drain rules (069),
and the status of each terminal cell.

## 3. Rendering (`DeadlineOutcome`, pure)

```text
describe({:deadline_exceeded, where, d}) =
  "<where> " <> phrase(d)                          # where as in session_died: phase atom,
                                                   # task-phase N "title", remediation attempt n
  <> (if d.no_progress, "; no progress in L consecutive sessions")

phrase(%{deadline_ms: ms, running: nil})
  = "deadline exceeded after #{minutes(ms)}"
phrase(%{deadline_ms: ms, running: %{command: c, running_ms: r}})
  = "deadline exceeded after #{minutes(ms)} (last command still running for #{minutes(r)}: #{shorten(c)})"

minutes(ms) = "<1 min" when ms < 60_000, else "#{div(ms, 60_000)} min"
shorten(c)  = first line of c, at most 120 chars; "…" appended when cut (more lines or longer)
describe(other) = nil
```

Example (r000020 shape):
`test deadline exceeded after 50 min (last command still running for 40 min: npx playwright test --project=chromium && npx playwright test --project=firefox)`

## 4. Surfaces

| Surface | Path |
|---|---|
| run report | `Report.format_reason/1` → `DeadlineOutcome.describe/1` |
| Run Detail (feature reason, run stopped reason, conversation ref) | `RunDetailLive.format_reason/1` chain gains `DeadlineOutcome.describe/1` after `BugfixOutcome` |
| Mission Control (parked banner) | `describe_reason/1` gains `DeadlineOutcome.describe/1` before the `inspect/1` fallback |
| Runs list | same as Mission Control |
| Escalations | `reason_text/1` (today `BugfixOutcome.describe/1 \|\| DeclaredCapabilityView.reason_line/1 \|\| format_value/1`, **not** `Report.format_reason/1`) gains `DeadlineOutcome.describe/1` before `format_value/1` |
| `Chunking.failure_sentence/1` | `DeadlineOutcome.describe/1` (the clause is exhaustive, no catch-all) |
| conversation status line (`/live`, Transcripts) | `ConversationRows.outcome/1` on `end` with `status: "deadline"` and a non-empty `running`: `deadline exceeded · last command still running for M min: <shorten(cmd)>`. M = `end.at − started_at` of the most recently started running call (most recent `started_at`); its command is `input["command"]` for `Bash`, else `ToolSummary.summary/2`. Empty input: no command clause |

All text is already masked (capture). The reason string is rendered as prose in the existing
reason elements; no new CSS token or component.

## 5. Back-compat (FR-010, SC-005)

- `{phase, :error}`, `{:stuck_task_phase, …}`, `:remediation_failed` and `:deadline_exceeded`
  (the conversation outcome) keep their renderers byte-for-byte.
- An `end` entry with `status: "deadline"` and no `running` renders as today
  (`deadline exceeded`).

## 6. Tests

- Pipeline table: the new row and its precedence against death, drift and backgrounded.
- Chunking table: row 4 with and without `:deadline`.
- `DeadlineOutcome` property-style cases: `<1 min`, an exact minute, a multi-line command, a
  command over 120 characters, `running: nil`.
- `PhaseSession` with `FakeAcp`:
  - a scenario whose shell step sleeps past a 1–2 s deadline gives
    `deadline.running.command` equal to the step's command and `running_ms > 0`;
  - with no call open, `running: nil`;
  - the mailbox is empty after `run/3` on every path.
- `FeatureRunner` end to end with `FakeAcp`: the terminal reason is `{:deadline_exceeded, :test, _}`
  for a bugfix `test` cut and `{:deadline_exceeded, :plan, _}` for an sdd phase. The status and
  retry count equal the pre-071 run.
- LiveView tests: Run Detail, Mission Control, Escalations and Transcripts show the sentence; a
  pre-071 fixture shows the old text.
