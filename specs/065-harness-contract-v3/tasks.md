# Tasks: Harness contract v3

**Input**: `specs/065-harness-contract-v3/` (spec.md, plan.md, research.md, data-model.md, contracts/, quickstart.md)

**Prerequisites**: plan.md, spec.md. Run every Elixir command through `mise exec --`.

**Tests**: Requested by the spec (FR-002, FR-003, FR-015, FR-016, SC-004..SC-006): guard tests, fixture tests for the pure helpers, fake-ACP-driven session tests, and the opt-in observation test.

**Organization**: by user story. **Hard gate**: US1 (observation) lands first; if Q1 or Q2 has no workable answer, STOP after T014 and build nothing else (spec US1 AS2, plan "Delivery order").

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- Citation rule: a constrained field is cited as `data-model.md` `Entity.field`; constraints are not restated except where a task narrows them.

---

## Phase 1: Setup (pin, dependencies, image)

**Purpose**: Get the v3 harness compiling and the adapter into the image, before any observation.

- [X] T001 Pin `{:jido_harness, github: "agentjido/jido_harness", ref: "f810a4ca58e4aa8e783c309fc6a2721c6112f60d"}` in `mix.exs`, add `override: true` to the top-level `jido` dep, and keep `jido_claude` temporarily only if needed to compile until T046 (research R1)
- [X] T002 Run `mise exec -- mix deps.get` and `mise exec -- mix compile`; resolve any `zoi`/`jido` version conflict by override and record the resolution in a note for `docs/harness-contract.md` (`mix.lock`)
- [X] T003 [P] Add `ARG CLAUDE_AGENT_ACP_VERSION=0.70.0` and `npm install -g "@agentclientprotocol/claude-agent-acp@${CLAUDE_AGENT_ACP_VERSION}"` next to the CLI install in `Dockerfile`; confirm the release build stage has `build-essential` (research R11)
- [X] T004 [P] Add `scripts/container-entrypoint.sh` step `acp_adapter` (`command -v claude-agent-acp` plus version check; die naming the missing package) and its smoke hook in `scripts/container-smoke.sh`; add `claude-agent-acp` to the `present` group of `scripts/ci/image-runtime-check.sh` (the `for x in git gh claude node python3 ssh` loop and its `emit present ok` line) so CI proves the adapter in every image, including the published minimal base; update `image_runtime_check_cli_test` and `ci_bake_guard_test` if they assert that list (FR-015)
- [X] T005 [P] Add `test/autonomous/acp_adapter_pin_test.exs`: asserts the `Dockerfile` `CLAUDE_AGENT_ACP_VERSION` equals the version pinned in the harness Claude adapter source (path confirmed in T002; expected `deps/jido_harness/lib/jido_harness/adapters/claude.ex`) (FR-015)
- [X] T006 [P] In `config/config.exs` set `config :jido_harness, acp_max_frame_bytes: 16_777_216` and `:process_manager` `cancel_grace_ms: 3_000, term_grace_ms: 3_000`; leave `turn_runtime_timeout_ms`, `turn_idle_timeout_ms`, `session_idle_timeout_ms` unset (data-model.md "Configuration"; FR-014)

**Implementation notes (T001/T002)**: `jido_claude` could not stay: it does not compile against v3 (`Jido.Harness.Capabilities` has no `:cancellation?`), so it was removed in T001 (with `claude_agent_sdk`, `external_runtime_transport`, hex `erlexec` via `deps.unlock --unused`) and `config :jido_claude` / `providers: %{claude: Jido.Claude.Adapter}` left `config/config.exs`. Every hex `jido`/`jido_signal` 2.x caps `zoi` at 0.18 while the harness needs `~> 0.19`; resolved with `{:zoi, "~> 0.19.0", override: true}` (locks 0.19.0) plus `override: true` on `jido`. On this host `mix deps.get` needs `HEX_CACERTS_PATH=/etc/ssl/certs/ca-certificates.crt` (Hex TLS `Unknown CA` otherwise). `mix compile` passes only with `--no-warnings-as-errors` until T026 replaces the five `Jido.Harness.run_request/3` call sites; the test env does not compile until `test/support/fake_sdk.ex` is migrated (T008/T009, T060).

**Checkpoint**: v3 harness compiles, image has the adapter, frame limit configured. Only what the observation needs is built.

---

## Phase 2: User Story 1 - The new contract is observed before anything is built on it (Priority: P1) 🎯 MVP / GATE

**Goal**: A real Claude session through the v3 harness is observed; `docs/harness-contract.md` is rewritten from it; five questions answered with evidence.

**Independent Test**: `mise exec -- mix test --include integration test/integration/harness_contract_test.exs` (real CLI, container) passes and writes `tmp/harness-contract-observation.json`; the rewritten document answers all five questions with versions.

