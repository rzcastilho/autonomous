# Feature Specification: Session Deadline Awareness and Post-Mortem

**Feature Branch**: `071-session-deadline-awareness`

**Created**: 2026-12-19

**Status**: Draft

**Input**: User description: "Issue #99 — Session deadline awareness and post-mortem (combines #94 and #98)"

## Background

Every harness session runs under a wall-clock deadline the orchestrator enforces (the phase
timeout, 50 min by default; implement chunks scale per task). Two real runs failed the same way:
a session started a long command mid-session, the command was still running (or finished too
late) when the deadline fired, the phase's report or artifact was never written, and the phase
failed as a bare `{phase, :error}`.

- `r000020` / feature 105, phase `test`: a ~40 min chained Playwright run was still running at
  the deadline. No output, no report.
- `r000021` / feature 106, phase `assess` (last attempt): a 37 min timing run finished 20 s before
  the deadline, too late to write `assessment.md`.

Afterwards nothing said what the running command was: every recorded Bash call in the
conversation file shows an empty input, and a call still running when the session ends leaves no
input at all. The run report showed `{:test, :error}`, not a deadline.

Three gaps, in the order the issue ranks them:

1. **Transcripts drop tool-call input (#94).** The input of a tool call arrives late and is never
   recorded, so the conversation file cannot say what a command was.
2. **The deadline outcome is invisible.** A phase cut by the deadline is reported like any other
   error.
3. **Sessions don't know their time budget (#98).** The session is never told when it ends; its
   shell command caps are sized from the whole deadline counted from when each command starts, so
   a command started late can outlive the session; and the headless note tells sessions to pass an
   explicit long timeout.

## Clarifications

### Session 2026-12-19

- Q: Should US4 (cap lowering, wrap-up message) be built here, or only checked? → A: Only checked and
  recorded in the harness contract document; building either part is a later feature.
- Q: Which console surfaces show the deadline outcome? → A: The feature/phase end reason (run
  report, Run Detail, Mission Control, Escalations) and also the conversation's sticky status
  line on `/live` and Transcripts.
- Q: Should the deadline reason say how long the still-running command had been running? → A:
  Yes — in the reason and on the conversation status line.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Recorded tool calls show what they ran (Priority: P1)

An operator reading a session's conversation (Transcripts, Run Detail, `/live`, or the
conversation file itself) sees for every tool call what it was asked to do — for a shell command,
the command line — including a call that was still running when the session ended.

**Why this priority**: Every other part of this feature depends on it. Without the input, no
surface can name the command a deadline cut, and today every shell call reads as an empty
`Bash()`. It is also useful on its own for any post-mortem, deadline or not.

**Independent Test**: Run a session (fake agent) whose tool calls deliver their input only in a
later update; one call completes, one is still running when the session is stopped. Read the
conversation file back: both calls carry their input; the console renders `Bash(<command>)` for
both.

**Acceptance Scenarios**:

1. **Given** a tool call whose input arrives after the call is announced, **When** the call
   completes, **Then** the recorded conversation holds the call's full input and the console row
   reads `Bash(<command>)`, not `Bash()`.
2. **Given** a tool call still running when the session ends by deadline, drain or session death,
   **When** the conversation is closed, **Then** the conversation holds that call's last known
   input and marks the call as still running at session end.
3. **Given** a tool-call input containing a credential or a binary payload, **When** it is
   recorded, **Then** the credential is masked and the binary payload is replaced by the same
   placeholder used elsewhere in recorded conversations.
4. **Given** a conversation file written before this feature, **When** it is read back, **Then**
   it renders exactly as it does today.

---

### User Story 2 - A deadline end is reported as a deadline, with the running command (Priority: P2)

When a phase ends because its session hit the deadline, the operator sees that it was a deadline,
how long the deadline was, and which command was still running — in the run report
(`Report.format_reason/1`), Run Detail, Mission Control and Escalations — without opening the
conversation; and a reader who does open the conversation sees the same on its sticky status
line.

**Why this priority**: This is the post-mortem the issue's acceptance asks for. It turns
`{:test, :error}` into an actionable reason and depends only on User Story 1.

**Independent Test**: Drive a phase whose fake session never finishes before a short deadline
while a shell call is still open. The run report, Run Detail, Mission Control and Escalations
each read "deadline exceeded after N min (last command still running for M min: <command>)",
and the session's conversation status line shows `deadline exceeded` with the same command and
running time.

**Acceptance Scenarios**:

1. **Given** a phase cut at its deadline with one shell command still running, **When** the
   feature ends, **Then** the run report, Run Detail, Mission Control and Escalations show
   "deadline exceeded after N min (last command still running for M min: <command>)", N being
   the deadline that applied and M how long the command had been running when the session was
   cut.
2. **Given** a phase cut at its deadline with no tool call running, **When** the feature ends,
   **Then** the same surfaces show "deadline exceeded after N min" with no command clause.
