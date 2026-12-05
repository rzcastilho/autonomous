# Feature Specification: Harness contract v3

**Feature Branch**: `065-harness-contract-v3`

**Created**: 2026-11-30

**Status**: Draft

**Input**: User description: "Move the harness boundary from the pinned `jido_harness` v0.1.0 plus the `jido_claude` fork to `jido_harness` v3 (Agent Client Protocol), with Claude Code as the only harness and no change in what a run does. This is the first of five stacked features that add Codex, Gemini and Antigravity."

## Context

The per-provider adapter packages (`jido_claude`, `jido_codex`, `jido_gemini`) were archived upstream on 2026-07-17. `jido_harness` v3 carries every provider itself and talks to each one over the Agent Client Protocol (ACP). The `:antigravity` provider exists only on the `main` branch (45 commits past tag `v3.0.0-rc.1` on 2026-11-30), so the pin is a `main` commit.

The v3 contract differs from the one this project observed and recorded in `docs/harness-contract.md`:

| Today | v3 |
|---|---|
| `Jido.Harness.run_request(:claude, request, [])` returns a lazy event stream; the SDK transport is linked to the caller | `Jido.Harness.run/3`, `Run.start/stream/await/cancel`, `Session.*`; runs are supervised by the harness application |
| `permission_mode: :bypass_permissions` | A finite run denies every permission request unless `approval_mode: :auto_approve`, which the Claude provider does not accept |
| `allowed_tools`, `disallowed_tools`, `max_turns` | Refused for the Claude provider |
| Launch environment and inline `--settings` through `metadata["claude"]` | Per-request `env` (overlay on the node environment); no `--settings` |
| `:usage` event with `cost_usd` | Token counts as the provider supplies them; no cost field from the harness |
| `:tool_call` and `:tool_result` with `name`, `input`, `call_id`, `is_error` | Raw ACP update payloads |
| `:session_completed` / `:session_failed` with a `subtype` | `:run_completed`, `:run_failed`, `:run_cancelled` with a stop reason or an error |
| Every raw CLI frame and stderr line through `SdkProxy` | `Event.raw` is the ACP message; stderr arrives as a provider event |
| One line up to 16 MiB | One ACP frame up to a configurable limit, 1 MiB by default |

This feature changes the boundary only. Per-phase harness choice is feature 066; the other harnesses are 067 to 069.

## Clarifications

### Session 2026-11-30

- Q: When the harness asks permission for one of the headless exclusions (`Agent`, `Task`, `ScheduleWakeup`, `Monitor`), is it denied or granted? → A: Denied by the permission responder; every other request is granted. If the observation shows these tools raise no permission request, the exclusion falls back to the prompt rule and the contract document says so.
- Q: Is the ACP frame limit raised to keep 6 MB attachments, or kept at the 1 MiB default with a lower attachment limit? → A: The frame limit is set explicitly to 16 MiB; the attachment per-file limit stays 6 MB and is derived from the frame limit.
- Q: Does SC-001 need a real Claude CLI run, or is the hermetic dry run enough? → A: Both. The hermetic dry run passes in the default suite through the fake ACP executable, and one real LedgerLite run in the container is recorded once before merge.
- Q: Is the five-question observation a repeatable test or a one-off manual record? → A: An opt-in integration test (`--include integration`, real CLI in the container) asserts the five answers; the contract document records the run that produced them.
- Q: With tokens but no reported cost, is the phase cost the fixed per-phase estimate or tokens × a configured price? → A: Tokens × a configured price per model; a model with no configured price falls back to the per-phase estimate. Three labels: reported, from tokens, estimate.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - The new contract is observed before anything is built on it (Priority: P1)

A maintainer runs a real Claude session through the v3 harness inside the container and records what was observed. `docs/harness-contract.md` is rewritten from that observation. Five questions have a recorded answer, each with the evidence that settles it:

1. How a Claude session runs unattended with its permission requests answered by the orchestrator (granted, except the four headless exclusions), and whether those four tools raise a permission request at all.
2. Whether a prompt that starts with a Spec Kit skill name (`/speckit-plan`) invokes the skill.
3. Whether the usage data carries a cost, and which model identifiers are accepted.
4. Whether the shell time limits delivered through the session environment take effect without `--settings`.
5. What a shell tool call and its result look like, and whether the CLI's stderr wording still reaches the orchestrator.

**Why this priority**: The project's rule is that the pure logic never depends on a guessed external contract. Questions 1 and 2 decide whether the migration is possible at all.