### Implementation for User Story 1

- [X] T011 [US1] Create `test/integration/harness_contract_test.exs` (`@moduletag :integration`, may call `Jido.Harness.Session` directly since the guard covers `lib/` only) with five tests, each failing with its question number: Q1 permission (write a file + `ls` with zero denied requests; spawn-`Agent` prompt records denied-or-none), Q2 skill invocation (fixture skill in a tmp repo writes a marker), Q3 usage keys / `cost_usd` presence / `opus` + `sonnet` accepted by `session/set_config_option`, Q4 `BASH_MAX_TIMEOUT_MS=11000` with `sleep 20` reporting the background marker, Q5 tool call/result shape for `ls` (name, command, output) and a stderr line reaching the event stream (research R13)
- [X] T012 [US1] Make the test write raw evidence (pin, CLI version, `claude-agent-acp` version, event types seen, the five answers) to `tmp/harness-contract-observation.json`
- [X] T013 [US1] Run the test in the container per `quickstart.md` §1 (`scripts/autonomous build`, `shell`, then the mix command) and capture the evidence file. Run 2026-12-01 in the dev image with the host login mounted (`compose run dev test --include integration test/integration/harness_contract_test.exs`, since `shell` is interactive and `test` does not mount the login): 6 passed in 46 s; CLI 2.1.286, `claude-agent-acp` 0.70.0, same answers as the host run; evidence in `tmp/harness-contract-observation.json` (gitignored)
- [X] T014 [US1] Rewrite `docs/harness-contract.md` from the evidence: pin and dep resolution (T002), accepted request fields, event types, answers to Q1–Q5 each with versions, signals no longer carried (conversation-file-v3 list), known limits (settings-env precedence, per-class tokens if absent). **GATE**: if Q1 or Q2 is not workable, record the reason and STOP here (US1 AS1–AS3)
- [X] T015 [US1] Re-check Q3/Q5 answers against research R4/R9 assumptions; if the tool-name source or model ids differ, amend `contracts/harness-boundary.md` and `research.md` R4 before Phase 4. Record in the contract document whether the aliases `opus`/`sonnet` are accepted and which full model id the session reports (input to T024 and T056)
- [X] T064 [US1] Amend `.specify/memory/constitution.md` to **18.0.0** per research R14 (Principles I, II, III, IV, Technology Stack) with a Sync Impact Report (FR-018), using the Q1 answer for the Principle III mechanism (permission responder or prompt rule). Lands before any boundary code (T023, T024, T057), so no intermediate commit contradicts the constitution

**Checkpoint**: contract observed and documented; Q1 and Q2 workable; constitution amended. Proceed.

---

## Phase 3: Foundational (blocking prerequisites)

**Purpose**: Attachment limit derivation and the fake ACP agent every later story's tests rely on. Starts only after US1's gate passes (spec US1 AS2: nothing else is built if the gate fails).

- [X] T007 [P] Add `Config.acp_frame_bytes/0` in `lib/autonomous/config.ex` reading `:jido_harness, :acp_max_frame_bytes`; replace `Config.session_max_line_bytes/0` and derive the attachment per-file max as `floor((frame − 512 KiB) / 2 × 3/4)` in `lib/autonomous/attachments/limits.ex`, default stays 6_000_000, env value above max is clamped (research R10, FR-014); update `test/autonomous/attachments/limits_test.exs`
- [X] T008 Create `test/support/fake_acp/fake_acp_agent.py` (stdlib, executable) implementing the protocol subset and scenario grammar of `contracts/fake-acp-agent.md`, including `exit_before_init`, `exit_after_steps`, `stall`, `frame_bytes`, `meta: false`, `write_file`, and `<scenario>.received.json` recording
- [X] T009 Create `test/support/fake_acp.ex` (`Autonomous.FakeAcp`: `configure/1`, `reset/0`, `received/0`, named `scenario/1` builders `:default :backgrounded :stranded :untrusted :died_at_start :died_mid :stall :priced_tokens :reported_cost`) setting `:jido_harness, :provider_config` for `:claude` (contracts/fake-acp-agent.md "Helper")
- [X] T010 [P] Add `test/autonomous/fake_acp_agent_test.exs`: python-level smoke that each scenario key produces the documented behavior (exit codes, stderr, received.json shape)

**Checkpoint**: fake agent exists; attachment limits derive from the frame limit.

---

## Phase 4: User Story 2 - A run behaves as it does today (Priority: P1)

**Goal**: Every session-driving site runs through one boundary module; gates read the same signals; permission requests are answered by the orchestrator.

**Independent Test**: hermetic LedgerLite dry run through the fake ACP agent gives the same terminal statuses (clarify trap `:escalated`, constitution Critical `:halted`); `harness_boundary_guard_test` and `harness_request_test` pass.