3. **Given** a running command longer than the surface can show, **When** it is rendered,
   **Then** it is shortened with a visible ellipsis and the full command stays readable in the
   conversation.
4. **Given** a record written before this feature that ended `{phase, :error}`, **When** it is
   shown, **Then** it renders exactly as it does today.
5. **Given** the conversation of a session cut at its deadline, **When** it is viewed live on
   `/live` or afterwards in Transcripts, **Then** its sticky status line shows `deadline exceeded`
   with the command still running and its running time, read from the recorded conversation
   alone.

---

### User Story 3 - Sessions know when they end and plan around it (Priority: P3)

Every session is told the absolute time it will be stopped and its total budget in minutes, and
is given a rule for long commands: write the phase's report or artifact before starting any
command expected to take more than about a third of the remaining time, and never start a
command that cannot finish before the deadline. Phases that produce a report write a draft early
and update it after each long check.

**Why this priority**: This prevents the failure instead of explaining it. It is ranked after the
post-mortem because its effect depends on the model following prompt guidance, while P1 and P2
are deterministic.

**Independent Test**: Build the prompt for each session kind (phase, implement chunk,
remediation, bugfix phase) and check it names the session's end time and budget, carries the
long-command rule, and no longer advises an explicit long timeout. For a report-producing phase,
check the prompt asks for an early draft.

**Acceptance Scenarios**:

1. **Given** any session the orchestrator starts, **When** its prompt is built, **Then** it states
   the absolute end time and the total minutes the session has, computed from the deadline that
   session actually runs under (phase timeout, or the scaled chunk deadline).
2. **Given** the shared headless note, **When** it is rendered, **Then** it gives the long-command
   rule and no longer tells the session to pass an explicit long timeout.
3. **Given** a phase that writes a report file (bugfix `assess`, `review`, `fix`, `test`),
   **When** its prompt is built, **Then** it asks for a draft report written early and updated
   after each long check, so a deadline leaves at least the draft. (`analyze` is excluded: it is
   read-only and reports only in its final message, so it gets the time budget but no draft.)
4. **Given** a session whose deadline fires after the draft is written, **When** the phase ends,
   **Then** the draft is present in the worktree for the post-mortem (the phase still fails as a
   deadline; the draft is evidence, not a pass).

---

### User Story 4 - Harness capability check for remaining-time caps and a wrap-up nudge (Priority: P4)

Two stronger protections — lowering a shell command's time cap to the time remaining in the
session minus a headroom, and sending a wrap-up message some minutes before the deadline — depend
on harness capabilities not yet confirmed (in the current adapter a command's input arrives empty
at permission time, and sending a message mid-turn may not be supported). This feature only
checks both capabilities and records the result, so a later feature can build them on known
ground. Neither protection is built here.

**Why this priority**: Cheap, and it removes the uncertainty that would otherwise make a
follow-up feature conditional. The issue's acceptance is met by US1–US3 without it.

**Independent Test**: The harness contract document states, for the pinned adapter version,
whether a shell command's input is available at permission time and whether a message can be
delivered to a session mid-turn, each with the observation that supports it.

**Acceptance Scenarios**:

1. **Given** the pinned harness adapter, **When** this feature ships, **Then** the harness
   contract document records whether a shell command's input is available at permission time,
   with the observation behind it.
2. **Given** the pinned harness adapter, **When** this feature ships, **Then** the harness
   contract document records whether a message can be delivered to a session mid-turn, with the
   observation behind it.
3. **Given** either finding, **When** this feature ships, **Then** command caps and session
   messaging behave exactly as before.

---

### Edge Cases

- A tool call's input is updated several times: the last non-empty input wins.
- A call never receives any input: recorded as empty, rendered as today (`Bash()`); a deadline
  reason then names no command rather than an empty one.
- Several calls are still running at session end: all are recorded as running; the deadline
  reason names the most recently started one.
- The session ends by drain or session death rather than deadline: running calls are still
  recorded (US1), but the reason stays the drain or session-death reason (US2 applies only to
  deadline ends).
- An implement chunk is cut by its deadline: the chunk's scaled deadline is the N reported, and
  the chunk's own conversation names the command.
- Remaining time at session start is already shorter than the long-command threshold (a very
  short deadline): the prompt still states the budget; the rule then forbids any command that
  cannot finish in time.
- The orchestrator's clock and the session's clock agree only to within container clock skew: the
  end time is stated in UTC with minute precision and the budget in whole minutes.
- A deadline end with a retry: deadline ends keep today's retry behaviour; this feature changes
  only what is recorded and shown, and what the session is told.

## Requirements *(mandatory)*

### Functional Requirements

**Recording tool-call input (US1)**

- **FR-001**: The conversation recording MUST keep each tool call's input as finally known,
  including input that arrives only after the call was announced.
- **FR-002**: When a session ends by deadline, drain or session death, the recording MUST keep the
  last known input of every tool call that has not returned, marked as still running at session
  end, together with when the call started, so its running time at session end can be computed.
