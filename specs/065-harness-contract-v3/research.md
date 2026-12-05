# Research: Harness contract v3 (065)

Sources: the current tree (coupling map of `lib/`, `config/`, `test/`), and a read-only clone of
`agentjido/jido_harness` `main` at `f810a4ca58e4aa8e783c309fc6a2721c6112f60d` (2026-11-25, latest
tag `v3.0.0-rc.1`). Upstream citations are `path:line` inside that clone. Nothing upstream was run.
Every point marked **observation** is a hypothesis from reading the code; User Story 1's opt-in
test settles it before anything depends on it (R13).

## R1. Pin and dependency set

- **Decision**: `{:jido_harness, github: "agentjido/jido_harness", ref: "f810a4c…"}` (full SHA in
  `mix.exs`), a `main` commit that carries `:antigravity` (`guides/providers.md:11-24`). Remove
  `jido_claude` (fork), and with it `claude_agent_sdk` 0.17.2, `external_runtime_transport` 0.1.0
  and hex `erlexec` 2.3.4 (all only transitive through the fork). New transitive hex deps:
  `arbor_acp ~> 1.0.0-rc.1` (locks rc.5) → `arbor_rpc`, `zoi ~> 0.19.0`.
- **`jido` conflict**: the harness declares `jido` as an optional git dep (`mix.exs:210-211`,
  `runtime: false`); this project declares hex `jido ~> 2.2`. Mix treats the two specs as
  diverged, so the top-level `jido` gains `override: true`. If `zoi` 0.19 collides with the
  version `jido`/`jido_action` lock, the conflict is resolved the same way and recorded in the
  contract document.
- **No name clash**: the harness vendors erlexec under renamed modules (`jido_harness_exec*.erl`,
  `vendor/erlexec/src`), so it never collides with a hex `erlexec`.
- **Elixir**: harness needs `~> 1.19`; the repo pins 1.20.2-otp-28. OK.
- **Alternatives**: tag `v3.0.0-rc.1` (rejected: no `:antigravity`, which feature 069 needs; one
  pin for the whole stack avoids a second migration); keep the fork (rejected: the provider
  packages are archived upstream).

## R2. Run API vs Session API — the session API is required

- **Finding**: a finite `Run` answers ACP `session/request_permission` by itself: approve only
  under `approval_mode: :auto_approve`, otherwise **deny** (`run/acp.ex:141-165`). The Claude
  provider accepts only `[:model, :provider_session_id, :mcp_config, :attachments]` beyond the
  manager fields (`adapters/claude.ex:33`, `run/request_resolver.ex:52-71`), so `:auto_approve` is
  refused and **every permission request of a finite Claude run is denied**.
- **Decision**: drive every session through `Jido.Harness.Session`: `start/3` with
  `owner: <fold task pid>`, `send_message/3` with the prompt (one turn), consume
  `Session.stream/2`, answer each `:approval_requested` with `Session.respond_approval/3`, end
  on the turn's terminal event, then `close/1`. This is the only path on which the orchestrator
  answers permission requests (FR-005).
- **Rationale**: `Session` surfaces `:approval_requested` with a `request_id` and the ACP
  `toolCall` (`transports/acp.ex:205-224`) and takes the answer by request id. `owner:` closes
  the session when the owner pid exits (`session.ex:24-35`, `session/worker.ex:393-412`), which
  is what US3 AS5 needs.
- **Alternatives**: finite `Run` (rejected: denies all); a container-private
  `~/.claude/settings.json` with `permissions.defaultMode = bypassPermissions` read by
  `claude-agent-acp` (rejected as primary: it is a settings file configuring session permissions,
  which feature 044/Principle III ruled out, and it could not deny the four headless tools by
  request). It stays the documented fallback only if the observation shows Claude raises no
  permission request at all (then nothing needs granting and the exclusion relies on the prompt
  rule — clarification 1).

## R3. One boundary module

