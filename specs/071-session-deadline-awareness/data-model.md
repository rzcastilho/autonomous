# Data Model: Session Deadline Awareness and Post-Mortem (071)

No Mnesia schema change. The store stays at **v13**. Reason terms are stored where reasons already
live (`speckit_feature_run.terminal_reason`, checkpoint `reason`, run `stopped_reason`), and every
`Store.Writer` write is already masked. The conversation file stays **format 3**, with additive
changes only (research R2).

## Normalized event `:tool_input` (new)

Emitted by `Harness.Events.translate/2`.

| Field | Type | Rule |
|---|---|---|
| `type` | `:tool_input` | |
| `session_id` | `String.t() \| nil` | as every event |
| `payload["call_id"]` | `String.t()` | the ACP `toolCallId` |
| `payload["input"]` | `map()` | the call's **merged** input so far, never empty |

It is emitted only when an update changes the merged input of a call to a different, non-empty
map. On a terminal update it comes before the `:tool_result`. `PhaseResult.reduce/1` ignores it
(the catch-all `reduce_type/3`). The terminal `:tool_result` keeps carrying `"input"` for the
gates (FR-006).

## Conversation entries (format 3, additive)

### `tool_input` (new kind)

```json
{"seq": 12, "at": "2026-12-19T15:02:11.204Z", "kind": "tool_input",
 "body": {"call_id": "toolu_01…", "input": {"command": "npx playwright test", "timeout": 600000}}}
```

- The input is passed through `strip_binary/1` (base64 placeholder) and then `CredentialMask`
  (FR-003).
- Classified **signal only** (no row of its own). It updates the owning call block's body and
  `Tool(summary)`.

### `end` (existing kind, optional new key)

```json
{"kind": "end", "body": {"outcome": "deadline_exceeded", "status": "deadline", "...": "...",
  "running": [{"call_id": "toolu_01…", "name": "Bash",
               "input": {"command": "npx playwright test"},
               "started_at": "2026-12-19T14:22:40.118Z"}]}}
```

- `running` is present only when at least one call had no result when the session ended. That
  holds for every outcome.
- It is ordered by `started_at`, ascending.
- `started_at` is the `at` of the call's `tool_call` entry.

## Recorder state (in-process, not persisted)

`ConversationRecorder` gains
`open_calls :: %{call_id => %{name, input, started_at}}`:

- set on `tool_call`;
- input replaced on `tool_input`;
- removed on `tool_result`;
- read at `close/4`.

## `Autonomous.RunningCalls` (new, pure)

The orchestrator-side view of the open calls, built in `PhaseSession` from the forwarded tool
events (research R4).

| Function | Spec |
|---|---|
| `new/0` | `t()` |
| `put/3` | `(t(), event, at_ms :: integer()) :: t()`: `:tool_call` opens (name, input, `at_ms`), `:tool_input` replaces the input, `:tool_result` closes |
| `last/2` | `(t(), now_ms) :: running() \| nil`, the most recently opened call still open; `nil` when there is none or its input is empty |

`running() :: %{name: String.t(), command: String.t(), running_ms: non_neg_integer()}`. The
`command` is the masked `input["command"]` for `Bash`, otherwise
`ToolSummary.summary(name, input)`, masked.

## `PhaseResult` (one new field)

| Field | Type | Default |
|---|---|---|
| `deadline` | `nil \| deadline()` | `nil` |

`deadline() :: %{deadline_ms: pos_integer(), running: running() | nil}`

- Set only by `PhaseResult.deadline_exceeded/3`, the old `/2` with a `running` argument.
- `error: {:deadline_exceeded, ms}`, `subtype: "orchestrator_deadline"`, `exhausted?/1` and
  `deadline_exceeded?/1` keep their values.
- `put_deadline/2` adds `deadline: d` to a signals map when the field is set.

## Gate signal `:deadline` (new)

On `Pipeline.signals()` and `Chunking.signals()`: `optional(:deadline) => deadline()`.

## Deadline end reason (new terms)

| Term | Produced by | When |
|---|---|---|
| `{:deadline_exceeded, phase, d}` | `Pipeline.session_gate/3` | a phase session (sdd or bugfix) cut at its deadline, after the drift, missing-dependency and session-death checks |
| `{:deadline_exceeded, %TaskPhaseRef{}, d}` | `Chunking.next/2` row 4 | a no-progress streak reached the limit and the last chunk session was cut; `d` carries `no_progress: limit` |
| `{:deadline_exceeded, {:remediation, n}, d}` | `AnalyzeRunner`, `FeatureRunner` | a remediation session failed by deadline |

`d :: %{deadline_ms: pos_integer(), running: running() | nil, optional(:no_progress) => pos_integer()}`

- Terminal status, retry and escalation are unchanged (FR-011): every one of these was already
  `:failed` with `{phase, :error}`, `{:stuck_task_phase, …}` or `:remediation_failed`.
- A record written before 071 keeps its old term and renders as before (FR-010).

## Session time budget (prompt only)

| Field | Source | Rendering |
|---|---|---|
| end time | `now + deadline_ms`, floored to the minute | `2026-12-19 15:42 UTC` |
| budget | `div(deadline_ms, 60_000)` | `50 min` |

Computed in `PhaseRequest` from the `deadline_ms` the builder already resolves. It is not stored.

## State transitions

None new. The feature lifecycle, `Pipeline.next/3`, `Bugfix.next/3`, `Chunking.next/2` and
`Remediation.next/2` keep their rows and their order. Only the reason payload of three existing
terminal cells changes.
