# Feature Specification: Drain is honoured at every retry

**Feature Branch**: `069-drain-on-retry`

**Created**: 2026-12-16

**Status**: Draft

**Input**: User description: "Drain request is honoured at every re-dispatch point of the implement chunk loop (GitHub issue #90)." Full description, evidence and acceptance list: GitHub issue #90.

## Context

Feature 026 added the drain: when a new run supersedes an old one, the old run's workers are asked
to stop at their next boundary ("drain, don't kill"), and the new run waits for them, bounded by
the current session's deadline plus a grace period. A worker that is still busy after that bound
makes the new run refuse to start (`drain_timeout`).

The implement step's chunk loop honours a pending drain only after a session that **succeeded**.
A session that reached its deadline (with or without progress), failed transiently, or ended on a
backgrounded command makes the loop start another session of the same scope, even with a drain
pending. That new session carries a fresh deadline (50 minutes or more), so the drain bound is
missed and the superseding run is refused. The session that died (034) is the one retry path that
already checks the drain.

Observed on 2026-12-16 (guitar-ritual, run `r000015`, feature 045): one task could not pass, so
each implement session reached its 50-minute deadline. A drain was requested during attempt 2 and
confirmed as latched; the code would have started attempt 3. The operator cut the loop by lowering
`implement_no_progress_limit` to 1 in the running node.

The phase-level retry (one fresh session for a phase that failed transiently, ended on a
backgrounded command, ended with work outstanding, or left its artifact as an unfilled template)
has the same gap: only its session-death retry checks the drain. So does the pre-phase remediation
step a resume runs with operator guidance: its transient retry ignores the drain, and after it
succeeds the target phase starts without a drain check. The remaining retry sites already honour
it: the session-death retry used by auto-remediation and pre-phase remediation, and the
auto-remediation loop itself.

## Clarifications

### Session 2026-12-16

- Q: With a drain pending, an implement session times out without progress and this also reaches the no-progress limit (or the session ceiling). Which outcome should the feature get? → A: The failure wins: the feature fails as stuck (or on the session ceiling) by name (US2 scenarios 2–3, FR-002).
- Q: With a drain pending, a non-implement phase ends in a state that would earn one retry session today, and the retry is suppressed. How should the feature end? → A: Halted as superseded, resumable at that phase, the same as a drain at a phase boundary (US4, FR-006).

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Superseding a run whose implement sessions keep timing out (Priority: P1)

An operator sees a run stuck in implement: every session reaches its deadline on a task it cannot
finish. The operator starts a fresh run (or resumes/continues with force) to replace it. The old
worker finishes its current session, records it, and stops. No further session starts. The new
run starts as soon as that current session ends.

**Why this priority**: A stuck run is the run an operator most wants to stop, and today it is the
one that cannot be stopped. Each extra session also costs money on work the operator asked to stop.

**Independent Test**: Drive the implement chunk loop with a drain pending and a session that ends
at its deadline. The loop stops without dispatching another session, and the feature ends halted
as superseded.

**Acceptance Scenarios**:

1. **Given** a drain is pending, **When** an implement session ends at its deadline after it
   completed at least one task, **Then** no further session starts and the feature ends halted as
   superseded.
2. **Given** a drain is pending, **When** an implement session ends at its deadline without
   progress and the no-progress streak is still below its limit, **Then** no further session
   starts and the feature ends halted as superseded.
3. **Given** a drain is pending, **When** an implement session fails transiently, **Then** no
   further session starts and the feature ends halted as superseded.
4. **Given** a drain is pending, **When** an implement session ends on a backgrounded command for
   the first time in its scope, **Then** no corrective re-dispatch starts and the feature ends
   halted as superseded.
5. **Given** a superseding run waits on this worker, **When** the current session ends in any of
   the cases above, **Then** the wait returns success within that session's deadline plus grace,
   and the superseding run starts.

---

### User Story 2 - Real failures still win over the drain (Priority: P1)

An operator reading the old run's record after a supersession sees the real reason a feature
stopped when that reason is a genuine failure, not a generic "superseded".