- **Decision**: `Autonomous.Harness` (`lib/autonomous/harness.ex`) is the only module that names
  `Jido.Harness`. API in `contracts/harness-boundary.md`: `session/2` returns a lazy stream of
  normalized `Autonomous.SessionEvent` maps and runs the permission responder inside it;
  `stop/1` stops a session. Pure helpers it calls but that never name the library:
  `Autonomous.Harness.Events` (translation, R4) and `Autonomous.Harness.Permission` (decision,
  R5).
- **Guard**: `harness_boundary_guard_test` greps `lib/**/*.ex` for `Jido.Harness` and
  `ClaudeAgentSDK`/`Jido.Claude`; the only allowed hit is `lib/autonomous/harness.ex` (SC-006).
  `conversation_coverage_test`'s regex moves from `Jido\.Harness\.run(_request)?\(` to
  `Harness\.session\(`; its `@sites` list is unchanged in membership (5 sites: phase,
  remediation, auto-remediation, describe, init; implement chunks go through the phase site).
- **Removed**: `Autonomous.SdkProxy` (whole module), `config :jido_claude, sdk_module`, the
  `AUTONOMOUS_STDERR_COLLECTOR` / `AUTONOMOUS_CONVERSATION` env markers, `Init.Cli`'s
  `ensure_all_started(:jido_claude)` (becomes `:jido_harness`).

## R4. Event translation into the fold's vocabulary

The gates read `PhaseResult`, which folds `%{type, session_id, payload}` with string keys. The
translator keeps that vocabulary so `PhaseResult`, `BackgroundMarker`, `outstanding_work?/1` and
`stranded_background/1` stay unchanged in logic (FR-004). Mapping (exact table in
`contracts/harness-boundary.md`):

| v3 event (`transports/acp.ex:583-603`) | normalized |
|---|---|
| `:output_text_delta` `%{"text"}` | `:output_text_delta` (same) |
| `:thinking_delta` | `:thinking_delta` (same) |
| `:tool_call` (raw ACP map: `toolCallId`, `title`, `kind`, `rawInput`, `_meta`…) | `:tool_call` `%{"call_id", "name", "input"}` |
| `:tool_result` (ACP `tool_call_update`) with `status` `completed`/`failed` | `:tool_result` `%{"call_id", "output", "is_error"}`; non-terminal updates dropped |
| `:usage` | `:usage` `%{"input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "cost_usd"?}` — whatever is present |
| `:provider_event` `kind: "acp_log"`, `stream: "stderr"` | `:stderr` `%{"line"}` (new type; fold ignores it, collector/recorder read it) |
| turn terminal `:turn_completed` (stop reason) | `:session_completed` `%{"is_error" => false, "result" => <final text>, "stop_reason"}` |
| `:turn_failed`, `:session_failed`, handle DOWN | `:session_failed` `%{"error", "subtype" => "error_during_execution", "process" => diag}` |
| `:turn_interrupted` / cancel | `:session_failed` `%{"subtype" => "cancelled"}` |
| `:session_ready` | `:session_started` `%{"session_id", "model"}` |

