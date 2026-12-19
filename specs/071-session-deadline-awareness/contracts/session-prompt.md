# Contract: Deadline-aware session prompts (US3)

Covers: FR-012 to FR-015 and SC-003. Shell caps are unchanged (FR-018).

## 1. Budget block (every session)

`priv/prompts/session_budget.md`, appended **last** (after every other block, including resume,
clarify answers and background retry) by:

| Builder | Sessions |
|---|---|
| `PhaseRequest.build/3` | every sdd phase, every implement chunk (scoped), every bugfix phase, describe |
| `PhaseRequest.build_remediation/3` | pre-phase remediation and analyze auto-remediation |
| `PhaseRequest.build_init/1` | init (both attempts) |

Text, versioned with the file:

```text
---
Time budget: this session is stopped at {{END_UTC}} ({{BUDGET_MIN}} min from its start).
Plan your work so that it is finished, and its report or artifact written, before then.
Never start a command that cannot finish before {{END_UTC}}.
```

- `{{END_UTC}}` = `now + deadline_ms`, floored to the minute, `YYYY-MM-DD HH:MM UTC`.
- `{{BUDGET_MIN}}` = `div(deadline_ms, 60_000)`. A deadline under one minute (tests) renders
  `<1`.
- `deadline_ms` is the builder's resolved value: `opts[:deadline_ms] || Config.phase_timeout()`.
  `RunFeaturePhase`, `ChunkRunner` (scaled), the remediation actions and `Init.Session` already
  pass it.
- `:now` is an option (default `DateTime.utc_now/0`). Tests pin it.

## 2. Headless note (`priv/prompts/headless_rule.md`)

Replace the first bullet. Everything else is unchanged:

```text
- Run every command in the foreground.
- Before starting any command you expect to take more than about a third of the time left
  before the end time, write (or update) this phase's report or artifact first.
- Never start a command that cannot finish before the end time. If you pass a `timeout` on
  the {{tool:Bash}} call, keep it below the time left.
```

### 2a. Background-retry note (`PhaseRequest.append_background_retry/2`)

The inline retry note in `lib/autonomous/phase_request.ex` (appended when the previous session
for the step ended waiting on a backgrounded command) also says "explicit long `timeout`". Its
instruction sentence becomes:

```text
Run each of these in the foreground, and do not end your turn until it returns. If you pass a
`timeout`, keep it below the time left before the end time; if a command cannot finish before
then, write this step's report or artifact first.
```

The heading line and the command list (truncated at 200 characters each) are unchanged.

The words "explicit long `timeout`" no longer appear in any prompt (SC-003; guard: a prompt test
greps every rendered builder output, the background-retry note included).

## 3. Draft report block (bugfix report phases)

`priv/prompts/report_draft.md`, appended to `bug_prompt/6` for `assess`, `review`, `fix` and
`test`, before the headless note:

```text
Write a draft of `{{REPORT_FILE}}` early, before any long check, and update it after each
long check. If the session is stopped at its end time, the draft is what is left.
```

`{{REPORT_FILE}}` = `BugDir.file(feature, attempt, phase)`, the same file the phase's gate reads.

`analyze` gets no draft block: it is read-only and reports in its final message (research R9,
plan Complexity Tracking).

## 4. Prompts registry

`Prompts` `~w(...)` gains `session_budget` and `report_draft`. `PromptText` tool words apply as
for every prompt (`{{tool:Bash}}`).

## 5. Tests

- For each builder × a representative phase, scope and remediation: the rendered prompt ends with
  the budget block. With `now: ~U[2026-12-19 14:52:30Z]` and `deadline_ms: 3_000_000` it shows
  `2026-12-19 15:42 UTC` and `50 min`.
- Chunk: a scaled deadline (`Chunking.deadline_ms/2` > phase timeout) appears as the budget.
- Every rendered prompt: no `explicit long \`timeout\``; the headless note contains the
  one-third rule.
- Bugfix `assess`/`review`/`fix`/`test`: the draft block names the phase's report file. `analyze`
  has none.
- `ShellTimeouts.for_deadline/1` and `session_env/1` output are byte-identical to pre-071 (FR-018).
