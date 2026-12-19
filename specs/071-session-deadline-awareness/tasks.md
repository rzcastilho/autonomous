---

description: "Task list for 071 Session Deadline Awareness and Post-Mortem"
---

# Tasks: Session Deadline Awareness and Post-Mortem

**Input**: Design documents from `/specs/071-session-deadline-awareness/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R10), data-model.md, contracts/ (conversation-recording, deadline-reason, session-prompt, harness-probe), quickstart.md

**Tests**: Included. The spec does not ask for TDD, but every contract has a "Tests" section, the constitution's Quality rule requires the pure modules to be unit-tested, and FR-005/FR-010/SC-005 (byte-identical pre-071 rendering) can only be proven by tests. Write each story's tests first and see them fail.

**Organization**: Tasks are grouped by user story. US2 builds on US1's `:tool_input` event (spec: "depends only on User Story 1"). US3 and US4 are independent of US1/US2.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependency on an incomplete task)
- **[Story]**: US1–US4, from spec.md
- Every command runs through mise: `mise exec -- mix …` (CLAUDE.md "Toolchain"). `warnings_as_errors` is on.

## Path Conventions

Single Elixir/OTP app. Source in `lib/autonomous/`, console in `lib/autonomous/web/`, tests in `test/autonomous/` (web tests in `test/autonomous/web/`), prompts in `priv/prompts/`, docs in `docs/`.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Establish a green baseline and capture the pre-071 evidence that FR-005/FR-010/SC-005 are measured against, **before any code changes**.

- [ ] T001 Confirm a green baseline on branch `071-session-deadline-awareness`: `mise exec -- mix compile` and `mise exec -- mix test`. Record any failure that predates this feature; do not fix it here.
- [X] T002 [P] Capture the pre-071 golden evidence, unchanged by anything below. Add `test/fixtures/conversations/071_pre_format3.jsonl`: a format-3 conversation with a `tool_call` (empty input), a `tool_result`, a call with no result, and a deadline `end` entry. Take it from a `FakeAcp` run on the unmodified tree, or by hand from the 065 format-3 shape in `test/fixtures/golden_065/`. Next to it, commit the rows and status-line output the current code produces for it as `test/fixtures/conversations/071_pre_format3.expected.exs`. The expected output is generated from the **unmodified** code and never regenerated.
- [X] T003 [P] Confirm `FakeAcp` already supports the observed late-input shape (empty `rawInput` on `tool_call`, input on a later `tool_call_update`) and a `shell`/`sleep_ms` step that outlives a short deadline, by reading `test/support/fake_acp/fake_acp_agent.py` (around line 221) and `test/support/fake_acp.ex`. The plan expects no new step shape. If a gap shows up, extend the fake and its contract note `specs/065-harness-contract-v3/contracts/fake-acp-agent.md`, and record the gap in this task.

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: The one normalized event both US1 (recorder) and US2 (`RunningCalls`) consume. Nothing downstream can start without it.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete.

- [X] T004 Write the translator tests in `test/autonomous/harness_events_test.exs`, one per row of the table in `contracts/conversation-recording.md` §1:
  - `tool_call` with empty `rawInput` gives `:tool_call` with `"input" => %{}` and no `:tool_input`;
  - `tool_call` with non-empty `rawInput` gives `:tool_call` and no `:tool_input`;
  - a non-terminal `tool_call_update` that changes the merged input gives `:tool_input`;
  - a non-terminal update that does not change it gives nothing;
  - a terminal update that changes it gives `:tool_input` and then `:tool_result` with the merged `"input"`;
  - a terminal update that does not change it gives `:tool_result` only;
  - several updates: the last non-empty input wins.
  `payload["input"]` is the merged map, never empty (data-model.md `:tool_input` `payload["input"]`).
- [X] T005 Implement the `:tool_input` event in `lib/autonomous/harness/events.ex`: emit `%{"call_id", "input" => merged}` only when an update changes the merged input (`remember_input/3`) to a different, non-empty map, before the `:tool_result` on a terminal update (research R1). Keep the terminal `:tool_result` `"input"` unchanged (FR-006). Confirm `PhaseResult.reduce/1` ignores the new type through its catch-all `reduce_type/3` (`lib/autonomous/phase_result.ex`). Add a `phase_result_test.exs` case if it does not. Confirm `lib/autonomous/harness.ex` passes every normalized event to the recorder (`:recorder` option) with no type filter, and fix it only if it filters.

**Checkpoint**: `mise exec -- mix test test/autonomous/harness_events_test.exs test/autonomous/phase_result_test.exs` passes. Stories can start.

---

## Phase 3: User Story 1 - Recorded tool calls show what they ran (Priority: P1) 🎯 MVP

**Goal**: Every recorded tool call carries its input, including calls still running when the session ends. Pre-071 files render unchanged.

**Independent Test**: A `FakeAcp` session whose calls deliver input on a later update, with one call completed and one still running when the session is stopped. The conversation file holds `tool_input` entries for both, and `end.running` lists the second with its input and `started_at`. The console renders `Bash(<command>)` for both.

### Tests for User Story 1 ⚠️ (write first, see them fail)

- [X] T006 [P] [US1] Entry tests in `test/autonomous/conversation_entry_v3_test.exs`:
  - `from_event(:tool_input)` gives one `tool_input` entry with `%{"call_id", "input" => strip_binary(input)}`;
  - a base64 `source` block in the input becomes the 047 text placeholder (FR-003);
  - `decode/1` round-trips the kind;
  - `:tool_call` and `:tool_result` are unchanged.
- [X] T007 [P] [US1] Recorder tests in `test/autonomous/conversation_recorder_test.exs`, using `FakeAcp` (contracts/conversation-recording.md §6):
  - a completed call has a `tool_input` entry;
  - a call still running at a short deadline appears in `end.running` with its input and `started_at`;
  - `end.running` is ordered by `started_at` ascending and omitted when no call is open (data-model.md `end.running`);
  - the same holds for drain and session death;
  - a registry token in a command is masked in both the `tool_input` entry and `end.running` (FR-003);
  - recording does not change the session outcome (FR-006).
- [X] T008 [P] [US1] Classification tests in `test/autonomous/web/conversation_class_test.exs`: a `tool_input` entry is `:signal` only, with no row.
- [X] T009 [P] [US1] Rows and status tests in `test/autonomous/web/conversation_rows_test.exs`, `test/autonomous/web/conversation_rows_v3_test.exs` and `test/autonomous/web/session_status_v3_test.exs`:
  - a `tool_input` updates the owning call block's body and `Tool(summary)` (`Bash(<command>)`) and re-emits it under its key;
  - live entries and the decoded file give the same blocks;
  - a `tool_input` for a call not in view is ignored;
  - a call listed in `end.running` is flagged `running at end`;
  - a running call whose `tool_call` entry is out of view renders one marker row from `running`;
  - `SessionStatus` updates only `last_seq` on `tool_input`.
- [X] T010 [P] [US1] Golden back-compat test, new `test/autonomous/web/conversation_golden_071_test.exs`: the T002 fixture renders rows and status line byte-identically to `071_pre_format3.expected.exs` (FR-005, SC-005). Also assert that `ConversationFile` still writes format 3 and still refuses format 4.

### Implementation for User Story 1

- [X] T011 [US1] Add the `tool_input` kind to `lib/autonomous/conversation_entry.ex`: `from_event(:tool_input)`, `strip_binary/1` on the input, `decode/1` and the kind list/typespec. Do not change `:tool_call`/`:tool_result`. Do not bump the format (research R2).
- [X] T012 [US1] Add the `open_calls` bookkeeping to `lib/autonomous/conversation_recorder.ex` (data-model.md "Recorder state"):
  - set on the `tool_call` entry, with `started_at` = that entry's `at`;
  - input replaced on `tool_input`;
  - removed on `tool_result`.
  At `close/4`, put `"running" => [%{"call_id","name","input","started_at"}]` on the `end` body, ordered by `started_at` ascending, only when at least one call is open, for every outcome (data-model.md `end.running`). The list goes through the existing `emit/2` path so `CredentialMask` applies (FR-003). A recorder failure still marks the capture `partial`.
- [X] T013 [US1] Classify `tool_input` as `:signal` in `lib/autonomous/web/conversation_class.ex`.
- [X] T014 [US1] Update `lib/autonomous/web/conversation_rows.ex` (contracts/conversation-recording.md §4):
  - pair `tool_input` into the call block (`body` = pretty input, `summary` = `ToolSummary.summary(name, input)` from `lib/autonomous/web/tool_summary.ex`), re-emitted like result pairing;
  - flag calls in `end.running` as `running at end` using the existing `unfinished?` marker;
  - render one marker row from `running` when the `tool_call` entry is out of view;
  - ignore an orphan `tool_input`.
- [X] T015 [US1] Make `lib/autonomous/web/session_status.ex` ignore `tool_input` except for `last_seq` (same file as T014's consumers; no new fields yet).

**Checkpoint**: Run T006–T010 plus the existing conversation suites. US1 is fully testable on its own: `mise exec -- mix test test/autonomous/conversation_entry_v3_test.exs test/autonomous/conversation_recorder_test.exs test/autonomous/web/`. Also run `conversation_coverage_test` and `harness_boundary_guard_test`.

---

## Phase 4: User Story 2 - A deadline end is reported as a deadline, with the running command (Priority: P2)

**Goal**: A phase, chunk or remediation cut by its deadline ends with `{:deadline_exceeded, where, d}`, rendered as "deadline exceeded after N min (last command still running for M min: <command>)" on every surface and on the conversation status line. Retry and escalation are unchanged.

**Independent Test**: Drive a bugfix `test` phase with `FakeAcp` whose shell step sleeps past a 1–2 s deadline. `FeatureRunner` ends `{:deadline_exceeded, :test, %{deadline_ms: 1000, running: %{command: "sleep 5", …}}}`, `Report.format_reason/1` gives the sentence, and status and retry count equal a pre-071 run. Run Detail, Mission Control, Escalations and Transcripts show it.

### Tests for User Story 2 ⚠️ (write first, see them fail)

- [X] T016 [P] [US2] `test/autonomous/running_calls_test.exs` (new): `put/3` opens on `:tool_call`, replaces the input on `:tool_input`, closes on `:tool_result`. `last/2` returns the most recently opened call still open, and `nil` when none is open or its input is empty. The `command` is the masked `input["command"]` for `Bash` and `ToolSummary.summary/2` otherwise. `running_ms` is computed from `at_ms` and `now` (data-model.md `RunningCalls`).
- [X] T017 [P] [US2] `test/autonomous/deadline_outcome_test.exs` (new), covering contracts/deadline-reason.md §3:
  - `<1 min` under 60 s and an exact minute;
  - a multi-line command (first line only, with an ellipsis);
  - a command over 120 characters;
  - `running: nil` gives no parenthetical;
  - each `where` form: phase atom, `task-phase N "title"`, `remediation attempt n`;
  - `no_progress` adds "; no progress in L consecutive sessions";
  - `describe(other)` is `nil`.
- [X] T018 [P] [US2] Add to `test/autonomous/phase_result_test.exs`: `deadline_exceeded/3` sets `deadline: %{deadline_ms, running}` and keeps `error`, `subtype`, `exhausted?/1` and `deadline_exceeded?/1` values. `put_deadline/2` adds `deadline: d` to a signals map only when the field is set (data-model.md `PhaseResult.deadline`).
- [X] T019 [P] [US2] Add to `test/autonomous/phase_session_test.exs`, using `FakeAcp` (contracts/deadline-reason.md §6):
  - a shell step that sleeps past a 1–2 s deadline gives `deadline.running.command` equal to the step's command and `running_ms > 0`;
  - with no call open, `running: nil`;
  - the caller mailbox holds no forwarded tool messages after `run/3` on the ok, exit and cut paths;
  - the 10 s grace, `Harness.stop/1` and `call_timeout/1` behave as before.
- [X] T020 [P] [US2] Add to `test/autonomous/pipeline_test.exs`: the `:deadline` clause of `session_gate/3` and its precedence — missing dependencies, then drift, then session death, then **deadline**, then backgrounded, then outstanding work, then other error, then missing artifact. Cover a bugfix phase too, through `Bugfix.next/3` row 0 (`test/autonomous/bugfix_test.exs` if that is where row 0 is tested).
- [X] T021 [P] [US2] Add to `test/autonomous/chunking_test.exs`: row 4 with `:deadline` gives `{:deadline_exceeded, ref, Map.put(d, :no_progress, limit)}`; without it, `{:stuck_task_phase, ref, limit}` is unchanged; the condition, moment and retry behaviour are identical; `failure_sentence/1` has a matching clause; no other row reads `:deadline`. Add to `test/autonomous/chunk_runner_test.exs`: a deadline-cut chunk lifts `last_signals[:deadline]` into the chunk signals.
- [X] T022 [P] [US2] Rendering tests:
  - `test/autonomous/report_test.exs`: `format_reason/1` for the three new terms, plus the old `{phase, :error}`, `{:stuck_task_phase, …}` and `:remediation_failed` unchanged;
  - `test/autonomous/web/run_detail_live_test.exs`, `mission_control_live_test.exs`, `runs_live_test.exs` and `escalations_live_test.exs`: each shows the sentence for a deadline-ended feature;
  - the same surfaces show the old text for a pre-071 `{phase, :error}` record (FR-010, SC-005).
- [X] T023 [P] [US2] Status-line tests in `test/autonomous/web/conversation_rows_test.exs` and `test/autonomous/web/session_status_test.exs`, `transcripts_live_test.exs`:
  - an `end` entry with `status: "deadline"` and a non-empty `running` gives `deadline exceeded · last command still running for M min: <cmd>`;
  - M = `end.at − started_at` of the most recently started running call;
  - empty input gives no command clause;
  - an `end` with `status: "deadline"` and no `running` renders exactly as today;
  - the result is derived from the file alone, with no run record (FR-008a).
- [X] T024 [US2] End-to-end test with `FakeAcp`, new `test/autonomous/feature_runner_deadline_test.exs`:
  - a bugfix `test` phase cut at its deadline gives the terminal reason `{:deadline_exceeded, :test, d}`;
  - an sdd phase (`:plan`) with no open call gives `{:deadline_exceeded, :plan, %{running: nil, …}}`;
  - a remediation cut gives `{:deadline_exceeded, {:remediation, n}, d}`;
  - for each case the terminal status and retry count equal the pre-071 run (FR-011);
  - a session death still wins over a deadline;
  - draft survives the cut (SC-004, US3 AS4, hermetic replay of the r000020/r000021 shape): a bugfix `test` phase whose `FakeAcp` scenario first `write_file`s the phase's report (`BugDir.file/3`) as a draft, then runs a `shell` step that sleeps past the deadline, ends `{:deadline_exceeded, :test, d}` with `d.running.command` set, the worktree is kept, and the draft file is still in it with its content (the draft is evidence, never a pass).

### Implementation for User Story 2

- [X] T025 [P] [US2] Create `lib/autonomous/running_calls.ex`, pure, with `@spec`s: `new/0`, `put/3`, `last/2`, and the `running()` type (data-model.md `RunningCalls`). Takes `ToolSummary` from `lib/autonomous/web/tool_summary.ex`. Masking is applied by the caller with the current pairs (T028). Do not make the pure module read config.
- [X] T026 [P] [US2] Create `lib/autonomous/deadline_outcome.ex`, pure, with `@spec`s: `describe/1`, `phrase/2`, `minutes/1`, `shorten/1` (first line, at most 120 characters, then `…`), per contracts/deadline-reason.md §3. Model it on `PublishOutcome`/`BugfixOutcome`. `describe/1` is `nil` for any other term. The `d.no_progress` clause is part of this module.
- [X] T027 [US2] Update `lib/autonomous/phase_result.ex` (data-model.md `PhaseResult.deadline`): add the `deadline` field (default `nil`); change `deadline_exceeded/2` to `deadline_exceeded/3` taking `running`, setting `deadline: %{deadline_ms, running}`; keep `error: {:deadline_exceeded, ms}`, `subtype`, `exhausted?/1` and `deadline_exceeded?/1`; add `put_deadline/2`. Update every caller of `/2`: `lib/autonomous/phase_session.ex` (line ~223) and any test. Update the `@moduledoc` text that mentions `deadline_exceeded/2`.
- [X] T028 [US2] Update `lib/autonomous/phase_session.ex` (research R4):
  - make `announce_events/3` forward `:tool_call`, `:tool_input` and `:tool_result` to the parent as `{marker, :tool, event, System.monotonic_time(:millisecond)}`;
  - make `drain/2` fold them into `RunningCalls` on every exit path;
  - on a cut, pass `RunningCalls.last(calls, now)` to `PhaseResult.deadline_exceeded/3`;
  - mask the `command` with the current `CredentialMask` pairs before it leaves the module (FR-009).
  Keep the deadline inside `PhaseSession`. Do not touch the grace, `Harness.stop/1` or `call_timeout/1`. Depends on T025 and T027.
- [X] T029 [US2] Add the `:deadline` signal and the gate clause to `lib/autonomous/pipeline.ex`: `optional(:deadline) => deadline()` on `Pipeline.signals()`, and in `session_gate/3` a clause after session death and before backgrounded: `gate(phase, :error, %{deadline: %{} = d}) → {:failed, {:deadline_exceeded, phase, d}}`. Check that `lib/autonomous/bugfix.ex` row 0 needs no change.
- [X] T030 [US2] Make each classifying action add the signal through `PhaseResult.put_deadline/2`, next to the existing signal pipeline and keeping the phase's own signals, in `lib/autonomous/actions/run_feature_phase.ex`, `lib/autonomous/actions/run_auto_remediation.ex` and `lib/autonomous/actions/run_remediation.ex`. Do not read `:deadline` in `PhaseStep.retry_reason/1` or `SessionRetry.once/2` (FR-011).
- [X] T031 [US2] Implement chunk handling in `lib/autonomous/chunk_runner.ex` and `lib/autonomous/chunking.ex` (research R6):
  - `ChunkRunner` lifts `last_signals[:deadline]` into the chunk signals, as it does for `session_died`;
  - `Chunking.signals()` gains `optional(:deadline)`;
  - row 4 returns `{:deadline_exceeded, ref, Map.put(d, :no_progress, limit)}` when the signal is present, and is unchanged otherwise (`d.deadline_ms` is the scaled value passed to `PhaseSession.run/3`; `no_progress` is the `d.no_progress` of data-model.md "Deadline end reason");
  - `failure_sentence/1` gets the matching clause via `DeadlineOutcome.describe/1`, with no catch-all.
- [X] T032 [US2] Add the remediation clauses that mirror 034's `session_died`, producing `{:deadline_exceeded, {:remediation, n}, d}` where `:remediation_failed` would have been (a session death still takes precedence), in `lib/autonomous/analyze_runner.ex` (`remediation_failure/2`) and `lib/autonomous/feature_runner.ex` (`remediation_failure_reason/1`).
- [X] T033 [US2] Render the reason on every surface through `DeadlineOutcome.describe/1`, with no new CSS token or component:
  - `lib/autonomous/report.ex`: a `format_reason/1` clause;
  - `lib/autonomous/web/live/run_detail_live.ex`: the `format_reason/1` chain, after `BugfixOutcome`;
  - `lib/autonomous/web/live/mission_control_live.ex` and `lib/autonomous/web/live/runs_live.ex`: `describe_reason/1`, before the `inspect/1` fallback;
  - `lib/autonomous/web/live/escalations_live.ex`: `reason_text/1` does **not** go through `Report.format_reason/1` (it is `BugfixOutcome.describe/1 || DeclaredCapabilityView.reason_line/1 || format_value/1`); add `DeadlineOutcome.describe/1` before `format_value/1`. Covered by T022.
  Keep every pre-071 term's renderer byte-for-byte (FR-010).
- [X] T034 [US2] Status line (research R7): in `lib/autonomous/web/conversation_rows.ex` `outcome/1`, render `deadline exceeded · last command still running for M min: <shorten(cmd)>` for an `end` with `status: "deadline"` and a non-empty `running`, using `DeadlineOutcome.minutes/1` and `shorten/1`. The command is `input["command"]` for `Bash`, else `ToolSummary.summary/2`; the chip stays the existing deadline chip. Fold it in `lib/autonomous/web/session_status.ex`. Depends on T014, T015 and T026. Run the golden test T010 again after this task.

**Checkpoint**: T016–T024 pass. `mise exec -- mix test` is green, including the golden test. US1 and US2 work together: the operator sees the command from the run report alone and from the conversation file alone (SC-001).

---

## Phase 5: User Story 3 - Sessions know when they end and plan around it (Priority: P3)

**Goal**: Every session prompt states its end time (UTC) and budget in minutes, carries the long-command rule, no longer advises an explicit long timeout, and the bugfix report phases ask for an early draft.

**Independent Test**: Build the prompt for each builder (phase, chunk, remediation, bugfix phase, init). With `now: ~U[2026-12-19 14:52:30Z]` and `deadline_ms: 3_000_000`, each ends with the budget block showing `2026-12-19 15:42 UTC` and `50 min`, and none contains "explicit long `timeout`".

### Tests for User Story 3 ⚠️ (write first, see them fail)

- [X] T035 [P] [US3] Add to `test/autonomous/phase_request_test.exs` and `test/autonomous/implement_prompt_test.exs`, per contracts/session-prompt.md §5:
  - for `build/3` (an sdd phase, a scoped chunk, a bugfix phase, describe), `build_remediation/3` and `build_init/1`, the rendered prompt **ends with** the budget block, after resume, clarify answers and background-retry blocks;
  - `now: ~U[2026-12-19 14:52:30Z]` with `deadline_ms: 3_000_000` gives `2026-12-19 15:42 UTC` and `50 min` (data-model.md "Session time budget": the end time is floored to the minute);
  - a deadline under one minute renders `<1`;
  - a chunk's scaled deadline (`Chunking.deadline_ms/2` above the phase timeout) is the one stated;
  - with no `:deadline_ms`, the budget uses `Config.phase_timeout/0`.
- [X] T036 [P] [US3] Add to `test/autonomous/prompts_test.exs` and `test/autonomous/prompt_terms_coverage_test.exs`:
  - `session_budget` and `report_draft` are registered and their `{{…}}` placeholders are all filled;
  - the headless note holds the one-third rule and the "never start a command that cannot finish" rule;
  - **no** rendered builder output contains "explicit long `timeout`" (SC-003), including a `build/3` call with a non-empty background-retry command list (the `append_background_retry/2` note);
  - bugfix `assess`, `review`, `fix` and `test` carry the draft block naming the phase's report file (`BugDir.file/3`) before the headless note;
  - `analyze` has **no** draft block, only the budget (research R9, plan Complexity Tracking);
  - `{{tool:Bash}}` words resolve.
- [X] T037 [P] [US3] FR-018 guard test, in `test/autonomous/shell_timeouts_test.exs` (create if absent) or the existing session env test: `ShellTimeouts.for_deadline/1` and `PhaseRequest.session_env/1` output are unchanged from pre-071 for a fixed deadline. Assert against literal expected values.

### Implementation for User Story 3

- [X] T038 [P] [US3] Create `priv/prompts/session_budget.md` with the exact text of contracts/session-prompt.md §1 (`{{END_UTC}}`, `{{BUDGET_MIN}}`).
- [X] T039 [P] [US3] Create `priv/prompts/report_draft.md` with the text of contracts/session-prompt.md §3 (`{{REPORT_FILE}}`).
- [X] T040 [US3] Edit `priv/prompts/headless_rule.md` (contracts/session-prompt.md §2): replace the first bullet. Remove "pass an explicit long `timeout`". Add the one-third rule, "never start a command that cannot finish before the end time", and "keep any `timeout` below the time left". Leave every other line unchanged. In the same task, rewrite the inline retry note in `append_background_retry/2` in `lib/autonomous/phase_request.ex` (~line 501) to the text of contracts/session-prompt.md §2a, keeping its heading line and command list unchanged (FR-014). This touches `phase_request.ex`, so T040 is no longer [P] with T042: run T040 before T042.
- [X] T041 [US3] Register `session_budget` and `report_draft` in `lib/autonomous/prompts.ex` (the `~w(...)` list). Depends on T038 and T039.
- [X] T042 [US3] In `lib/autonomous/phase_request.ex` (research R8, data-model.md "Session time budget"):
  - add a `:now` option, default `DateTime.utc_now/0`;
  - append the budget block **last** in `build/3`, `build_remediation/3` and `build_init/1`, from the builder's resolved `deadline_ms` (`opts[:deadline_ms] || Config.phase_timeout()`);
  - end time = `now + deadline_ms` floored to the minute, `YYYY-MM-DD HH:MM UTC`; budget = `div(deadline_ms, 60_000)`, or `<1`;
  - append the draft block to `bug_prompt/6` for `assess`, `review`, `fix` and `test` only, before the headless note.
  Confirm that `RunFeaturePhase`, `ChunkRunner` (scaled), both remediation actions and `lib/autonomous/init/session.ex` already pass their `deadline_ms`. Fix a caller only if one does not (FR-012). Do not touch `ShellTimeouts`, the env, or the permission responder (FR-018). Depends on T040 and T041.

**Checkpoint**: T035–T037 pass; every builder's prompt ends with the budget block. US3 is testable without US1/US2.

---

## Phase 6: User Story 4 - Harness capability check (Priority: P4)

**Goal**: The harness contract document records, for the pinned adapter, whether a shell command's input is available at permission time (Q6) and whether a message can be delivered mid-turn (Q7), each with its observation. No runtime change.

**Independent Test**: `docs/harness-contract.md` has `### Q6` and `### Q7` sections, each with a one-line answer, the observation behind it and the versions row.