### Tests for User Story 2

- [X] T016 [P] [US2] `test/autonomous/harness_events_test.exs`: fixture table for every row of `contracts/harness-boundary.md` "Normalized events", including tool-name rule (`_meta` then `kind` fallback), non-terminal `tool_result` dropped, final-text buffer bounded to 64 KiB
- [X] T017 [P] [US2] `test/autonomous/harness_permission_test.exs`: `decide/1` denies `Agent Task ScheduleWakeup Monitor`, approves everything else including unknown tools, uses the same name rule as `Events`
- [X] T018 [P] [US2] `test/autonomous/harness_request_test.exs`: builds the v3 session request for every phase (incl. `:init`, `:describe`) and asserts the exact key set; asserts none of `max_turns allowed_tools disallowed_tools approval_mode sandbox_mode system_prompt provider_session_id add_dirs turn_*_timeout_ms session_idle_timeout_ms` (FR-011)
- [X] T019 [P] [US2] `test/autonomous/harness_boundary_guard_test.exs`: `lib/**/*.ex` hits for `~r/Jido\.Harness|Jido\.Claude|ClaudeAgentSDK/` equal `["lib/autonomous/harness.ex"]` (FR-003, SC-006)

### Implementation for User Story 2

- [X] T020 [P] [US2] Create `lib/autonomous/session_request.ex` (`Autonomous.SessionRequest`) with fields per `data-model.md` `SessionRequest.prompt` (non-empty), `SessionRequest.cwd`, `SessionRequest.model`, `SessionRequest.env`, `SessionRequest.deadline_ms`, `SessionRequest.phase`; no turn limit/tool list/permission/session/settings field
- [X] T021 [P] [US2] Create `lib/autonomous/harness/permission.ex` (pure `decide/1`, `@headless_disallowed` moved here from `phase_request.ex`) per research R5
- [X] T022 [P] [US2] Create `lib/autonomous/harness/events.ex` (pure `translate/2` with state `session_id`, `ready?`, bounded final-text buffer, stderr lines) per `contracts/harness-boundary.md`
- [X] T023 [US2] Create `lib/autonomous/harness.ex` (`session/2`, `stop/1`, `Harness.Handle`): `Session.start(:claude, req, owner: self())`, `send_message`, lazy stream translating via `Events`, inline `respond_approval` via `Permission` (`scope: :once`), `approval_timeout_ms: 30_000`, `env_mode: :overlay`, `Session.close/1` after terminal event, `{:error,_}` → `{:session_died, :start_failed, excerpt}`; `:recorder`/`:collector` options use bare `send/2` (depends on T020–T022)
- [X] T024 [US2] Rewrite `lib/autonomous/phase_request.ex` to return `%SessionRequest{}` from `build/3`, `build_remediation/3`, `build_init/1` and the describe builder; delete `@allowed_tools`, `permission_mode`, `max_turns`, `metadata["claude"]`, `--settings` JSON and env markers; `model` per `data-model.md` `SessionRequest.model`: `Config.model_for/1`, and when T015 recorded that aliases are refused, add `Config.model_id/1` (alias → full id, configured in one place in `config/config.exs`) and pass its result, with a test in `phase_request_test.exs`; `env` = `ShellTimeouts.for_deadline/1` ∪ `SessionPath.prefixed/1` `PATH`, never publishing/declared-env/run-defaults variables (`data-model.md` `SessionRequest.env`)
- [X] T025 [US2] Update `lib/autonomous/phase_result.ex`: fold `:stderr` and `:permission` (counted, ignored by gates), add `tokens/1` summing `:usage` into `%{input, output, cache_read, cache_write}`, final text from the translator buffer, `exhausted?/1` keeps `"orchestrator_deadline"` and old `"error_max_turns"`; keep `outstanding_work?/1` and `stranded_background/1` logic unchanged
- [X] T026 [US2] Switch session-driving call sites to `Harness.session/2`: `lib/autonomous/actions/run_feature_phase.ex`, `run_remediation.ex`, `run_auto_remediation.ex`, `lib/autonomous/describe.ex`, `lib/autonomous/init/session.ex`; `Init.Cli` starts `:jido_harness` instead of `:jido_claude`; update the `conversation_coverage_test` regex to `Harness\.session\(` with the same 5 `@sites`
- [X] T027 [US2] Migrate `test/autonomous/phase_request_test.exs` and the tests that assert permission/tool-list/settings on requests to the new `SessionRequest`
- [X] T028 [US2] Migrate the gate tests (incomplete-session, branch-drift, backgrounded command, fresh-session-on-resume/retry) off `FakeSdk` onto `FakeAcp` scenarios (`:backgrounded`, `:stranded`, `:untrusted`)
- [X] T029 [US2] Add the hermetic LedgerLite dry run through `FakeAcp` in `test/autonomous/ledgerlite_dry_run_test.exs` (migrate existing) asserting per-feature terminal statuses unchanged: clarify trap `:escalated`, constitution Critical `:halted` (SC-001 part 1)