**Why this priority**: A drain must not hide a failure the operator needs to act on.

**Independent Test**: Drive the loop with a drain pending and, in turn, branch drift, a missing
dependency, a genuine session error, a second backgrounding, a second session death, a
no-progress streak that reaches its limit, and a reached session ceiling. Each one ends with its
own named reason, exactly as it does without a drain.

**Acceptance Scenarios**:

1. **Given** a drain is pending, **When** a session drifted off its branch, named a missing
   dependency, or failed with a non-transient error, **Then** the feature ends with that named
   reason, as today.
2. **Given** a drain is pending, **When** a session ends at its deadline without progress and this
   reaches the no-progress limit, **Then** the feature fails as stuck on that task phase (the
   failure wins over the drain).
3. **Given** a drain is pending, **When** a re-dispatch would be refused by the session ceiling,
   **Then** the feature fails on the session ceiling (the failure wins over the drain).
4. **Given** a drain is pending, **When** a session died, **Then** the feature fails on the session
   death by name, as today (034).

---

### User Story 3 - Resuming after the drain continues the interrupted work (Priority: P2)

After the supersession, the operator resumes or continues the halted feature. Work restarts at the
task phase that was interrupted, because that task phase is not complete.

**Why this priority**: A drained feature must be resumable without redoing finished work or
skipping unfinished work.

**Independent Test**: Halt the loop with a drain during a task phase whose session timed out, then
resume. The first dispatched session is for that same task phase.

**Acceptance Scenarios**:

1. **Given** an implement step halted as superseded during task phase N after an incomplete
   session, **When** the operator resumes the feature, **Then** the first implement session works
   on task phase N.
2. **Given** that resume, **Then** the tasks the interrupted sessions checked off stay checked off
   and their commits stay on the branch.

---

### User Story 4 - Phase-level retries honour the drain too (Priority: P2)

A drain requested while a non-implement phase (specify, clarify, plan, tasks, analyze, converge,
remediation) runs stops at that phase's end, even when the phase would otherwise earn one fresh
session.

**Why this priority**: The same gap exists one level up; a phase retry also starts a session with
a fresh deadline and breaks the drain bound.

**Independent Test**: Run a phase with a drain pending whose session fails transiently (and, in
turn, ends on a backgrounded command, ends with work outstanding, or leaves an unfilled template).
No second session starts, and the feature ends halted as superseded at that phase.

**Acceptance Scenarios**:

1. **Given** a drain is pending, **When** a phase session ends in a state that would earn a retry
   today (transient failure, backgrounded command, outstanding work, unfilled template), **Then**
   no retry session starts, and the feature ends halted as superseded at that phase.
2. **Given** that halt, **When** the operator resumes the feature, **Then** that same phase runs
   again.
3. **Given** a drain is pending, **When** a phase session drifted, named a missing dependency or
   died, **Then** the outcome is the same as today.
4. **Given** a drain is pending during a resume's pre-phase remediation session, **When** that
   session fails transiently or succeeds, **Then** no further session starts (no retry, no target
   phase) and the feature ends halted as superseded.

---

### Edge Cases

- No drain pending: every decision of the implement chunk loop and of the phase retry is unchanged,
  row for row.