- [X] T043 [P] [US4] Add the Q6 probe to `test/integration/harness_contract_test.exs`, next to Q1–Q5 (contracts/harness-probe.md §1): prompt one mutating `Bash` command (`touch q6.txt`; read-only ones such as `echo` raise no request), answer the `:approval_requested`, and write to `tmp/harness-contract-observation.json` under `q6` the request's `tool_call` map (`rawInput`, `title`, `kind`), whether `rawInput.command` is present, and whether a later `tool_call_update` carried it. It calls `Jido.Harness` directly from `test/`.
- [X] T044 [US4] Add the Q7 probe to the same file under `q7`: prompt `sleep 20` in the foreground, call `Jido.Harness.Session.steer(session_id, "reply STEERED when you can")` once its `tool_call` is seen, and record the return value (`{:ok, turn_id}`, `{:error, :unsupported…}` or `{:error, :no_active_turn}`) and whether `STEERED` appears in the turn's output. Same file as T043, so sequential.
- [X] T045 [US4] Run the probes in the container with a logged-in CLI: `mise exec -- mix test --include integration test/integration/harness_contract_test.exs`. This needs the real `claude` CLI and may need the operator, so stop and ask if the environment cannot run it. Read `q6` and `q7` from `tmp/harness-contract-observation.json`. Depends on T043 and T044.
- [X] T046 [US4] Write `### Q6` and `### Q7` in `docs/harness-contract.md` in the format of Q1–Q5 (contracts/harness-probe.md §2): a one-line answer (**yes**, **no** or **workable with a limit**), the observation behind it, the versions row (harness SHA, `claude-agent-acp`, `claude`), and the static reading from research R10 as context only, never as the answer. If the probes cannot run, do not invent an answer. Mark the sections as unresolved with the reason. Depends on T045.
- [X] T047 [US4] Check FR-018: `git diff main -- lib/autonomous/harness.ex lib/autonomous/shell_timeouts.ex lib/autonomous/harness/permission.ex` has no behaviour change, and `grep -rlE 'Jido\.Harness' lib/` still returns only `lib/autonomous/harness.ex`. `harness_boundary_guard_test` covers the second.