**Implementation notes (Phase 4)**:

- `PhaseSession.run/3` starts the session **inside** the fold Task (the Task is the owner, T035's premise), so the five sites call `PhaseSession.run(request, deadline, ConversationSite.session_opts(capture, collector))` instead of `Harness.session/2` directly; `Harness.session/2` is what `run/3` calls. The `conversation_coverage_test` regex is `PhaseSession\.run\(` with the same 5 `@sites`. A start failure is now a `PhaseResult` with `error: {:session_died, :start_failed, excerpt}`, so the five `{:error, reason}` branches are gone. Describe gained a deadline (`request.deadline_ms`).
- Pulled forward from Phases 5/6 because Phase 4 cannot run without them: the event clause of `SessionExit` (`classify_failure/2`), `PhaseSession`'s handle-based deadline stop and owner watcher, and deleting `SdkProxy` (+ its test). `stop_linked_servers/1` is gone. T034/T035 stay open: their tests (T030–T033) are not written, and `call_timeout/1` grace is unchanged.
- `Events` emits a non-contract payload key `"fatal"` on `:session_failed`: true for the harness `:session_failed`, and for a `:turn_failed` carrying `process` diagnostics (observed when the agent exits mid-turn). Only fatal failures fold to `{:session_died, ...}`; a plain failed turn stays an error result that `PhaseResult.transient?/1` can retry by text, as before.
- `Harness.v3_request/1` sends `Path.expand(cwd)`: a relative cwd (`Config.repo/0` defaults to ".") makes the agent exit at start.
- **Finding for T031 (SC-003)**: when the agent exits before ready, `Session.send_message` answers `{:error, :closed}` and the session's replay holds only `session_failed` with `"ACP process failed"`; the agent's stderr is not in any event or diagnostic. `Harness` reads the replay back and uses it if it has stderr, but today the excerpt is `"ACP process failed"`, not the CLI's own words. `phase_step_test` asserts that text.
- Finding: the v3 harness redacts known secret values in agent output (`[REDACTED]`) before the orchestrator sees them (`init/session_test`).
- Test support: `FakeAcp.use/2`, `prompts/0`, `last_prompt/0`, `last_env/0`; fake agent gained top-level `rules` (prompt-match overrides), step `phase_artifacts`, and `prompt_error` (contracts/fake-acp-agent.md). `FakeSdk.frame/3` returns a plain map so `test/support` compiles until T060.
- T028 migrated the gate tests (`run_feature_phase_test`, `run_remediation_test`, `actions/run_auto_remediation_test`, `untrusted_gate_test`, `phase_step_test`) plus `describe_test`, `init/session_test`, `conversation_coverage_test`. Four `conversation_coverage_test` tests and one `init/session_test` test are `@tag skip` until T043 (the recorder does not consume normalized events yet). T029 is `test/autonomous/ledgerlite_acp_dryrun_test.exs` (a new file: the existing `ledgerlite_dryrun_test.exs` uses no SDK).
- **Still on the old SDK fakes (T060)**: about 20 files fail to compile, so a full `mix test` does not run yet: `recovery`, `feature_runner`, `analyze_runner`, `resume_backlog_e2e`, `feature_runner_engine`, `run_spec_attachments`, `resume_crash`, `clean_break`, `run_spec`, `run_spec_issue_worktree`, `spec_number_split_regression`, `chunk_runner`, `session_env_inheritance` (T048), `feature_runner_clarify_wait`, `facade_e2e`, `conversation_entry` (formats 1/2), `persistence_failure`, `resume_run`, `resume` tests, plus `conversation_recorder`, `conversation_live`, `transcripts_live`, `conversation_isolation`, `phase_result`, `phase_session` (T030) in part.

**Checkpoint**: US2 complete; runs go through `Autonomous.Harness`.

---

## Phase 5: User Story 3 - A runaway or dead session is still shut down cleanly (Priority: P1)

**Goal**: Deadline stops the run through the harness with no leftover process; CLI death is classified within seconds and retried once.

**Independent Test**: `mise exec -- mix test test/autonomous/phase_session_test.exs test/autonomous/session_death_test.exs`.

### Tests for User Story 3

- [X] T030 [P] [US3] `test/autonomous/phase_session_test.exs`: `:stall` scenario with a short deadline fails `:deadline_exceeded`; `ps` shows no `fake_acp_agent.py` of that session within 15 s (SC-002); `call_timeout/1` exceeds deadline + harness kill grace so the deadline fires first
- [X] T031 [P] [US3] `test/autonomous/session_death_test.exs`: `exit_before_init` → `{:session_died, :start_failed, excerpt}` in < 10 s with scenario stderr in the excerpt (SC-003), retried once; `exit_after_steps` → `:ended_early`, retried once, not retried under supersession drain; harness app down → `:start_failed`, no raise
- [X] T032 [P] [US3] `test/autonomous/session_owner_test.exs`: killing the fold task leaves no agent process (owner monitor closes the session)
- [X] T033 [P] [US3] `test/autonomous/session_exit_test.exs`: event-based `SessionExit.classify/2` table from `contracts/harness-boundary.md` "Session death" (excerpt source order, 2000-char cap)

### Implementation for User Story 3

- [X] T034 [US3] Update `lib/autonomous/session_exit.ex`: add event-based clause (`:session_failed` `ready: false` → `:start_failed`, `ready: true` → `:ended_early`; excerpt from `process.stderr`, collected `:stderr`, `error`); keep the generic term walk for an abnormal task exit
- [X] T035 [US3] Update `lib/autonomous/phase_session.ex`: fold task is the session owner; on `Task.yield` timeout call `Harness.stop(handle)` then `Task.shutdown(task, :brutal_kill)`; delete `stop_linked_servers/1` and `ExternalRuntimeTransport` knowledge; extend `call_timeout/1` grace by the harness kill escalation (6 s)
- [X] T036 [US3] Verify `PhaseStep.ensure_recorded/3`, `SessionRetry.once/2`, `Chunking` and `Workers.drain_requested?/0` boundaries still behave (no logic change expected); fix any caller that matched the old exit shape
- [X] T037 [US3] Frame-limit test in `test/autonomous/harness_frame_limit_test.exs`: scenario `frame_bytes` over 16 MiB ends the session with a `session_failed` naming the limit; a frame at the largest allowed attachment size fits (spec Edge Cases)

**Implementation notes (Phase 5)**:

- T034/T035 were already done in Phase 4 (event clause of `SessionExit`, handle-based deadline stop, owner watcher, `stop_linked_servers/1` and `SdkProxy` gone); Phase 5 added their tests. `call_timeout/1` grace stays 2 min (`Workers.Bound` shares it, `bound_test` pins it): it already exceeds the 10 s fold-cut grace plus the harness 3 s + 3 s kill escalation, asserted in `phase_session_test`.
- `phase_session_test` was rewritten off the FakeTransport/DyingClient fixtures: the stall test runs the real harness against `FakeAcp` `:stall` and polls `/proc/<pid>/environ` for the scenario file to prove no agent survives the cut (SC-002). Not `async`.
- **SC-003 gap (T031)**: stderr in the excerpt holds for `:ended_early` (collected `:stderr` events) but **not** for an agent that exits before `initialize`: the harness replay holds only `session_failed` "ACP process failed", the agent's stderr is in no event or diagnostic. `session_death_test` pins the 10 s bound and that text for `:start_failed`; the spec wording "scenario stderr in the excerpt" needs amending or an upstream fix.
- **Found by T037**: jido_harness retains a process's output in `process_manager` `memory_bytes` (default 1 MiB); a frame above it ends the session as `output_gap` even below `acp_max_frame_bytes`. Config now sets `memory_bytes: 33_554_432` (2 frames). An over-limit frame ends the session with `failure["process"] == "frame_too_large"` (not `fatal`, so an error result, not a `session_died`).
- T036: no code change; `PhaseStep`, `SessionRetry`, `Chunking` and `Workers` suites pass (76 tests across the five Phase 5 files plus those).

**Checkpoint**: US3 complete.

---

## Phase 6: User Story 4 - Every session is still recorded and shown live (Priority: P1)

**Goal**: Normalized events recorded in conversation format 3; formats 1/2 still read; unknown refused; credentials masked.

**Independent Test**: run one phase through `FakeAcp`, read the file back through `ConversationRows`; open `test/fixtures/conversations/043_sample.jsonl`.

### Tests for User Story 4

- [X] T038 [P] [US4] `test/autonomous/conversation_file_v3_test.exs`: header version 3 written; versions 1–3 accepted; version 4 refused naming `4` (`{:unsupported_version, 4}`)
- [X] T039 [P] [US4] `test/autonomous/conversation_entry_v3_test.exs`: every kind in `contracts/conversation-file-v3.md` round-trips; base64 blocks replaced by placeholder in `tool_result`; credential in a tool result and in a stderr line is masked (FR-010)
- [X] T040 [P] [US4] `test/autonomous/web/conversation_rows_v3_test.exs`: each tool call paired with its result, error result marked, `permission` marker row names a denied tool; format 1/2 fixtures still render as before
- [X] T041 [P] [US4] `test/autonomous/web/session_status_v3_test.exs`: model from `start`, tokens from `usage`, activity from last `tool_call`/`text`, outcome from `end`

### Implementation for User Story 4

- [X] T042 [US4] Update `lib/autonomous/conversation_entry.ex` and `lib/autonomous/conversation_file.ex` for format 3 (writer writes 3, reader 1–3, `StderrBound` head/tail 1,000 each + dropped-count notice, `end` entry with summed `tokens`, `cost_usd`, `cost_kind`)
- [X] T043 [US4] Update `lib/autonomous/conversation_recorder.ex` and `lib/autonomous/conversation.ex` to consume normalized events and permission decisions via bare `send/2`; keep masking and the 500-entry window; delete the frame-tap path
- [X] T044 [US4] Update `lib/autonomous/web/conversation_class.ex`, `conversation_rows.ex`, `session_status.ex`, `tool_summary.ex` and `run_detail_live.ex` with format-3 clauses; keep the `frames` toggle behavior for formats 1/2
- [X] T045 [US4] Delete `lib/autonomous/sdk_proxy.ex` and its tests; remove `config :jido_claude, sdk_module` and the `AUTONOMOUS_STDERR_COLLECTOR` / `AUTONOMOUS_CONVERSATION` markers; feed `WorkspaceTrust` from `:stderr` events (still warn-only)

**Checkpoint**: US4 complete.

Implementation notes (Phase 6): the recorder takes `{:event, normalized}` and writes format 3 (`start` carries the prompt, no `prompt` entry; text/thinking deltas coalesce and flush before the next entry or at close; `end` adds `status`, summed `tokens`, `cost_usd`, `cost_kind` only when a usage event carried cost). `ToolSummary` needed no change (tool names and input keys are the same as before). Class/Rows/SessionStatus read `call_id` or `tool_use_id`; a denied `permission` is a marker row, an approved one a signal. The `start` divider now folds its prompt (`conversation_components.ex`). `from_frame` and its tests were removed.

---

## Phase 7: User Story 5 - Settings the new contract cannot honour are not silently kept (Priority: P2)

**Goal**: Turn limit, tool lists and inline settings are removed and documented; none is passed along to be ignored.

**Independent Test**: request for an implement chunk has no refused field; `[run.limits] implement_max_turns = 50` is refused.

### Tests for User Story 5

- [X] T046 [P] [US5] `test/autonomous/retired_turn_limit_test.exs`: app env `:implement_max_turns` set at boot raises naming the key; `RunDefaults.decode/1` returns `InvalidError` naming `run.limits.implement_max_turns`; a pre-065 `speckit_run_settings` row carrying it still loads and renders
- [X] T047 [P] [US5] Extend `test/autonomous/target_file_py_test.exs`: `target_file.py check` refuses `run.limits.implement_max_turns` naming the key and the chunk deadline as the bound
- [X] T048 [P] [US5] Rewrite `test/autonomous/session_env_inheritance_test.exs` to read the env the fake ACP agent received (`FakeAcp.received/0`): shell limits and `PATH` present; publishing, declared-env and run-defaults variables absent (FR-012); move the real `claude --version` call under `:integration`
- [X] T049 [P] [US5] `test/autonomous/implement_prompt_test.exs`: the implement prompt does not describe a turn limit as in force (FR-011)

### Implementation for User Story 5

- [X] T050 [US5] Retire `implement_max_turns` in `lib/autonomous/config.ex`, `config/config.exs`, `config/runtime.exs` (boot refusal), `lib/autonomous/run_defaults.ex`, `lib/autonomous/web/run_defaults_view.ex`, `scripts/target_file.py` (`RUN_LIMITS`) and `priv/prompts/init_schema.md` (the `[run.limits]` key list, so `init_schema_parity_test` and `run_defaults_parity_test` stay green); keep `Report.format_reason(:exhausted)` rendering old records
- [X] T051 [US5] Remove the turn-limit sentence from `priv/prompts/` (implement prompt, `phase_request.ex` line ~357) and any doc claiming it
- [X] T052 [US5] Document in `docs/harness-contract.md` the disposition of the three settings (turn limit removed; tool lists replaced by the permission responder or prompt rule per Q1; shell limits via request env, with the Q4 precedence limit)

**Checkpoint**: US5 complete.

---

## Phase 8: User Story 6 - Cost shows what is known (Priority: P2)

**Goal**: Cost uses reported figure, else tokens × configured price, else estimate; each labelled.

**Independent Test**: `mise exec -- mix test test/autonomous/cost_test.exs`.

### Tests for User Story 6

- [X] T053 [P] [US6] `test/autonomous/cost_test.exs`: `:reported_cost` → `:actual`/`reported`; `:priced_tokens` → `:tokens`/`from tokens` = Σ tokens(class) × price(class) / 1_000_000; unpriced model or no tokens → `:estimate`; partial price → `nil` → estimate (`data-model.md` `Model price`); lookup uses the full model id, never an alias key; pre-065 `:actual`/`:estimate` records render original labels; `{:session_died, :start_failed, _}` gives `{0.0, :estimate}` (labelled `estimate`, never `reported`; `data-model.md` "Cost kind")
- [X] T054 [P] [US6] `test/autonomous/chunk_runner_cost_test.exs`: roll-up records the weakest kind among chunks (`:estimate` < `:tokens` < `:actual`) (`data-model.md` "Cost kind")
- [X] T055 [P] [US6] Extend report/Run Detail/export tests: `Report` `spend:` suffix lists estimated and from-tokens shares; `data-cost-kind` on the attempt cost cell; `init` `result.json` `cost_source` per attempt

### Implementation for User Story 6

- [X] T056 [US6] Add `config :autonomous, :model_prices` in `config/config.exs` (USD per million tokens; `input`, `output`, `cache_read`, `cache_write` per `data-model.md` `Model price`) with a comment citing the price page and date read; values filled from that page, not guessed; keys are full model ids (`data-model.md` `Model price`), never `opus`/`sonnet`; add `Config.model_price/1 :: map | nil` taking the full id resolved per the T015 record (the id the session reports, else `Config.model_id/1`)
- [X] T057 [US6] Update `lib/autonomous/cost.ex`: `for_phase/3(phase, result, model)` returning `{usd, :actual | :tokens | :estimate}`, `label/1`; use it in `feature_runner.ex` `describe_cost` and every accounting site
- [X] T058 [US6] Update `lib/autonomous/chunk_runner.ex` roll-up kind selection (weakest of chunks) and surface labels in `lib/autonomous/report.ex`, `lib/autonomous/web/run_detail_live.ex` and the export writer; the `:tokens` term needs no store migration (schema stays v11)
- [X] T059 [US6] Record token counts in the conversation `usage` and `end` entries (T042) from `PhaseResult.tokens/1`

Implementation notes (Phase 7, 8): the turn limit is refused in `RunDefaults.decode/1` (reason `is retired (065)…`), `target_file.py check`, and at boot (`RunDefaults.boot!/0` raises on an app-env `:implement_max_turns`); the prompts already carried no turn-limit sentence. `session_env_inheritance_test` shows the agent inherits the OS env the VM was *started* with, not later `System.put_env/2` changes, and that the launch `PATH` drops only the VM's `erts-*/bin` dir; both are recorded in `docs/harness-contract.md`. Cost: `Cost.for_phase/3` (model defaults to `PhaseResult.model`, which `PhaseSession.run/3` now stamps, then the routed model); `Config.model_id/1` resolves an alias only through `ANTHROPIC_DEFAULT_*_MODEL` (no default, so an unpinned alias is estimated); `model_prices` for `claude-opus-5-5` and `claude-sonnet-5-5` were read from the pricing page on 2026-11-30 (`cache_write` = 5-minute write). The kind travels in each history entry (`cost_kind`); `ChunkRunner.weakest_step_kind/2` feeds the roll-up's `PhaseResult.cost_kind`. `Ledger.record/4` + `shares/1` + `restore_shares/2` feed the `spend:` suffix. T059: the recorder already wrote `tokens`/`cost_usd` on `usage` and `end` entries (T042).

**Checkpoint**: US6 complete.

---

## Phase 9: Polish & Cross-Cutting Concerns

**Purpose**: Remove the old stack, migrate remaining tests, docs, constitution, real-run proof.

- [X] T060 Delete `test/support/fake_sdk.ex` and migrate the remaining inline `FakeSDK`/`CapturingSDK`/… modules in `test/` to `FakeAcp` scenarios; `rg 'FakeSDK|CapturingSDK|FakeSdk' test/` must be empty
- [X] T061 Remove `jido_claude`, `claude_agent_sdk`, `external_runtime_transport` and hex `erlexec` from `mix.exs`/`mix.lock`; `mise exec -- mix deps.unlock --unused`; `mise exec -- mix compile` with warnings-as-errors clean
- [X] T062 [P] Update `docs/runbook.md`, `docs/enforcement.md`, `docs/container.md` (adapter package, native build toolchain, frame limit, retired turn limit, permission responder) and the Configuration/`docs` references to `bypass_permissions`
- [X] T063 [P] Update `CLAUDE.md` project sections that name the old boundary (harness boundary, `SdkProxy`, enforcement, session env) and add the 065 summary
- [X] T065 Run `mise exec -- mix test` (full suite, no CLI, no network — SC-005) and `mise exec -- mix format --check-formatted`; verify `grep -rlE 'Jido\.Harness|Jido\.Claude|ClaudeAgentSDK' lib/` returns only `lib/autonomous/harness.ex` (SC-006)
- [X] T066 Run `scripts/container-smoke.sh` on the new image (SC-007), then one real LedgerLite backlog run in the container (`quickstart.md` §6); record per-feature terminal statuses in the PR description (SC-001 part 2). Smoke pass: acp-adapter, us1–us6, secrets, trust, sysdeps, conversation, retired-flags, volumes, engine, publish-auth, run-defaults, target-image, capabilities, registries, published-identity (edge). `SMOKE_AGENT=1` for us1, trust and init-pr. Skipped inside those: token-only auth, host adb, `published-identity` step 6 (needs `SMOKE_PUSH_REMOTE`). The `init` hook was stale since 062 (local bare remote; 062 needs a GitHub remote) and is reworked to assert the exit-88 refusal with nothing created (no agent, no cost); the generic 061 checks (cost line, conversations 0600, target image, checkout unchanged, no run record) moved to `init-pr`, whose `Managers` body check is now conditional on the file declaring a manager. Both pass (`init-pr` against rzcastilho/ledgerlite, 11 PASS). Smoke found one 065 regression, fixed: `Init.Cli` did not start `:phoenix_pubsub`, so every `init` session died at start (`Init.Runtime.boot/0`, `init/runtime_test.exs`). Real run: `001-mvp` of rzcastilho/ledgerlite, 3/3 done (PRs 62–64), see PR description
- [X] T067 Run `quickstart.md` §§2–5 end to end and fix any drift between it and the implementation. §4 was checked on the real run (conversation view, 40 tool calls paired with results, cost kind `actual`); `/live` streaming was not watched during the run, and the pre-065 fixture and `version 4` refusal are covered by tests only

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (1)** → **US1 (2, GATE, ends with constitution T064)** → **Foundational (3)** → US2/US3/US4 → US5/US6 → **Polish (9)**
- US1 needs T001–T006 only. It does not need the fake agent, the attachment change or the boundary module.
- If US1's gate fails (T014), nothing after T014 runs (T015, T064 and Phases 3–9 are skipped).
- T064 (constitution 18.0.0) lands before T023/T024/T057, which change behaviour Principles III and IV name.

### User Story Dependencies

- **US2** needs Phase 2; it creates the boundary every later story uses.
- **US3** needs US2's `Harness` (T023) and `FakeAcp` (T009).
- **US4** needs US2's `Events` (T022); can run in parallel with US3 after T023.
- **US5** needs US2's `PhaseRequest` rewrite (T024).
- **US6** needs US2's `PhaseResult.tokens/1` (T025) and US4's file format (T042) for T059.
- T060/T061 wait until every story's tests no longer use `FakeSdk` or the fork.

### Within Each Story

Tests first (fail), then pure helpers, then boundary/wiring, then call-site migration.

### Parallel Opportunities

- Setup: T003, T004, T005, T006 together.
- Foundational: T007 and T008 together; T010 after T008/T009.
- US2: T016–T019 together; T020, T021, T022 together.
- US3: T030–T033 together. US4: T038–T041 together. US5: T046–T049 together. US6: T053–T055 together.
- US3 and US4 implementation can run in parallel after T023.
- Polish: T062, T063 together.

### Parallel Example: User Story 2

```bash
Task: "harness_events_test.exs fixtures (T016)"
Task: "harness_permission_test.exs (T017)"
Task: "harness_request_test.exs (T018)"
Task: "harness_boundary_guard_test.exs (T019)"
Task: "SessionRequest struct (T020)"
Task: "Harness.Permission (T021)"
Task: "Harness.Events (T022)"
```

---

## Implementation Strategy

### MVP First (US1 gate, then US2)

1. Phase 1: pin, image, frame limit.
2. Phase 2: observation test, rewritten contract document. **Stop here if Q1 or Q2 fails.** Then constitution 18.0.0.
3. Phase 3: fake agent, attachment limit derivation.
4. Phase 4: boundary + call-site migration; hermetic LedgerLite dry run green.
5. Validate: US2 independent test, then continue.

### Incremental Delivery

1. US1 → documented contract, constitution 18.0.0.
2. US2 → runs on v3, same outcomes.
3. US3 → shutdown guarantees re-proved.
4. US4 → recording and live view.
5. US5, US6 → retired settings, cost labels.
6. Polish → delete old stack, docs, real run.

---

## Notes

- Only `lib/autonomous/harness.ex` may name `Jido.Harness` (guard T019).
- No Mnesia schema change; `cost_kind` gains the term `:tokens`.
- The branch carries stacked specs 065–069; this tasks file covers 065 only.
