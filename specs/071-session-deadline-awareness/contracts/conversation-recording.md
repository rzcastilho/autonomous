# Contract: Tool-call input in recorded conversations (US1)

Covers: FR-001 to FR-006, SC-002 and SC-005. See also data-model.md, sections "`:tool_input`" and
"Conversation entries".

## 1. Translator (`Harness.Events`)

| ACP input | Normalized output |
|---|---|
| `tool_call` with `rawInput` `{}` | `:tool_call` with `"input" => %{}` (unchanged) |
| `tool_call` with non-empty `rawInput` | `:tool_call` with that input (unchanged); no `:tool_input` |
| non-terminal `tool_call_update` whose `rawInput` changes the merged input | `:tool_input` `%{"call_id", "input" => merged}` |
| non-terminal update that does not change it | nothing (unchanged) |
| terminal update (`completed`/`failed`) that changes it | `:tool_input`, then `:tool_result` with the merged `"input"` |
| terminal update that does not change it | `:tool_result` only (unchanged) |

Merge rule: `Map.merge(old, new)`, as `remember_input/3` does today. When the input is updated
several times, the last non-empty one wins (spec edge case).

## 2. Entries (`ConversationEntry.from_event/1`)

- `:tool_input` → one `tool_input` entry, `%{"call_id", "input" => strip_binary(input)}`.
- `:tool_call`, `:tool_result`: unchanged.

## 3. Recorder (`ConversationRecorder`)

- Every entry still goes mask → seq → window → append → broadcast (one path).
- `open_calls` is maintained as described in data-model.md.
- `close/4` puts `"running"` on the `end` body when `open_calls` is non-empty, for every outcome.
- Recording never changes a session's outcome. A recorder failure still marks the capture
  `partial`, as today.

## 4. Readers

- `ConversationFile`: version 3, unchanged. A pre-071 file has no `tool_input` and no `running`.
- `ConversationClass.classify/1`: `tool_input` → `:signal` (no row).
- `ConversationRows`:
  - a `tool_input` entry updates the call block with that `call_id`: `body` becomes the pretty
    input and `summary` becomes `ToolSummary.summary(name, input)`. The block is re-emitted
    under its key, exactly like the result pairing.
  - A `tool_input` whose call is not in view is ignored.
  - A call listed in the `end` entry's `running` is flagged **running at session end** (the
    existing `unfinished?` marker, labelled `running at end`). When its `tool_call` entry is out
    of view, it renders as one marker row from the `running` entry.
- `SessionStatus`: `tool_input` updates nothing but `last_seq`; the `end` fold is in
  contracts/deadline-reason.md section 4.

## 5. Masking and binary payloads (FR-003)

The input is masked by `CredentialMask.mask(body, pairs)` in `emit/2`, the same call that masks
tool output. A base64 `source` block anywhere in the input becomes the 047 text placeholder.

## 6. Tests (hermetic)

- `Harness.Events` unit tests: each table row in section 1.
- Recorder test using `FakeAcp` (the observed shape: empty `tool_call`, input on the update):
  - a completed call has a `tool_input` entry;
  - a call still running at a deadline (a `sleep_ms` step past a short deadline) appears in
    `end.running` with its input and `started_at`.
- Masking test: a registry token in a command is masked in both `tool_input` and
  `end.running`.
- Rows/status tests: the live entries and the decoded file give the same blocks;
  `Bash(<command>)` is rendered.
- Golden test: a committed pre-071 format-3 file renders byte-identically to before (FR-005).
