# Implementation Plan: Harness contract v3

**Branch**: `065-harness-contract-v3` | **Date**: 2026-11-30 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/065-harness-contract-v3/spec.md`

## Summary

Replace the data-plane boundary (`jido_harness` v0.1 + `jido_claude` fork + `claude_agent_sdk`)
with `jido_harness` v3 at one `main` SHA, talking ACP to `claude-agent-acp`, with no change in
what a run does. First an opt-in integration test observes the real contract and answers the
spec's five questions (stop if Q1 or Q2 fails). Then one boundary module, `Autonomous.Harness`,
drives every session through the v3 **Session** API (a finite Run denies every Claude permission
request, research R2), answers permission requests itself (deny the four headless tools, grant
the rest), and translates v3 events into the vocabulary `PhaseResult` already folds, so every
gate keeps its logic. The deadline stays in `PhaseSession` and stops the session through the
harness; the fold task is the session owner. Recording moves from the SDK frame tap to
normalized events (conversation file format 3). The turn limit and tool lists go (setting
retired); shell limits travel as the request env; cost gains a "from tokens" source; the ACP
frame limit is set to 16 MiB. Hermetic tests drive a fake ACP agent.

**What this replaces (simplicity)**: removes three dependencies (`jido_claude` fork,
`claude_agent_sdk`, `external_runtime_transport`), `SdkProxy`, the env-marker side channel, the
`--settings` channel, `stop_linked_servers/1`'s transport knowledge, `@allowed_tools`, the
`implement_max_turns` setting, `FakeSdk` and ~25 inline SDK fakes. Adds: `Autonomous.Harness`
(+ two pure helpers `Events`, `Permission`), `SessionRequest`, conversation format 3 decoder,
`Cost` `:tokens` path with one price table, one fake ACP agent + helper. The adapter package and
a pin guard are added to the image.

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 (mise), Python ≥ 3.11 stdlib (fake ACP agent,
`target_file.py`), Dockerfile, POSIX `sh` (entrypoint step).

**Primary Dependencies**: `jido_harness` GitHub `main` @ `f810a4ca58e4aa8e783c309fc6a2721c6112f60d`
(brings hex `arbor_acp`/`arbor_rpc`, `zoi ~> 0.19`; vendored erlexec C++ port); `jido ~> 2.2`
gains `override: true`; npm `@agentclientprotocol/claude-agent-acp@0.70.0` in the image;
`@anthropic-ai/claude-code` pin unchanged.

**Storage**: Mnesia unchanged (schema v11); `cost_kind` gains the term `:tokens`; conversation
file format 3.

**Testing**: `mise exec -- mix test` (hermetic, fake ACP agent); `--include integration` for the
observation test and real-CLI tests (container); `scripts/container-smoke.sh` by hand.

**Target Platform**: Linux container (`scripts/autonomous`), host for dev/test.

**Project Type**: Elixir/OTP service (control plane + LiveView console) with a container wrapper.

**Performance Goals**: CLI death reported < 10 s (SC-003); zero agent processes 15 s after a
deadline stop (SC-002); recorder never blocks the session.

**Constraints**: pure logic never depends on a guessed contract (observation first); one module
names the harness; no store schema change; attachment limits unchanged for operators (6 MB per
file); default suite without CLI or network.

**Scale/Scope**: ~5 session sites, ~15 `lib/` modules touched (`PhaseRequest`, `PhaseSession`,
`PhaseResult`, `SessionExit`, `Cost`, `Config`, `ConversationRecorder`, `ConversationEntry`,
`ConversationFile`, web conversation modules, `RunDefaults`, `Init.Cli`/`Init.Session`,
`Describe`, actions), ~45 test files migrated, Dockerfile + entrypoint, `target_file.py`,
`docs/harness-contract.md` rewrite, other docs, constitution.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|-----------|--------|------|
| I. Pure core, isolated contracts | PASS | Observation before build (US1). One boundary module; translation and permission decision are pure, fixture-tested. `Pipeline`, `Release`, `Feature`, `Ledger` untouched. Text amended to name ACP (R14). |
| II. Fail loud at boundaries | PASS + AMEND | `implement_max_turns` refused on every surface (target file, `RunDefaults`, app env); old records load (R7). Old image without the adapter refused by the entrypoint. Unknown conversation format refused. List gains "a per-session turn limit". |
| III. Container-bounded execution | **AMEND** | Mechanism changes from `bypass_permissions` to orchestrator-answered permission requests (same outcome: full tool set, four headless tools excluded). No new privilege; publishing creds still never reach a session (env overlay inherits a node env they were already deleted from). |
| IV. Cost transparency; drain, don't kill | **AMEND** | Order reported → tokens × price → estimate, labelled on every surface. Drain unchanged; deadline kill is a session deadline, not a drain. |
| V. Human-in-the-loop | PASS | Clarify/analyze gates and `## NEEDS HUMAN` unchanged; verified by the LedgerLite dry run. |
| VI. Idiomatic Elixir/OTP | PASS | Fold stays a supervised `async_nolink` Task; session owner = that task; boundary returns tagged tuples; no blocking in GenServer callbacks (recorder `send/2`). |
| VII. Operator surfaces tell the truth | PASS | Cost label shown; signals no longer carried listed in the contract doc and not faked in the UI; `implement_max_turns` removed from Configuration rather than shown as in force. |
| Technology Stack | **AMEND** | Harness pinned to a `main` SHA, no per-provider packages, native build toolchain, adapter npm pin (R14). |
| Quality & Test Discipline | PASS | Real CLI only under `--include integration`; `warnings_as_errors` unchanged. |