- The drain is requested while a retry session is already running: that session runs to its own end
  (drain, don't kill); the next decision sees the drain.
- The sweep scope and the unstructured whole-list fallback reach their deadline with a drain pending:
  same halt as a task phase.
- A session reaches its deadline with progress, finishes the last task of its scope, and a drain is
  pending: the halt happens; on resume, a completed task phase is skipped as today.
- A drain-suppressed retry is not counted as a retry used; the resumed feature gets the normal retry
  allowance again.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: With a drain pending, the implement chunk loop MUST NOT dispatch another session after
  a session that reached its deadline (with or without progress), failed transiently, or ended on a
  backgrounded command for the first time in its scope. It MUST end the implement step halted as
  superseded.
- **FR-002**: The decisions that are terminal today MUST stay ahead of the drain and keep their
  named reason: branch drift, session death (034), missing dependency (063), a non-transient session
  error, a second backgrounding in the same scope, a no-progress streak that reaches its limit, and
  a reached session ceiling.
- **FR-003**: With no drain pending, every decision of the implement chunk loop MUST be identical to
  today's, for every combination of signals.
- **FR-004**: The session that ended before the halt MUST be recorded exactly as any other chunk
  session: its attempt record, its boundary commit when one applies, and its cost.
- **FR-005**: An implement step halted as superseded MUST resume at the first task phase that is
  not complete, which is the interrupted task phase when its session did not finish it.
- **FR-006**: With a drain pending, the phase-level retry MUST NOT start a retry session for a
  transient failure, a backgrounded command, outstanding work or an unfilled template. The feature
  MUST end halted as superseded at that phase, resumable at that phase.
- **FR-007**: The phase-level retry decisions for branch drift, missing dependency and session death
  MUST stay as they are today, with or without a drain.
- **FR-008**: With a drain pending and one of the halts in FR-001 or FR-006, the superseding run's
  wait for this worker MUST end successfully within the bound the current session already
  established (its deadline plus grace).
- **FR-009**: The retry sites that already honour the drain (the session-death retry used by
  auto-remediation and pre-phase remediation, and the auto-remediation loop) MUST keep their current
  behaviour, and a test MUST assert it for each.
- **FR-010**: The documented decision table for the implement chunk loop (feature 015 contract and
  feature 026 data model) MUST state the new drain rows and their position.
- **FR-011**: The pre-phase remediation step (operator `resume` guidance) MUST honour a pending
  drain the same way: no transient retry session starts, and the feature ends halted as superseded
  instead of failing on the remediation; a remediation that succeeded while a drain became pending
  MUST NOT start the target phase, and the feature ends halted as superseded.

### Key Entities

- **Drain request**: the latched request, per worker, to stop at the next boundary. Read at each
  decision; never cleared by this feature.
- **Re-dispatch decision**: the implement chunk loop's choice, after a session ends, to start
  another session of the same scope (deadline continuation, transient retry, background retry,
  death retry).
- **Phase retry**: one fresh session for a phase whose first session ended in a retryable state.
- **Superseded halt**: the non-terminal stop a drain produces; the feature stays resumable.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: With a drain pending, 0 sessions start after a session that ends at its deadline, fails
  transiently or ends on a backgrounded command, in the implement step and in every phase.
- **SC-002**: A superseding run that targets a worker in any of those cases starts within the
  current session's deadline plus grace, in 100% of cases (no `drain_timeout`).
- **SC-003**: With no drain pending, 100% of the existing decision-table tests for the implement
  chunk loop and the phase retry pass unchanged; the only test that changes is the one that asserts
  today's retry under a drain.
- **SC-004**: Every terminal reason listed in FR-002 is still reported by name with a drain pending,
  checked by one test per reason.
- **SC-005**: A feature halted by the drain during task phase N resumes with its first session on
  task phase N.

## Assumptions

- "Drain, don't kill" stays the discipline: the running session is never interrupted; only the next
  session is suppressed.
- When a drain is pending and the same session also reaches the no-progress limit or the session
  ceiling, the failure wins: it is a real, named reason the operator needs, and resuming would meet
  the same limit anyway.
- A session that died under a drain keeps today's outcome (fails by name, 034); this feature does not
  change it.
- The superseded halt is the same non-terminal halt feature 026 already produces at a boundary; no new
  status, reason or store field is introduced. No store schema change.
- The phase-level drain halt reuses the existing halt-before-next-phase path, applied one step
  earlier; Pipeline gates are not changed.
- Resume already derives the implement cursor from the first incomplete task phase; this feature
  verifies it for the drain halt and changes it only if the verification fails.
- The live incident was not observed end to end (the loop was cut by hand); the defect is derived from
  the code and the existing unit test that asserts the retry under a drain.

## Out of Scope

- Interrupting a running session on drain.
- Changing the drain wait bound or grace period.
- Changing how session death, missing dependencies or branch drift are handled.
