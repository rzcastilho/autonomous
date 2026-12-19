# Harness contract — observed (feature 065)

The contract between this orchestrator and the data plane: `jido_harness` v3 talking ACP to
`claude-agent-acp`, which drives the `claude` CLI. Everything below was **observed** by
`test/integration/harness_contract_test.exs` (opt-in, real CLI; raw evidence in
`tmp/harness-contract-observation.json`), not read from documentation. Re-run the test on every
bump of the harness pin, the adapter or the CLI, and re-write the affected answer here.

## Versions observed

| Component | Version |
|---|---|
| `jido_harness` | GitHub `main` @ `f810a4ca58e4aa8e783c309fc6a2721c6112f60d` (reports `3.0.0-rc.1`) |
| `claude-agent-acp` (npm `@agentclientprotocol/claude-agent-acp`) | 0.70.0 (the version the harness Claude profile pins; guard: `acp_adapter_pin_test`) |
| `claude` CLI | 2.1.332 (host run); 2.1.286 in the container run (the image pins `CLAUDE_CODE_VERSION`). Both runs gave the same Q1–Q5 answers |
| Elixir / OTP | 1.20.2 / 28.5.0.6 |

**Caveat on this first observation.** It ran on the operator host, not in the container (task
T013): the host `~/.claude` settings and hooks were in effect (a Bash command was rewritten to
`rtk ls`). Re-run it in the container (`quickstart.md` section 1) and amend any answer that
changes; none of the five answers below depends on a host setting except where noted.

## Dependency resolution

- `jido_claude`, `claude_agent_sdk`, `external_runtime_transport` and hex `erlexec` are gone. The
  fork does not compile against v3 (`Jido.Harness.Capabilities` has no `:cancellation?`).
- Every hex `jido`/`jido_signal` 2.x caps `zoi` at 0.18; the harness needs `~> 0.19`. Resolved
  with `{:zoi, "~> 0.19.0", override: true}` (locks 0.19.0) and `override: true` on `jido`.
- New transitive hex deps: `arbor_acp`, `arbor_rpc`. The harness builds a native process helper
  at `mix compile` (C++17, needs `g++`, `make`, `erl_interface` headers).
- `mix deps.get` on a host with a private CA needs `HEX_CACERTS_PATH` set to the CA bundle.

## Driving a session

Only the Session API lets the orchestrator answer permission requests (a finite `Run` denies
them; research R2). The sequence observed working:

1. `Jido.Harness.Session.start(:claude, request, owner: pid)` → `{:ok, session_id}`.
2. `Session.send_message(session_id, prompt)` → `{:ok, turn_id}`.
3. `{:ok, stream} = Session.stream(session_id)`; enumerate `%Jido.Harness.Event{}` (the stream
   ends only when the **session** is terminal, so stop on `:turn_completed`/`:turn_failed`).
4. Answer each `:approval_requested` with
   `Session.respond_approval(session_id, event.request_id, %{decision: :approve | :deny, scope: :once})`.
5. `Session.close(session_id)`.

**Finding: pass the answer as a plain map or `:approve`/`:deny`.** A built
`%Jido.Harness.ApprovalResponse{}` crashes the session worker
(`ApprovalResponse.new/1` calls `Map.new/1` on the struct; `Protocol.UndefinedError`).

Request fields used: `cwd`, `model`, `env`, `env_mode: :overlay`, `approval_timeout_ms`.
Accepted by the Claude profile beyond those: `provider_session_id`, `mcp_config`, `attachments`
(not used; sessions are always fresh).

## Event types seen

`session_started`, `session_ready` (payload `executable`, `maturity`, `protocol`, `source`; no
session id or model), `input_accepted`, `turn_started`, `output_text_delta` (`"text"`),
`tool_call`, `tool_result` (several per call), `usage` (several per turn), `approval_requested`,
`approval_resolved`, `provider_event` (5 per session), `turn_completed`, `session_idle`.