**Independent Test**: Run the opt-in observation test (`mise exec -- mix test --include integration`, real CLI in the container); it asserts the five answers. Read the rewritten contract document. Each of the five questions has an answer, the test run that produced it, and the harness commit it was observed on.

**Acceptance Scenarios**:

1. **Given** the v3 harness at the pinned commit, **When** the observation is complete, **Then** `docs/harness-contract.md` records the pin, the request fields accepted by the Claude provider, the event types seen and the answers to the five questions.
2. **Given** question 1 or question 2 has no workable answer, **When** the observation ends, **Then** the feature stops, nothing else in it is built, and the document records the reason.
3. **Given** an answer that depends on a version (CLI, ACP adapter package, harness commit), **When** it is recorded, **Then** the version is recorded with it.
4. **Given** a later pin bump, **When** the opt-in observation test runs against the new commit, **Then** it fails naming the question whose answer changed. The default test suite does not run it.

---

### User Story 2 - A run behaves as it does today (Priority: P1)

An operator starts a backlog run or a single-spec run. Every phase, implement chunk, remediation, auto-remediation, pull-request description and init session runs through the v3 harness. Outcomes, gates, retries, checkpoints, the report and the pull request are what they were before. A session still works unattended: no permission request stops it, and only the four headless exclusions are denied.

**Why this priority**: The migration has no value for an operator on its own. Its acceptance is that nothing they rely on changed.

**Independent Test**: Run the hermetic LedgerLite dry run (through the fake ACP executable) and compare terminal statuses, gate decisions and the report with the result before the feature. Run one real LedgerLite backlog run in the container and record its outcome. Run the existing container smoke checks.

**Acceptance Scenarios**:

1. **Given** the LedgerLite backlog, **When** it runs after the migration, **Then** every feature reaches the same terminal status as before, the seeded clarify trap escalates and the constitution Critical halts.
2. **Given** a session that needs to write files and run shell commands, **When** it runs, **Then** no permission request is denied and none waits for a person.
3. **Given** a phase whose session reports success with tool calls still unreturned, **When** it ends, **Then** the incomplete-session gate fails it as today.
4. **Given** a session that ends off the orchestrator's branch, **When** it ends, **Then** the branch-drift gate fails it as today.
5. **Given** a shell command the CLI moved to the background, **When** the session ends, **Then** the phase fails as a backgrounded command as today.
6. **Given** a session that is resumed at a checkpoint or retried once, **When** it starts, **Then** it starts as a fresh session, as today.

---

### User Story 3 - A runaway or dead session is still shut down cleanly (Priority: P1)

A session that passes its deadline is stopped by the orchestrator, the agent CLI process and its children are gone, and the phase fails with the deadline reason. A session whose CLI dies at startup or mid-run is reported within seconds as a session death with an excerpt of what the CLI printed, and is retried once. A supersession drain still waits for the session boundary and never kills a worker.

**Why this priority**: These guarantees came from incidents (an orphaned CLI, a phase silently re-run, a start that hung to the deadline). The v3 process model is different, so each one must be proved again.

**Independent Test**: Run a session with a short deadline against a harness that never finishes; check the process table afterwards. Run one whose CLI exits at startup; check the reason and the timing.

**Acceptance Scenarios**:

1. **Given** a session that outlives its deadline, **When** the deadline fires, **Then** the run is cancelled through the harness, no agent CLI process of that session remains, and the phase fails naming the deadline.
2. **Given** a deadline and the call that waits for the session, **When** both are set, **Then** the deadline always fires first.
3. **Given** an agent CLI that exits during startup, **When** the session is started, **Then** the phase fails as a session death (`start_failed`) within seconds with an excerpt of the CLI's stderr, and is retried once.
4. **Given** an agent CLI that exits after its first event, **When** it exits, **Then** the phase fails as a session death (`ended_early`) and is retried once, never under a supersession drain.
5. **Given** the orchestrator process that drives a session dies, **When** it dies, **Then** the agent CLI process does not outlive it.
6. **Given** a phase call that returns without a new history entry, **When** it returns, **Then** the phase fails as today; the harness never re-runs a phase on its own.

---

### User Story 4 - Every session is still recorded and shown live (Priority: P1)

Each session's conversation is recorded in full and shown on the live page, in Transcripts and in Run Detail: text, thinking, each tool call with its result, token usage, CLI stderr and the end of the session. Credentials are masked. Conversations recorded before this feature still open.

**Why this priority**: The record is the operator's only view into an unattended session, and the recording path is the part of the code most tied to the old contract.

**Independent Test**: Run one phase. Open its conversation live and after it ended. Open a conversation recorded before the feature.