**Checkpoint**: Q6 and Q7 are recorded. The next feature can decide from them whether to build remaining-time caps or a wrap-up message.

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: Operator docs, project docs and the full validation sweep.

- [ ] T048 [P] Add the operator guide to `docs/runbook.md`: the deadline reason sentence and where it shows (report, Run Detail, Mission Control, Escalations), the status line, `tool_input` entries and `end.running` in the conversation file, and how to read a `{:deadline_exceeded, …}` record. State that retry and escalation are unchanged.
- [ ] T049 [P] Add a "Session deadline awareness (feature 071)" section to `/Users/castilho/code/github.com/rzcastilho/autonomous/CLAUDE.md`, following the style of 069/070: the new `:tool_input` event, the additive format-3 changes, `RunningCalls`, `DeadlineOutcome`, the `:deadline` signal and `session_gate/3` precedence, chunk row 4, the budget and draft blocks, the `analyze` exception and the Q6/Q7 result. Mention "store schema stays v13" and "no constitution change". Link `specs/071-session-deadline-awareness/`. Also fix the "latest 070" line.
- [ ] T050 Run the full validation:
  - `mise exec -- mix format --check-formatted`;
  - `mise exec -- mix compile --warnings-as-errors`;
  - `mise exec -- mix test`;
  - the guards by name: `design_contract_test`, `conversation_coverage_test`, `harness_boundary_guard_test`, `session_env_inheritance_test`, `session_env_isolation_test`, `prompt_terms_coverage_test`, `harness_name_guard_test`.
  Fix any regression here, not by loosening a guard.