## Answers to the five questions

### Q1 — Can a session run unattended, and are the four headless tools excluded? — **workable, with a limit**

- **Permission requests are raised** for file writes and shell commands (`Write hello.txt` with
  `kind: "edit"`, `ls` with `kind: "execute"`). Approving each with `scope: :once` lets the turn
  complete with the files written. Zero denied requests.
- The `approval_requested` payload is `%{"tool_call" => tc, "options" => [...]}`. **`tc` carries
  no `_meta`**, so no tool name: only `title` (`"Write hello.txt"`) and `kind` (`edit`,
  `execute`). The permission decision therefore uses `kind`/`title`, not the tool name the tool
  events carry.
- **A subagent spawn raised no permission request at all**: the `Agent` call ran and returned.
  So the orchestrator **cannot deny `Agent`, `Task`, `ScheduleWakeup`, `Monitor` through the
  permission responder**; the exclusion relies on the prompt rule alone (spec clarification 1).
  The fixed-environment/headless prompt block stays the only control. Re-observe in the
  container, where no host settings can pre-approve it.

### Q2 — Is a project skill invoked from the session? — **yes**

A fixture skill under `.claude/skills/obs-marker/SKILL.md` was run by the prompt `/obs-marker`
(the marker file was written; one `Write` permission request was raised for it).

### Q3 — Usage, cost and model ids — **cost is reported; tokens are not**

- `opus` and `sonnet` are accepted as the request `model` (no full id needed).
- `usage` payload keys: `_meta`, `cost`, `size`, `used`. **`cost` is
  `%{"amount" => 0.27, "currency" => "USD"}`**: a reported figure (observed 0.27 USD for one
  trivial `opus` turn, 0.18 for `sonnet`). `size`/`used` are context-window counters. There are
  **no per-class token counts** and **no `cost_usd` key**. Several `usage` events arrive per
  turn; `cost` is present on **one** `usage` event per turn (the last; earlier ones carry only `size`/`used`). Whether `amount` is cumulative across turns is not established: every observed session was one turn. The harness check's `cost_usd_present: false` is the key name, not an absence of cost.
- Consequence for spec 065 US6: the "from tokens" tier has nothing to price on this provider.
  The reported tier must read `usage.cost.amount` (not `cost_usd`).
- The model the session reports is not in `session_ready`; no full model id appears in any event
  seen. Price lookup keys on `Config.model_id/1`, not on a reported id. `size` differed between
  `opus` (1 000 000) and `sonnet` (200 000) first samples, so it is not a model identifier.
- T015 re-check: the Q5 tool-name source (`_meta.claudeCode.toolName`, absent on the permission
  request) and the Q3 assumptions (R9) were amended in `research.md`, `contracts/harness-boundary.md`
  and `data-model.md`.

### Q4 — Do the shell limits travel in the request env? — **yes**

With `BASH_DEFAULT_TIMEOUT_MS=BASH_MAX_TIMEOUT_MS=11000` in the request `env` (overlay), `sleep
20` stopped at 11 s. It surfaced two ways across runs: the CLI's background marker (moved to
background) and a killed command (`Command timed out after 11s`, exit 143). Both prove the
limit is honoured; the background-marker gates (below) only fire for the first form. Not
observed: precedence against a target's `.claude/settings.json` `env`.

### Q5 — Tool call/result shape and stderr — **observed**

- The `tool_call` event arrives with **empty `rawInput`** and `title: "Terminal"`; the command
  (`rawInput.command`) and the title (`ls`) arrive on a later `tool_result`
  (`tool_call_update`). The translator must merge updates by `toolCallId`.
- **Tool name is carried**: `_meta.claudeCode.toolName` (`"Bash"`) on the tool events. The
  `kind` map (research R4) is only the fallback for the permission request, which has no `_meta`.