**Acceptance Scenarios**:

1. **Given** a running session, **When** the live page is open, **Then** rows appear as the session produces them and the status line shows the model, the token figures and the current activity.
2. **Given** a finished session, **When** its conversation is opened from Run Detail, **Then** every tool call is paired with its result, and an error result is marked as an error.
3. **Given** a conversation file written in format 1 or 2, **When** it is opened, **Then** it renders as before.
4. **Given** a conversation file with a format number this build does not know, **When** it is opened, **Then** it is refused naming the number.
5. **Given** a credential value in a tool result or a stderr line, **When** the entry is written, **Then** the value is masked.
6. **Given** a signal the old record showed and the new contract does not carry, **When** the feature is delivered, **Then** the contract document lists it as no longer shown.

---

### User Story 5 - Settings the new contract cannot honour are not silently kept (Priority: P2)

Three things the orchestrator set on every session have no place in the new contract: the turn limit on implement, the allowed and disallowed tool lists, and the inline settings channel. Each one is either delivered another way that the observation proved, or removed and documented. None is passed along to be ignored.

**Why this priority**: A value the system will not act on must not look as if it were in force.

**Independent Test**: Read the request built for an implement chunk. It contains no field the Claude provider refuses. Read the contract document for each of the three.

**Acceptance Scenarios**:

1. **Given** an implement chunk, **When** its request is built, **Then** it carries no turn limit, and the chunk deadline is the bound on its length.
2. **Given** the tools a headless session must not use (`Agent`, `Task`, `ScheduleWakeup`, `Monitor`), **When** the harness asks permission to use one of them, **Then** the permission responder denies the request. If the observation shows these tools raise no permission request, the contract document states that the exclusion relies on the prompt rule alone.
3. **Given** the shell time limits, **When** a session runs, **Then** they reach the CLI through the session environment and still derive from the session deadline.
4. **Given** a session whose turn count ran out under the old contract, **When** an old record with that reason is rendered, **Then** it still renders.

---

### User Story 6 - Cost shows what is known (Priority: P2)

The cost figure of a phase is the provider's own figure when the session reports one. When it reports token counts only, the figure is the token counts multiplied by the configured price of the session's model. When that model has no configured price, or no tokens were reported, the figure is the configured per-phase estimate. The report and the console say which of the three a figure is: reported, from tokens, or estimate.

**Why this priority**: Cost is informational and never stops a run, but a figure that is an estimate must not read as a measurement.

**Independent Test**: Run a phase three times through the fake ACP executable: once reporting a cost, once reporting only tokens for a priced model, once reporting only tokens for an unpriced model. Read the report; each figure has its label.

**Acceptance Scenarios**:

1. **Given** a session that reports a cost, **When** the phase is accounted, **Then** that cost is used and marked as reported.
2. **Given** a session that reports tokens only and a model with a configured price, **When** the phase is accounted, **Then** the cost is the token counts (input, output, cache read, cache write) multiplied by that price, marked as from tokens, and the token counts are recorded.
3. **Given** a session that reports tokens only and a model with no configured price, or a session that reports no tokens, **When** the phase is accounted, **Then** the per-phase estimate is used and marked as an estimate, and any token counts are still recorded.
4. **Given** a record written before this feature with an actual or estimated cost, **When** it is rendered, **Then** it renders with its original label.

### Edge Cases

