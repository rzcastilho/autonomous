# Contract: conversation file format 3

Path, permissions and header shape are unchanged (feature 040): owner-only JSONL under
`<transcript_root>/conversations/<run>/<feature>/<id>.jsonl`, first line the header
`{"format":"speckit.conversation","version":3,…}`.

## Reading

- `ConversationFile.check_header/1` accepts `version ∈ {1, 2, 3}`; any other integer ⇒
  `{:error, {:unsupported_version, v}}` (Transcripts shows `unsupported format version v`).
- Formats 1 and 2 keep their decoder (`ConversationEntry` frame-derived entries). Format 3 is
  written by every session from this feature on.

## Entries (format 3)

Each line: `{"seq", "at", "kind", "body"}` as today. `kind` and `body` (string keys):

| kind | body | from normalized event |
|---|---|---|
| `start` | `session_id`, `model`, `phase`, `prompt` (masked, folded in UI) | `:session_started` + request |
| `text` | `text` (coalesced deltas per contiguous run) | `:output_text_delta` |
| `thinking` | `text` | `:thinking_delta` |
| `tool_call` | `call_id`, `name`, `input`, `title`, `kind` | `:tool_call` |
| `tool_result` | `call_id`, `output` (base64 blocks replaced by placeholder), `is_error`, `error` (when `is_error`) | `:tool_result` |
| `permission` | `call_id`, `name`, `decision` | `:permission` |
| `usage` | token fields present, `cost_usd` when present | `:usage` |
| `stderr` | `line` | `:stderr`, bounded by `StderrBound` head/tail (1,000 each), dropped-count notice before `end` |
| `end` | `status` (`completed`/`failed`/`cancelled`/`deadline`), `stop_reason`, `error`, `tokens` (summed), `cost_usd`, `cost_kind` | terminal event + accounting |
| `other` | `type`, `payload` | unknown event |

- Credentials are masked by `CredentialMask` (with `RegistryTokens`) before the write (FR-010).
- No longer carried (listed in `docs/harness-contract.md`, US4 AS6): `parent_tool_use_id`,
  per-message ids, `num_turns`, `duration_ms`, `system` subtypes (`thinking_tokens`
  estimates), partial-message stream events.

## Display

`ConversationClass`, `ConversationRows`, `ToolSummary`, `SessionStatus` gain format-3 clauses
for the kinds above (`permission` renders as a marker row; a denied one names the tool). The
status line reads model from `start`, tokens from `usage`, activity from the last
`tool_call`/`text`, outcome from `end`.