Amendment → constitution **18.0.0** (MAJOR) with Sync Impact Report (FR-018).

Post-design re-check: PASS (same table; design adds no surface beyond the boundary).

## Project Structure

### Documentation (this feature)

```text
specs/065-harness-contract-v3/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── harness-boundary.md
│   ├── conversation-file-v3.md
│   └── fake-acp-agent.md
└── tasks.md            # /speckit-tasks
```

### Source Code (repository root)

```text
mix.exs, mix.lock                       # pin, drop fork/SDK, jido override
config/config.exs                       # :jido_harness frame limit, process_manager graces,
                                        # :autonomous model_prices; drop :jido_claude, implement_max_turns
config/runtime.exs                      # boot refusal for implement_max_turns (via RunDefaults/Config)
lib/autonomous/
├── harness.ex                          # NEW boundary (only module naming Jido.Harness)
├── harness/events.ex                   # NEW pure translation
├── harness/permission.ex               # NEW pure decision
├── session_request.ex                  # NEW struct
├── phase_request.ex                    # returns SessionRequest; drop permissions/max_turns/settings
├── phase_session.ex                    # owner + Harness.stop on deadline; drop stop_linked_servers
├── phase_result.ex                     # :stderr/:permission counted; tokens/1; final text from buffer
├── session_exit.ex                     # event-based classification
├── cost.ex                             # :tokens path, label/1
├── config.ex                           # acp_frame_bytes/0, model_price/1, attachment max derived
├── conversation*.ex, conversation_entry.ex, conversation_file.ex   # format 3
├── sdk_proxy.ex                        # DELETED
├── run_defaults.ex, web/run_defaults_view.ex                       # retire implement_max_turns
├── actions/{run_feature_phase,run_remediation,run_auto_remediation}.ex, describe.ex,
│   init/{cli,session}.ex               # call Harness.session/2
└── web/{conversation_class,conversation_rows,session_status,tool_summary}.ex, run_detail_live.ex
priv/prompts/                           # drop turn-limit sentence
scripts/target_file.py                  # refuse run.limits.implement_max_turns
Dockerfile, scripts/container-entrypoint.sh (acp_adapter step)
test/support/fake_acp/fake_acp_agent.py, test/support/fake_acp.ex   # NEW; fake_sdk.ex deleted
test/integration/harness_contract_test.exs                           # NEW observation
test/autonomous/{harness_boundary_guard,harness_request,acp_adapter_pin,harness_events,
                 harness_permission}_test.exs                         # NEW
docs/harness-contract.md (rewrite), docs/runbook.md, docs/enforcement.md, docs/container.md,
CLAUDE.md, .specify/memory/constitution.md
```

**Structure Decision**: single Elixir project, existing layout; the boundary lives in
`lib/autonomous/harness*.ex` beside the session modules it serves.

## Delivery order

1. Pin + image + fake-free observation test (US1). Gate: Q1, Q2 workable; contract doc rewritten.
   Then constitution 18.0.0 (T064), before any code that changes what Principles III and IV name.
2. Boundary (`Harness`, `Events`, `Permission`, `SessionRequest`), fake ACP agent, `PhaseSession`
   / `SessionExit` (US2, US3).
3. Recorder + format 3 + console (US4).
4. Retired turn limit, env delivery (US5); cost (US6); frame limit.
5. Test migration off `FakeSdk`; guards; delete `SdkProxy` and the fork.
6. Docs, one real LedgerLite run, smoke.

## Risks

- **Q1/Q2 negative** (no unattended path or no skill invocation): feature stops (spec assumption).
- **No per-class tokens** from claude-agent-acp (fixture shows context-window `size/used`): every
  non-reported figure is an estimate; recorded, not a blocker (R9).
- **Tool name absent** from ACP payloads: `kind` fallback; `outstanding_work?`/`stranded_background`
  need only call ids and Bash output, which the fallback covers (R4).
- **Precedence of target `.claude/settings.json` env** over shell limits: recorded limit; deadline
  stays the bound (R8).
- **`main` is moving**: SHA pin; bump re-runs the observation (spec assumption).

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Dependency on a non-Hex, non-tagged `main` commit | Only `main` has `:antigravity` (069) and the provider set; one pin for the stack | Tag `v3.0.0-rc.1` would force a second migration in 069 |
| `override: true` on `jido` | Harness declares `jido` as an optional git dep; Mix sees diverging specs | Dropping the hex `jido` would change the agent framework this tree depends on |
| Principle III names `bypass_permissions`; v3 replaces it with orchestrator-answered permission requests | The Claude provider refuses `approval_mode: :auto_approve` and a finite Run denies every permission request (R2) | Keeping the v0.1 pin keeps a contract whose adapter packages are archived upstream. Resolved by amendment 18.0.0 (T064), sequenced right after the US1 gate and before the boundary code |
| Principle IV prefers actual spend, else estimate; 065 adds a token × price tier between them | The v3 harness reports tokens without a cost field (R9) | Falling straight to the estimate hides a figure the system can compute. Resolved by amendment 18.0.0 (T064), before T057 |
| Technology Stack names the per-provider adapter packages | They were archived 2026-07-17; v3 carries the providers itself | Same as the first row. Resolved by amendment 18.0.0 (T064) |