- **Tool name** (`"name"`): ACP carries no normalized tool name. Order: `_meta.claudeCode.toolName`
  if present, else a `kind`→name map (`execute`→`Bash`, `read`→`Read`, `edit`→`Edit`, `search`→
  `Grep`, `fetch`→`WebFetch`, `think`/`other`→ the title's first word). **Observation Q5** records
  which one claude-agent-acp 0.70.0 sends; the map is the fallback only. **Observed (T015)**: `_meta.claudeCode.toolName` is present on tool events and **absent on the permission request** (`kind` + `title` only), so the `kind` map is needed for the permission decision. The `tool_call` event has empty `rawInput`; `input`/`output` come from the later `tool_result` merged by `toolCallId` (`rawOutput`, not the fenced `content`).
- **Bash output** (`"output"`): flatten `content[].content.text` (ACP `ToolCallContent`) and
  `rawOutput` when it is a string. `BackgroundMarker.parse/1` reads the four CLI wordings from
  it; **observation Q5** confirms the wording still arrives verbatim.
- **Final text**: `PhaseResult.final_text` today comes from `session_completed.result`; v3 has no
  result text in the terminal event, so the translator accumulates the turn's
  `output_text_delta` (bounded to the last 64 KiB, the same role `RunResult.text` plays upstream).
- **Rationale**: one pure translation table, tested by fixtures, keeps every gate's logic and
  tests intact; only the event source changes.

## R5. Permission responder

- **Decision**: pure `Harness.Permission.decide(tool_call) :: :approve | :deny`. Deny when the
  tool name (R4 rule) is one of `Agent Task ScheduleWakeup Monitor` (today's
  `@headless_disallowed`, moved here); approve everything else, including tools this project did
  not expect (edge case: the container is the boundary). The boundary answers with
  `%ApprovalResponse{decision:, scope: :once}` immediately, before reading the next event, so no
  request waits (`approval_timeout_ms` set to 30 s as a backstop only; on that timeout the
  harness denies, `session/worker.ex:364-371`).
- **Option selection**: `respond_approval(:approve)` picks an `allow_once` option by ACP kind
  (`transports/acp.ex:622-656`); `:deny` picks `reject_once`.
- **Recording**: each decision becomes a `:permission` conversation entry (tool, decision), so a
  denied `Agent` call is visible in the transcript.
- **Observation Q1** answers whether the four tools raise a request at all; if not, the contract
  document says the exclusion relies on the prompt rule alone (clarification 1).

## R6. Deadline, death, owner

- **Fold task stays**: `PhaseSession.reduce/2` keeps its `Task.Supervisor.async_nolink` under
  `Autonomous.SessionSup` and its `Task.yield(deadline)`. The fold task calls
  `Harness.session/2`, so the task pid is the session `owner`. A task that dies (or is shut
  down) closes the session through the owner monitor (US3 AS5).
- **Deadline**: on `yield` → `nil`, `PhaseSession` calls `Harness.stop(handle)` (`Session.kill/1`)
  then `Task.shutdown(task, :brutal_kill)`; `stop_linked_servers/1` and its
  `ExternalRuntimeTransport` knowledge are deleted. OS-process teardown is the harness's:
  SIGINT → SIGTERM → SIGKILL to the **process group** (`process/driver/erlexec.ex:14,44,72-81`;
  graces from `:process_manager` config, default 5 s each, `process/worker.ex:53-54`). The
  project sets `cancel_grace_ms: 3_000`, `term_grace_ms: 3_000` so the group is gone well inside
  SC-002's 15 s.
- **Harness timeouts unset**: `turn_runtime_timeout_ms`, `turn_idle_timeout_ms`,
  `session_idle_timeout_ms` stay `:infinity`; the deadline stays with the orchestrator (FR-006).
  The jido_action `default_timeout`/`default_max_retries` = 0 rule stays.
- **Call timeout**: `PhaseSession.call_timeout/1` = deadline + grace already; grace grows by the
  harness kill escalation (6 s) so the deadline always fires first (US3 AS2).
- **Session death**: classification moves from walking an exit term to the event stream.
  `SessionExit.classify/2` gains an event clause: a `:session_failed` (or `{:error, _}` from
  `Session.start/3`) **before** `:session_ready` ⇒ `:start_failed`; after ⇒ `:ended_early`.
  Excerpt = `payload["process"]["stderr"]` (4 KiB redacted tail, `arbor_acp_transport.ex:427-441`)
  else the collected `:stderr` lines, else `payload["error"]`. The generic term walk stays for a
  task that exits abnormally. Harness application not running ⇒ `Session.start` returns
  `{:error, _}` ⇒ `:start_failed` (edge case). ACP startup has its own 30 s ceiling
  (`session/adapters/acp.ex:7`); a CLI that exits during startup ends the port immediately, so
  SC-003 (< 10 s) holds; the hermetic test proves it with the fake's `exit_before_init`.
- **Drain**: unchanged — `Workers.drain_requested?/0` is consulted at session boundaries, never
  mid-session; nothing kills a worker.

## R7. Session request

- **Decision**: `PhaseRequest.build*/…` return `%Autonomous.SessionRequest{}` (own struct:
  `prompt`, `cwd`, `model`, `env`, `deadline_ms`, `phase`, `conversation`), never a harness
  struct. `Autonomous.Harness` maps it to the v3 session request: `cwd`, `model`, `env`,
  `env_mode: :overlay`, `approval_timeout_ms`, `max_result_bytes`. Removed from every request:
  `max_turns`, `allowed_tools`, `disallowed_tools`, `permission_mode`, `session_id`,
  `metadata["claude"]`, the `settings` JSON (FR-011). `@allowed_tools` is deleted (no list exists
  to send); `@headless_disallowed` moves to `Harness.Permission`.
- **Fresh session**: no `provider_session_id`, ever (US2 AS6).
- **Turn limit retired**: `implement_max_turns` (`Config`, `config/config.exs:167`,
  `run.limits.implement_max_turns` in `.autonomous.toml`, `RunDefaults`, `Web.RunDefaultsView`)
  is a setting the system no longer honours ⇒ refused on every surface (Principle II "retired
  settings"): `target_file.py check` violation naming the key and saying the chunk deadline
  bounds a chunk; `RunDefaults.decode/1` `InvalidError`; app env set at boot raises naming the
  key. Pre-065 stored settings that carry it load and render (as `budget_usd` did after 039),
  and nothing reinstates it. The implement prompt drops the sentence describing a turn limit
  (`phase_request.ex:357`), FR-011.
- **`:exhausted`**: `PhaseResult.exhausted?/1` keeps `"orchestrator_deadline"` and still matches
  `"error_max_turns"` so old conversations/outcomes classify and `Report.format_reason(:exhausted)`
  still renders (US5 AS4). No new session can produce `error_max_turns`.

## R8. Launch environment

- **Decision**: `SessionRequest.env` = `ShellTimeouts.for_deadline/1` + `PATH` from
  `SessionPath.prefixed/1`; delivered as the v3 request `env` overlay
  (`transports/acp.ex:697-708`). The `--settings` channel is gone (no fork). Publishing,
  declared-environment and run-defaults variables are already deleted from the OS env in
  `config/runtime.exs` before any port starts, so an overlay inherits none of them (FR-012;
  `session_env_inheritance_test` rewritten to read the env the fake ACP agent received).
- **Precedence loss**: `--settings` used to win over a target's `.claude/settings.json` `env`;
  the process env does not. **Observation Q4** records whether the shell limits take effect;
  if a target's settings file overrides them, the contract document records it as a known
  limit (the session deadline remains the hard bound).

## R9. Cost

- **Decision**: `Cost.for_phase/3(phase, result, model)` returns `{usd, kind}`, kind
  `:actual | :tokens | :estimate` (`:actual` kept as the stored value for "reported", so
  pre-065 records need no mapping):
  1. a reported cost > 0 in folded usage ⇒ `:actual`. **Observed (T015)**: the key is `usage.cost.amount` (USD), not `cost_usd`, and it appears on one `usage` event per turn (the last; earlier ones carry only `size`/`used`). Read `cost.amount` from the last usage event that has it; `cost_usd` stays accepted if a provider sends it. Cumulative-vs-per-update is not established (all observed sessions were single-turn): treat the figure as the turn's total and re-observe with a two-turn session before relying on multi-turn sessions;
  2. (**no input on claude-agent-acp 0.70.0**: no per-class token counts are reported, only context `used`/`size`; kept for providers that report tokens) token counts present and `Config.model_price(model)` configured ⇒ `:tokens`,
     usd = Σ tokens(class) × price(class) / 1_000_000;
  3. else `{Config.cost_estimate(phase), :estimate}`.
  `{:session_died, :start_failed, _}` keeps `{0.0, :actual}`. `describe_cost`
  (`feature_runner.ex:1270`) uses the same function.
- **Prices in one place**: `config :autonomous, model_prices: %{"opus" => %{input:, output:,
  cache_read:, cache_write:}, "sonnet" => …}` in `config/config.exs`, USD per million tokens,
  keyed by the routed model identifier, with a comment citing the published price page and the
  date read. Values are filled at implementation from that page (not guessed here). Tests use
  their own values.
- **Labels**: stored in the existing `cost_kind` / `CostEntry.kind` fields (terms; no schema
  change). `:actual` renders as **reported**, `:estimate` as **estimate**, new `:tokens`
  as **from tokens** (US6 AS4). One pure renderer `Cost.label/1`. Surfaces: Run Detail attempt
  cost cell (`data-cost-kind`), `Report` final report `spend:` line suffix listing the estimated
  and from-tokens shares, export (`kind` already exported), `init` `result.json`
  (`cost_source` per attempt).
- **Token counts recorded**: in the conversation file `:usage` entries (format 3) and summed into
  the `:end` entry; no Mnesia field (spec assumption: no store change).
- **Observation Q3**: the ACP fixture's usage is context-window `{"size","used"}`
  (`acp_provider_test.exs:261`), not per-class tokens. If claude-agent-acp sends only that, no
  phase can be costed from tokens and every non-reported figure is an estimate — the contract
  document says so and the `:tokens` path stays for providers that send classes (066–069).

## R10. Frame limit and attachments

- **Decision**: `config :jido_harness, acp_max_frame_bytes: 16_777_216` in `config/config.exs`
  (`arbor_acp_transport.ex:10-23`; default 1 MiB must not apply). `acp_max_buffer_bytes` keeps
  its default max(4 × frame, 4 MiB) = 64 MiB. `Config.session_max_line_bytes/0` is replaced by
  `Config.acp_frame_bytes/0` = `Application.fetch_env!(:jido_harness, :acp_max_frame_bytes)`.
  The attachment per-file limit derives from it: max = floor((frame − 512 KiB) / 2 × 3/4) =
  6_094_848; the default stays 6_000_000; `AUTONOMOUS_ATTACHMENT_MAX_FILE_BYTES` above the max is
  clamped to it (inversion of today's derivation, same operator-visible numbers, FR-014). A frame
  over the limit fails the session with `{:error, :frame_too_large}` (`frame_buffer.ex:24-37`);
  the translator renders it as `session_failed` naming the limit (edge case).
- **Base64 placeholder** (`ConversationEntry`, R8 of 047) still applies to format-3 entries.

## R11. Image

- **Decision**: `Dockerfile` `base` adds
  `ARG CLAUDE_AGENT_ACP_VERSION=0.70.0` and `npm install -g
  "@agentclientprotocol/claude-agent-acp@${CLAUDE_AGENT_ACP_VERSION}"` next to the CLI install.
  Guard `acp_adapter_pin_test` asserts the ARG equals the version in
  `deps/jido_harness/lib/jido_harness/adapters/claude.ex` (`ACPAgentSpec` pins it exactly,
  `acp_agent_spec.ex:49-55`). `CLAUDE_CODE_VERSION` stays (interactive use, and the observation
  records whether claude-agent-acp runs that binary or its bundled SDK CLI).
- **Native helper**: the harness's erlexec port is C++17 and `arbor_rpc` needs C17; both build at
  `mix compile` and need `make`, `g++`, the `erl_interface` headers. `build-essential` is
  already in `scripts/apt/base-packages`; the release build stage gains it if missing. CI
  runners have g++. No compiler ⇒ build fails at the compile step (edge case).
- **Old image**: entrypoint step `acp_adapter` (`command -v claude-agent-acp`, version check)
  dies naming the missing package before the console starts (edge case).

## R12. Hermetic fake ACP agent

- **Decision**: `test/support/fake_acp/fake_acp_agent.py` (Python ≥ 3.11 stdlib, own code; the
  upstream `fake_acp_cli.py` is not in the hex package and is read only for protocol shape).
  It speaks ACP JSON-RPC over stdio (`initialize`, `session/new`, `session/set_config_option`,
  `session/prompt`, `session/request_permission` outbound, `session/update` notifications) and
  plays a scenario file. `Autonomous.FakeAcp.configure/1` (test support) writes the scenario
  JSON and sets `config :jido_harness, :provider_config, %{claude: %{acp_path: <fake>, env:
  %{"AUTONOMOUS_FAKE_ACP_SCENARIO" => path}}}`; it records what it received (prompt, model, env,
  permission answers) to a sibling JSON for assertions. Scenario grammar:
  `contracts/fake-acp-agent.md`.
- **Migration**: `Autonomous.FakeSdk` and the ~25 inline `FakeSDK`/`CapturingSDK`/… modules are
  rewritten as scenarios; tests that already set global app env are `async: false` today, so a
  global `provider_config` changes nothing about isolation.
- **Default suite**: no real CLI, no network (SC-005). `session_env_inheritance_test`'s real
  `claude --version` call moves under `:integration`.

## R13. The observation (User Story 1)

- **Decision**: `test/integration/harness_contract_test.exs` (`@moduletag :integration`), run in
  the container with real credentials. Five tests, one per question, each failing with the
  question number in the message (US1 AS4):
  1. permission: a prompt that writes a file and runs `ls` completes with zero denied requests;
     a prompt asking to spawn `Agent` records either a denied request or none (records which).
  2. skill: prompt `/speckit-plan`-shaped call against a fixture skill in a tmp repo runs the
     skill (marker file written by the skill).
  3. usage: records the `:usage` payload keys, whether `cost_usd` appears, and that `opus` and
     `sonnet` are accepted by `session/set_config_option` (else records the accepted ids).
  4. shell limits: `BASH_MAX_TIMEOUT_MS=11000` in env; a `sleep 20` command reports the
     background marker in ~11 s.
  5. tool shape: the normalized `:tool_call`/`:tool_result` for `ls` carry name `Bash`, the
     command, the output; a forced stderr line reaches the `:stderr` event.
  The test writes its raw evidence (pin, CLI and adapter versions, event types seen) to
  `tmp/harness-contract-observation.json`, from which `docs/harness-contract.md` is rewritten.
- **Stop rule**: if Q1 or Q2 has no workable answer, the feature stops after this test and the
  document (US1 AS2); tasks are ordered so nothing else lands first.

## R14. Constitution amendment

- **I**: "jido_harness structs, the claude CLI surface" ⇒ "the harness library (jido_harness v3,
  Agent Client Protocol) and each provider's ACP surface", isolated in one module.
- **II**: retired-settings list gains "a per-session turn limit".
- **III**: "under `bypass_permissions`" ⇒ "every permission request a session raises is granted
  by the orchestrator, except the headless subagent, scheduling and background-watcher tools,
  which are denied"; launch env travels as the session request env (no inline settings).
- **IV**: cost source order: reported, then tokens × the configured per-model price, then the
  per-phase estimate; every figure labelled.
- **Technology Stack**: `jido_harness` pinned to a `main` SHA (not Hex), no per-provider
  packages; native helper needs a C/C++ toolchain at build; the provider's ACP adapter package
  pinned in the image.
- **Version**: MAJOR → 18.0.0 (Principle III's stated mechanism and Principle IV's measurement
  rule change; a setting is retired).