- [ ] T051 Walk through `quickstart.md` §1 (every proof row) and §2 (console check by hand: Run Detail, Mission Control, Escalations, Transcripts and `/live`). Run §4 (incident-shape replay, real CLI) only if the operator agrees, since it spends model cost; SC-004 is already proven hermetically by T024's draft case, so §4 checks only that a real model follows the prompt. Record skipped steps in the task result.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: none. T002 must run before any code change, since it captures pre-071 output.
- **Foundational (Phase 2)**: depends on Setup. It blocks US1 and US2 because both consume `:tool_input`. US3 and US4 do not need it and may start after Setup.
- **US1 (Phase 3)**: depends on Phase 2.
- **US2 (Phase 4)**: depends on Phase 2 and on US1 (T014, T015 for the status line; T012 for `end.running`).
- **US3 (Phase 5)**: depends only on Setup. It can run in parallel with US1/US2.
- **US4 (Phase 6)**: independent of the others. T045 needs the container and a real CLI.
- **Polish (Phase 7)**: after all stories wanted. T049 can start once US1–US3 are settled.

### Within Each Story

- Tests first, and seen failing, then implementation.
- Pure modules (T025, T026) before the code that calls them.
- `phase_result.ex` (T027) → `phase_session.ex` (T028) → gates (T029–T032) → surfaces (T033, T034) → the end-to-end test (T024) goes green.