- `tool_result` events: three non-terminal updates, then one with `status: "completed"`,
  `rawOutput` (the output string) and `content[].content.text` (the output in a code fence).
  `_meta.claudeCode.toolResponse` has `stdout`, `stderr`, `interrupted`. Output for the gates
  should be taken from `rawOutput`, not the fenced `content` text.
- **stderr arrives** as `provider_event` with `"kind" => "acp_log"`, `"stream" => "stderr"`,
  `"data"` (a line, e.g. `[session/query] sessionId=… resume=none apiType=native`).

## Questions added by feature 071

Two more questions, recorded here for the next feature to decide from (remaining-time caps on
shell commands, or a wrap-up message to a running session). Nothing in `lib/` acts on either
answer (071 FR-018): `Harness`, `ShellTimeouts` and `Harness.Permission` are unchanged. Both are
probed by `test/integration/harness_contract_test.exs` (`Q6`, `Q7`; opt-in, real CLI, costs
money), which writes `q6` and `q7` into `tmp/harness-contract-observation.json`.

### Q6 — Is a shell command's input available when its permission is requested? — **workable with a limit**

**Yes, for a command that raises a request; read-only commands raise none.** For `touch q6.txt`
the `approval_requested` payload's `tool_call` was `kind: "execute"`, `title: "touch q6.txt"`,
`rawInput: {"command": "touch q6.txt", "description": "Create empty file q6.txt"}`, plus a
`toolCallId`. So the command is on the request itself, before it runs, and the later
`tool_result` updates for the same call repeat it (Q5). The permission responder can therefore
see the command string.

The limit: **`echo q6` and `ls` raised no request at all** (turn completed, `approval_request_count: 0`).
The CLI auto-allows read-only shell commands, so the responder never sees them. Q1's `Write`
did raise a request in the same run. Observed in the container with the host login mounted and
`settings.json` / `remote-settings.json` replaced by empty `{}` files (the host's
`permissions.defaultMode: "auto"` was ruled out as the cause: the same result held without it).
A remaining-time cap built on the permission request would cover mutating commands only.
This disagrees with Q1's host-run note that `ls` raised a request; in the container run (Q1's
`ls` included) only the `Write` did. The host run had the host's settings and hooks in effect
(see the caveat at the top), so treat the container result as the reference.

Probe note: the prompt is `touch q6.txt` because a read-only command cannot be probed (see above).

Static context only, never the answer: at the pinned harness SHA the permission event is built
from `approval_requested.payload["tool_call"]`; Q1 records that it carries no `_meta`, and Q5
that the *tool_call* event arrives with an empty `rawInput`. The request's `rawInput` differs
from the tool_call event's: it holds the command.

| Versions used | |
|---|---|
| `jido_harness` | GitHub `main` @ `f810a4ca58e4aa8e783c309fc6a2721c6112f60d` |
| `claude-agent-acp` | 0.70.0 |
| `claude` | 2.1.286 (container) |

### Q7 — Can a message be delivered to a session mid-turn? — **no**

**`Session.steer/3` is accepted but the model never acts on the message.** The probe prompted
`sleep 20; echo done` in the foreground and, on the first `tool_call`, called
`Jido.Harness.Session.steer(session_id, "reply STEERED when you can")`. It returned
`{:ok, "turn_…"}` (not `:unsupported`, not `:no_active_turn`), so the adapter advertises steering.
But `STEERED` never appeared in the output, before or after the command: the final text was
`FINISHED`, and the event stream shows one `turn_started` and one `turn_completed`, no second
turn. Identical in two runs, one with the host settings and one with the clean config
(`{}` settings files). Not observed: steering a turn that is not in a running tool call, or a
longer wait after the command ends. A wrap-up message to a running session cannot rely on this call.

Static context only, never the answer: `Session.steer/3` exists at the pinned SHA, and the ACP
transport sends `_session/steering` only when the agent advertised steering (`steering: nil`
otherwise); without it the call returns `{:error, :unsupported}`
(`RequestValidator.unsupported(state, :steer)`). The observed `{:ok, …}` shows it was advertised;
the missing effect is the adapter's or CLI's, not the harness's.

