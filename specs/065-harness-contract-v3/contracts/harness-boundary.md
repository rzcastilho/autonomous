# Contract: harness boundary (`Autonomous.Harness`)

The only module that names `Jido.Harness` (FR-003, SC-006). Every session-driving site calls
`session/2` inside `ConversationSite` and folds the returned stream with `PhaseSession.reduce/2`
(or `PhaseResult.reduce/1` for describe).

## API

```elixir
@spec session(SessionRequest.t(), keyword()) ::
        {:ok, handle :: Autonomous.Harness.Handle.t(), Enumerable.t(SessionEvent.t())}
        | {:error, {:session_died, :start_failed, excerpt :: String.t()}}

@spec stop(Autonomous.Harness.Handle.t()) :: :ok
```

- `session/2` must be called from the process that will fold the stream (the fold task). It
  calls `Jido.Harness.Session.start(:claude, v3_request, owner: self())`, then
  `send_message(id, prompt)`. Options: `:recorder` (pid; each normalized event and each
  permission decision is sent with a bare `send/2`, never awaited — FR-010), `:collector`
  (stderr collector pid, `WorkspaceTrust`).
- The stream is lazy. Enumerating it reads `Session.stream(id, cursor: n)`, translates each
  event (`Harness.Events.translate/2`), answers `:approval_requested` inline
  (`Harness.Permission.decide/1` → `Session.respond_approval(id, request_id, %ApprovalResponse{
  decision: d, scope: :once})`) before emitting anything else, and halts after the turn's terminal
  event, then calls `Session.close/1`.
- `stop/1` = `Session.kill/1`. Returns `:ok` even if the session already ended. OS process-group
  teardown is the harness's (SIGINT → SIGTERM → SIGKILL, graces 3 s each, configured under
  `:process_manager`).
- `{:error, _}` from `Session.start/3` (harness app down, unknown provider, refused field) is
  returned as `{:session_died, :start_failed, excerpt}`; it never raises into the caller.

## Request mapping (`SessionRequest` → v3 session request)

| `SessionRequest` | v3 field | note |
|---|---|---|
| `cwd` | `cwd` | worktree |
| `model` | `model` | routed id (`opus`/`sonnet`, or full ids from config if Q3 says so) |
| `env` | `env`, `env_mode: :overlay` | shell timeouts + `PATH` |
| — | `approval_timeout_ms: 30_000` | backstop; responder answers immediately |
| — | `max_result_bytes` | harness default |
| `prompt` | `send_message/3` input | |
| `deadline_ms` | not sent | orchestrator-owned (`PhaseSession`) |

Never set: `max_turns`, `allowed_tools`, `disallowed_tools`, `approval_mode`, `sandbox_mode`,
`system_prompt`, `provider_session_id`, `add_dirs`, `turn_*_timeout_ms`,
`session_idle_timeout_ms`. A unit test builds the v3 request for every phase and asserts the key
set.

## Normalized events (`Harness.Events.translate/2`, pure)

`translate(event, state) :: {[SessionEvent.t()], state}`. `state` carries `session_id`,
`ready?`, the bounded final-text buffer (last 64 KiB), the stderr lines seen.

| v3 `type` | condition | emitted `type` | `payload` (string keys) |
|---|---|---|---|
| `:session_ready` / `provider_event acp_session_ready` | first | `:session_started` | `session_id`, `model` |
| `:output_text_delta` | | `:output_text_delta` | `text` |
| `:thinking_delta` | | `:thinking_delta` | `text` |
| `:tool_call` | | `:tool_call` | `call_id` ← `toolCallId`; `name` ← R4 rule; `input` ← `rawInput` (map, `%{}` if absent); `title`, `kind` |
| `:tool_result` | `status` ∈ `completed`,`failed` | `:tool_result` | `call_id`; `output` ← flattened text content / string `rawOutput`; `is_error` ← `status == "failed"` |
| `:tool_result` | other status | — | dropped (a later update closes the call) |
| `:usage` | | `:usage` | `input_tokens`, `output_tokens`, `cache_read_input_tokens`, `cache_creation_input_tokens`, `cost_usd` — each only when present (**claude-agent-acp 0.70.0 sends none of the token keys; the cost is `raw["cost"]["amount"]`, USD, mapped to `cost_usd`; present on one usage event per turn**); plus `raw` (the ACP map) |
| `:provider_event` | `kind == "acp_log"`, `stream == "stderr"` | `:stderr` | `line` (one per line) |
| `:approval_requested` | | `:permission` | `call_id`, `name`, `decision` (`approve`/`deny`) |
| `:turn_completed` | | `:session_completed` | `is_error: false`, `result` ← buffer, `stop_reason` |
| `:turn_failed`, `:session_failed` | | `:session_failed` | `error`, `subtype: "error_during_execution"`, `process` (diag incl. `stderr`), `ready` (bool) |
| `:turn_interrupted`, `:session_cancelled` | | `:session_failed` | `subtype: "cancelled"` |
| any other | | — | dropped from the fold, still sent to the recorder as `:other` |

`session_id` on every emitted event = the harness session id.

## Permission decision (`Harness.Permission.decide/1`, pure)

- input: the ACP `toolCall` map of an `:approval_requested` payload.
- name rule (shared with `Events`): `_meta.claudeCode.toolName` → `kind` map → title's first word.
- `:deny` iff name ∈ `~w(Agent Task ScheduleWakeup Monitor)`; `:approve` otherwise.

## Session death (`SessionExit`)

| observed | kind | excerpt source (first non-empty) |
|---|---|---|
| `session/2` returns `{:error, _}` | `:start_failed` | `inspect(reason)` |
| `:session_failed` with `ready: false` | `:start_failed` | `process.stderr`, collected `:stderr`, `error` |
| `:session_failed` with `ready: true`, no deadline | `:ended_early` | same |
| fold task exits abnormally | `:start_failed`/`:ended_early` by `started?` | generic term walk (today) |

Excerpt capped at 2000 chars (today). Retry rules unchanged (`SessionRetry.once/2`).

## Guards

- `harness_boundary_guard_test`: `lib/**/*.ex` hits for `~r/Jido\.Harness|Jido\.Claude|ClaudeAgentSDK/`
  = `["lib/autonomous/harness.ex"]`.
- `conversation_coverage_test`: hits for `~r/Harness\.session\(/` = the 5 `@sites`, each file
  contains `ConversationSite.open`.
- `harness_request_test`: v3 request key set per phase (above).