### Files touched by more than one task (do not parallelize)

- `lib/autonomous/web/conversation_rows.ex`: T014 → T034.
- `lib/autonomous/web/session_status.ex`: T015 → T034.
- `lib/autonomous/phase_result.ex`: T005 (check only) → T027.
- `lib/autonomous/phase_request.ex`: T040 (retry note) → T042.
- `test/integration/harness_contract_test.exs`: T043 → T044.
- `test/autonomous/web/conversation_rows_test.exs`: T009 and T023, so write T023 after T009.

---

## Parallel Examples

### User Story 1 tests

```text
Task: T006 entry tests         test/autonomous/conversation_entry_v3_test.exs
Task: T007 recorder tests      test/autonomous/conversation_recorder_test.exs
Task: T008 class tests         test/autonomous/web/conversation_class_test.exs
Task: T010 golden test         test/autonomous/web/conversation_golden_071_test.exs
```

### User Story 2 pure modules and tests

```text
Task: T016 running_calls_test.exs        Task: T025 lib/autonomous/running_calls.ex
Task: T017 deadline_outcome_test.exs     Task: T026 lib/autonomous/deadline_outcome.ex
```

### Across stories (after Setup)

```text
Developer A: Phase 2 → US1 → US2
Developer B: US3 (prompts, phase_request.ex)
Developer C: US4 (probes and docs)
```

---

## Implementation Strategy

### MVP First (User Story 1 only)

1. Phase 1 Setup (T001–T003), capturing the golden output before any change.
2. Phase 2 Foundational (T004–T005).
3. Phase 3 US1 (T006–T015).
4. **Stop and validate**: a `FakeAcp` session whose late input and a still-running call both show up in the file and the console, and the golden file renders unchanged.

### Incremental Delivery

1. Setup + Foundational → the event exists.
2. US1 → every tool call shows its command (the transcript post-mortem). Mergeable alone.
3. US2 → the deadline reason (the issue's acceptance). Needs US1.
4. US3 → prevention by prompt. Independent, mergeable alone.
5. US4 → the Q6/Q7 record. Documentation only.
6. Polish → docs and the full sweep.

### Notes

- [P] tasks touch different files and depend on no unfinished task.
- Retry, escalation, terminal status, shell caps, the permission responder and the store schema (v13) must stay unchanged. A task that seems to need one of these is a spec question to raise, not to work around.
- `analyze` is deliberately excluded from the draft block (research R9); FR-015 and US3 AS3 were amended at `/speckit-analyze` to match.
- Commit after each task or logical group.