| Versions used | |
|---|---|
| `jido_harness` | GitHub `main` @ `f810a4ca58e4aa8e783c309fc6a2721c6112f60d` |
| `claude-agent-acp` | 0.70.0 |
| `claude` | 2.1.286 (container) |

## Signals no longer carried (conversation file format 3)

Raw CLI frames are gone; the recorded vocabulary is the normalized events above. Not available
any more: per-message `usage` tokens by class, the `result` frame's `total_cost_usd`/
`num_turns`/`subtype`, the model id from the init frame. Rendered as absent, not faked.

## Known limits

- Turn limit (`max_turns`) has no equivalent and is retired; the session deadline bounds a run.
- Tool allow/deny lists have no equivalent; see Q1.
- Inline `--settings` has no equivalent; shell limits travel as `env` (Q4).
- Per-class tokens are absent (Q3); every non-reported cost is an estimate on this provider.
- The agent inherits the OS environment the VM was **started** with; a `System.put_env/2` made
  after boot does not reach it (observed with the fake agent). The container's compose env is
  set before the VM starts, so declared variables reach every session. The request `env`
  overlay is read per session.
- A `false` value in `SessionRequest.env` unsets that variable in the agent process under
  `env_mode: :overlay` (feature 068, `SessionEnv`); a string value sets it.
- The launch `PATH` the agent receives equals the request's, minus the VM's own `erts-*/bin`
  directory.

## Disposition of the settings the contract cannot honour (feature 065, FR-011)

| Setting | Disposition |
|---|---|
| Turn limit (`implement_max_turns`, `run.limits.implement_max_turns`) | **Removed.** Refused on every surface, naming the key: `target_file.py check` and `RunDefaults.decode/1` return a violation saying a chunk is bounded by `run.limits.implement_chunk_timeout_per_task_min`; an app env `:implement_max_turns` aborts boot (`RunDefaults.boot!/0`). `Config.implement_max_turns/0` and the implement prompt sentence are gone. Old records still load: `Report.format_reason(:exhausted)` and `PhaseResult.exhausted?/1` still match `error_max_turns`. |
| Tool allow/deny lists (`@allowed_tools`, `@headless_disallowed`) | **Replaced.** No list is sent. `Agent Task ScheduleWakeup Monitor` are excluded by the permission responder where a request is raised and by the headless prompt rule where none is (Q1: a subagent spawn raises no request). |
| Inline `--settings` (shell timeouts) | **Moved to the request `env`** (`ShellTimeouts.for_deadline/1`, plus the prefixed `PATH`). Limit: precedence against a target's `.claude/settings.json` `env` is not observed (Q4); the session deadline remains the hard bound. |

## Background-wait findings (feature 032, `claude` 2.1.287)

**Re-check on every CLI bump** — all wording below is read from the pinned
binary and isolated in `Autonomous.BackgroundMarker`.

- **Built-in Bash cap.** The CLI runs a Bash call in the foreground for at most
  `BASH_MAX_TIMEOUT_MS` (built-in 600 000 ms = 10 min; default per call
  `BASH_DEFAULT_TIMEOUT_MS`, built-in 120 000 ms). A longer command is moved to
  the background and the turn goes on.
- **Four marker wordings** in the Bash tool result (case-sensitive):
  `Command did not complete within its Ns timeout and was moved to the background (ID: x)`,
  `Command was moved to the background (ID: x)`,
  `Command was manually backgrounded by user with ID: x.`,
  `Command running in background with ID: x` (`run_in_background: true`),
  plus `Output is being written to: <path>`. Headless, ending the turn ends the
  session, so a model "waiting" on such a command finishes with a success the
  command never earned. `PhaseResult.stranded_background/1` detects it.