- **FR-003**: Recorded input MUST pass through the same credential masking and binary-payload
  stripping that already apply to recorded tool output.
- **FR-004**: Console conversation views MUST render a shell call with its command
  (`Bash(<command>)`) using the recorded input, and mark a call still running at session end.
- **FR-005**: Conversation files written before this feature MUST read and render unchanged;
  existing conversation readers MUST accept files written after it.
- **FR-006**: Recording input MUST NOT change any gate or phase outcome; gates keep reading the
  input they already see.

**Deadline outcome (US2)**

- **FR-007**: A phase or implement chunk ended by the orchestrator's session deadline MUST end
  with a reason that identifies it as a deadline end, carries the deadline in minutes and, when
  known, the command still running (from FR-002) and how long it had been running when the
  session was cut.
- **FR-008**: The run report, Run Detail, Mission Control and Escalations MUST render that
  reason as "deadline exceeded after N min (last command still running for M min: <command>)",
  omitting the parenthetical when no command is known. M is in whole minutes; under one minute
  renders as "<1 min".
- **FR-008a**: The conversation recording MUST note that the session ended by deadline, and the
  conversation's sticky status line (`/live`, Transcripts) MUST show `deadline exceeded`, the
  command still running and its running time, derived from the recorded conversation alone (so a conversation viewed
  without its run record still tells the truth).
- **FR-009**: A rendered command MUST be credential-masked and shortened with a visible ellipsis
  when too long for the surface; the full command remains in the conversation.
- **FR-010**: Records written before this feature MUST render as they do today.
- **FR-011**: Deadline ends MUST keep today's retry and escalation behaviour.

**Deadline-aware sessions (US3)**

- **FR-012**: Every session prompt the orchestrator builds (phase, implement chunk, remediation,
  auto-remediation, bugfix phase, describe) MUST state the session's absolute end time (UTC) and
  its total budget in minutes, derived from the deadline that session runs under.
- **FR-013**: The shared headless note MUST tell the session to write its report or artifact
  before starting any command expected to take more than about a third of the remaining time,
  and never to start a command that cannot finish before the end time.
- **FR-014**: No session prompt — the shared headless note and the background-retry note
  included — MUST advise passing an explicit long timeout; any timeout advice MUST be bounded by
  the remaining time.
- **FR-015**: Prompts for phases that write a report file (bugfix `assess`, `review`, `fix`,
  `test`) MUST ask for a draft report written early and updated after each long check. `analyze`
  is excluded: it is read-only by contract and reports only in its final message, so a file
  draft would break its read-only rule; it receives the time budget (FR-012) only.

**Capability check (US4)**

- **FR-016**: The feature MUST determine, for the pinned harness adapter, whether a shell
  command's input is available at permission time, and record the finding with its supporting
  observation in the harness contract document.
- **FR-017**: The feature MUST determine, for the pinned harness adapter, whether a message can be
  delivered to a session mid-turn, and record the finding with its supporting observation in the
  harness contract document.
- **FR-018**: The feature MUST NOT change command time caps or send any mid-session message;
  building either protection is left to a later feature.

### Key Entities

- **Tool call record**: one tool call in a session's conversation — name, start time, final known
  input, output when returned, error flag, and whether it was still running when the session
  ended.
- **Deadline end reason**: the outcome of a phase or chunk the deadline cut — phase, deadline in
  minutes, and the command still running with its running time (both optional).
- **Session time budget**: the absolute end time and total minutes a session is given, derived
  from the deadline it runs under; stated in its prompt.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: For a session cut by its deadline, an operator can name the command that was running
  from the run report alone, and from the conversation file alone, in 100% of cases where the
  command's input reached the orchestrator.
- **SC-002**: 0 recorded shell calls render as an empty `Bash()` when their input was delivered
  by the harness at any time before the session ended.
- **SC-003**: 100% of session prompts state the end time and total budget, and none advise an
  unbounded long timeout.
- **SC-004**: In a replay of the `r000020`/`r000021` failure shape (long command running at the
  deadline in a report-producing phase), a session following the prompt leaves at least a draft
  report in the worktree.
- **SC-005**: Pre-feature run records and conversation files render byte-identically to before.

## Assumptions

- No store schema change is expected: the deadline end reason is a new reason term stored where
  reasons already live, and tool-call input is an additive field of the existing conversation
  format. If planning shows a format bump is needed, older formats keep being read.
- "Last command still running" means the most recently started tool call that has not returned;
  for non-shell tools the tool summary is shown instead of a command line.
- The end time is stated in UTC; minute precision is sufficient.
- Deadline lengths and the phase timeout/chunk scaling are unchanged; this feature only tells the
  session about them and reports them.
- Out of scope: changing whether a deadline end is retried, treating a draft report as a pass,
  recovering the output of the command the deadline cut, and building remaining-time command caps
  or a wrap-up message (US4 only checks them).
- Source issues #94 and #98 are closed in favour of #99; their observations are summarized in
  Background.