- A single ACP frame larger than the frame limit (16 MiB) ends the session, and the failure names the limit. The limit is set so that reading the largest allowed attachment (6 MB per file) fits.
- The harness reports a permission request for a tool this project did not expect. It is granted; the container is the boundary. Only the four headless exclusions are denied.
- The CLI warns on stderr that the workspace is not trusted. The warning is still collected and still only warns.
- The harness application is not running when a session is requested. The phase fails as a session death, not as a crash of the caller.
- The host has an older container image without the ACP adapter package. The start refuses with the image's missing piece named, before any run.
- The build machine has no C++ compiler. The harness native helper cannot build; the image build fails naming the step.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The project MUST depend on `jido_harness` at one pinned `main` commit that contains the `:antigravity` provider, and MUST NOT depend on `jido_claude`, `claude_agent_sdk`, or any other per-provider adapter package.
- **FR-002**: `docs/harness-contract.md` MUST be rewritten from an observed run and MUST record the pin, the accepted request fields, the event types, and the answers to the five questions of User Story 1. An opt-in integration test (excluded from the default suite) MUST assert those five answers against the real CLI, so a pin bump repeats the observation.
- **FR-003**: Exactly one module MUST name the harness library. Every session-driving site (phase, implement chunk, remediation, auto-remediation, describe, init) MUST go through it. A guard test MUST fail when any other module calls the harness.
- **FR-004**: That module MUST translate harness events into the vocabulary the result fold already reads (text, tool call with name, input and call id, tool result with output, call id and error flag, usage, completion, failure), so that the gates read the same signals as today.
- **FR-005**: A session MUST run unattended, by the means User Story 1 proved. The permission responder MUST deny a request for `Agent`, `Task`, `ScheduleWakeup` or `Monitor` and MUST grant every other request; no request may wait for a person.
- **FR-006**: The session deadline MUST stay with the orchestrator, MUST stop the run through the harness, MUST fire before the waiting call's own timeout, and MUST leave no agent CLI process behind.
- **FR-007**: A CLI death at startup or mid-run MUST be reported as a session death with its kind and a stderr excerpt within seconds, and MUST be retried once under the existing rules.
- **FR-008**: The supersession drain MUST keep its drain-don't-kill behaviour at every session boundary.
- **FR-009**: Every session MUST be recorded from harness events into the conversation file in a new format number. Formats 1 and 2 MUST stay readable; an unknown number MUST be refused.
- **FR-010**: The recorder MUST NOT block or slow the session, MUST mask credentials, and MUST keep the stderr head and tail bounds.
- **FR-011**: The request MUST NOT carry a turn limit or tool lists. The implement prompt and documents MUST NOT describe a turn limit as in force.
- **FR-012**: The session's launch environment (shell time limits, path prefix) MUST reach the CLI. The publishing credentials, declared-environment and run-defaults variables MUST stay out of every session.
- **FR-013**: Cost MUST use the provider's figure when present. Otherwise it MUST be the reported token counts multiplied by a per-model price configured in one place. A model with no configured price, or a session with no token counts, MUST fall back to the per-phase estimate. The report and console MUST label each figure as reported, from tokens, or estimate.
- **FR-014**: The ACP frame limit MUST be configured explicitly at 16 MiB (the harness default of 1 MiB MUST NOT apply). The attachment per-file limit MUST be derived from it and MUST stay 6 MB, so operators see the same attachment limits as before.
- **FR-015**: Every image MUST contain the Claude ACP adapter package at a pinned version, and the build tools the harness native helper needs. A guard MUST check the pin.
- **FR-016**: Hermetic tests MUST drive sessions through a fake ACP executable. The default test suite MUST NOT need a real CLI or network.
- **FR-017**: Records written before this feature (outcomes, reasons, conversations) MUST load and render.
- **FR-018**: The constitution MUST be amended where it names the harness boundary and the technology stack.

### Key Entities

- **Harness contract**: the observed behaviour of the pinned harness and the Claude provider, recorded in `docs/harness-contract.md`.
- **Session request**: what the orchestrator asks of one session (prompt, working directory, model, environment).
- **Session event**: one normalized event the result fold and the recorder read.
- **Conversation file**: the per-session record under the transcript root; gains a third format.
- **Model price**: per-model price per token class (input, output, cache read, cache write), configured in one place; used only when a session reports tokens without a cost.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: The hermetic LedgerLite dry run (default suite, fake ACP executable) ends with the same terminal status for each of its features as before the feature. One real LedgerLite run in the container, recorded once before merge, also ends with those statuses: the seeded clarify trap escalates and the constitution Critical halts.
- **SC-002**: After a deadline stop, zero agent CLI processes of that session remain within 15 seconds.
- **SC-003**: A CLI that dies at startup is reported in under 10 seconds.
- **SC-004**: 100% of session-driving sites produce a conversation record (the coverage guard passes).
- **SC-005**: The default test suite passes with no real CLI and no network.
- **SC-006**: A search of the source tree finds the harness library named in one module only.
- **SC-007**: All existing container smoke checks pass on the new image.

## Assumptions

- Claude Code stays the only harness in this feature; the harness is not selectable by an operator until feature 066.
- The pin is a commit on a branch that is still changing. Bumping it is a deliberate act: the opt-in observation test is re-run against the new commit, and the contract document is updated.
- No store schema change is needed; the conversation file format is versioned in the file.
- If User Story 1 finds no way to run Claude unattended or to invoke a skill, the fallback is to keep the current pin and write adapters in this repository. That fallback is a different feature and is not specified here.
- Model identifiers stay `opus` and `sonnet` if the observation shows they are accepted; otherwise the full identifiers are configured in one place and the operator-facing names do not change.