- **Shell timeouts.** The orchestrator sets `BASH_DEFAULT_TIMEOUT_MS` /
  `BASH_MAX_TIMEOUT_MS` per session from its deadline (`ShellTimeouts`):
  max = min(45 min, d − 5 min), default = min(30 min, max); deadlines ≤ 10 min
  keep the built-ins. Delivered on the request `env` (065).
- **Precedence.** Since 065 there is no inline `--settings`: the timeouts travel only in the request `env`, and precedence against a target's `.claude/settings.json` `env` is not observed (Q4). The `jido_claude` fork this paragraph used to describe is gone.
- **`Monitor` tool.** A background watcher; excluded from every headless
  session (`@headless_disallowed`) alongside `Agent`, `Task`, `ScheduleWakeup`.



## Checks per harness (feature 066, research R8)

Every harness is described by `priv/harnesses/<name>.json` (field `checks`). A check that reads a
CLI's *wording* applies only to a harness that lists it; one that does not list it gets the
check's neutral value, never another harness's wording applied to its output. Checks that read
git state, artifacts or call ids apply to every harness.

| Check | Reads | Claude Code | A harness without it |
|---|---|---|---|
| `workspace_trust` (`WorkspaceTrust`) | stderr lines about an untrusted workspace | applies (warns only, feature 039) | no observation, nothing to warn about |
| `session_exit_stderr` (`SessionExit`) | the CLI's stderr after an early exit | applies: `{:session_died, …}` carries an excerpt | the death is still classified (`start_failed`/`ended_early`), with no excerpt |
| `stranded_background` (`PhaseResult.stranded_background/1`) | the CLI's wording for a command moved to the background | applies: `{:backgrounded_command, …}` | none stranded; `backgrounded_commands/1` still lists what ran in the background |
| branch drift (`BranchGuard`) | git branch after the session | all | all |
| incomplete session (`PhaseResult.outstanding_work?/1`) | tool call ids without a result | all | all |
| artifact substance (`ArtifactSubstance`) | `spec.md`, `plan.md`, `tasks.md` | all | all |
| missing dependencies (`NeedsHuman`) | `## NEEDS HUMAN` in `spec.md` | all | all |

Approval is the permission responder for every harness (`approval = "permission_responder"`);
the tools it refuses are the description's `headless_disallowed`, in the harness's own
vocabulary (`tools.native` maps its names to the canonical ones the console shows).
Credentials: `credentials.env` and `credentials.login_files`. `HarnessReadiness` checks them, and
that the CLI is installed, for every routed harness before a run starts (enforced in the
container; a warning on a host).

## Bug extension (feature 070)

Observed 2026-12-17 with `specify` 1.4.2, the `bug` extension 1.0.2, `claude` 2.1.286 and
`claude-agent-acp` 0.70.0 (`test/integration/bugfix_contract_test.exs`, run in the container on a
one-file Python target with a seeded bug).

- `specify extension add bug` installs `speckit-bug-{assess,fix,test}` under `.claude/skills/`,
  the names preflight requires.
- Each session wrote its report at `.specify/bugs/<slug>/` under the slug it was given, headless,
  with no question and no suffix.
- `assessment.md`: header bullets `Slug`, `Created`, `Source`, `Verdict: valid`, `Severity: high`;
  sections `Report`, `Symptom`, `Reproduction`, `Suspected Code Paths`, `Root Cause Hypothesis`,
  `Proposed Remediation`, `Risks & Considerations`, `Open Questions`.
- `fix.md`: `Status: applied`; `Deviations from Assessment` is an empty section when there are
  none. It ran without a `review.md` (the test skips review) and noted that under `Follow-ups`.
- `test.md`: `Result: verified`; the `Checks Performed` table names `Reproduction (post-fix)`,
  `New / updated tests`, `Regression suite` and `Lint / type-check` (`skipped` when the target has
  none, which does not block `verified`).
- `BugReport` parsed all three with no change.

