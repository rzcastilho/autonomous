# Feature Specification: Bugfix Attempt Outcome Routing

**Feature Branch**: `072-bugfix-attempt-routing`

**Created**: 2026-12-19

**Status**: Draft

**Input**: User description: "Issue #100 — Bugfix attempt outcome routing (combines #95, #96, #97): record and show why each bugfix attempt ended; route a failure confined to the fix's own new tests back to `fix` instead of reverting and reassessing; let checks that can only be verified after merge finish the feature `done` with a 'verify after merge' note, behind an off-by-default setting; decide and document how operator resume guidance scopes across bugfix attempts."

## Background

Feature 070 drives a bug fix as `assess → review → fix → test`, repeated for up to a configured number of
attempts. Its transition contract (row 11) turns **every** `test` result other than a clean `verified`
into a reassess: the attempt's source changes are reverted and the next attempt starts again at `assess`.
The reason the attempt ended is then thrown away. Three observed runs show the cost:

- **r000020 / feature 105 (#95)**: every check of the fix passed; one new test the fix itself added asserted
  the wrong thing. The report said "Fix is sound; do not reopen the assessment". The whole fix was reverted and
  the last attempt was spent redoing it.
- **r000021 / feature 106 (#97)**: the fix held, but part of the acceptance (CI leg duration) can only be
  observed after merge. The result is honestly `partial` every time, so every attempt is reverted and the
  feature always ends "no fix held after n attempts". The same session also skipped checks the environment
  could have run (a database through the declared container engine, dependencies from the lockfile).
- **Both runs (#96)**: while attempt 2 ran, the operator saw `bug fix · attempt 2` with no reason; the cause
  was findable only by reading the committed report files in the kept worktree.

This feature amends 070's transition contract. It is a new feature, not an edit of the 070 spec.

## Clarifications

### Session 2026-12-19

- Q: How should the `test → fix` re-fix loop be bounded? → A: Its own per-attempt bound (default 1, configurable 0–3); re-fixes do not consume a bugfix attempt; 0 restores 070 routing.
- Q: Should the orchestrator independently confirm that marked failing tests belong to the fix? → A: Yes — the report marker is required, and every marked failing check must name a test file among the paths this attempt changed on the branch; any mismatch or unnamed file means no re-fix (070 routing).
- Q: How does a deferred check state its reason so the guard can refuse under-testing? → A: A fixed category (`ci`, `production`, `repeated-runs`, `external-service`, `environment`) plus free text; `environment` is refused when the named service/dependency is a declared capability that is on or a project dependency; an unknown or missing category is never accepted.
- Q: A report with both a fix-added failing test and deferred checks — which route wins? → A: Re-fix first (bound permitting); accepted deferrals do not block it; verify-after-merge applies only when no check is failing or not run.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - See why each bugfix attempt ended (Priority: P1)

An operator watching or reviewing a bug-fix run sees, for every attempt that ended without finishing the
feature, why it ended — in the console next to the attempt indicator, in the run status report, in the
orchestrator's log at the moment of the transition, and in the pull request's bug-fix section — without
opening any report file.

**Why this priority**: Every other change in this feature adds a new way for an attempt to end. Without a
recorded, visible cause, the operator cannot tell which route was taken or why, and cannot judge the result.
It is also useful on its own, with the 070 routing unchanged.

**Independent Test**: Run a bug fix whose first attempt's review rejects the assessment and whose second
attempt finishes. Run Detail, the feature drawer and Mission Control show `attempt 2 · attempt 1 ended:
review rejected the assessment: …`; the status report's `bugfix:` line names the same cause; the log has one
line at the transition; the PR body lists it. Restart the orchestrator mid-attempt-2: the cause is still shown.

**Acceptance Scenarios**:

1. **Given** attempt 1 ends because review rejected the assessment, **When** attempt 2 starts, **Then** every
   console surface that shows the attempt number also shows "attempt 1 ended: review rejected the assessment: <reasons>".
2. **Given** attempt 1 ends because the test result was partial with unconfirmed checks, **When** the operator
   prints the run status, **Then** the `bugfix:` line names "test result partial (unconfirmed: <checks>)" for attempt 1.
3. **Given** attempt 1 ended with a cause, **When** the orchestrator restarts and the run is resumed or viewed,
   **Then** the recorded cause is shown unchanged.
4. **Given** a run recorded before this feature, **When** it is viewed, **Then** it renders as before, with no
   cause shown and no error.
5. **Given** a bug fix that finishes `done` after earlier attempts ended, **When** its pull request is opened,
   **Then** the PR body's bug-fix section lists why each earlier attempt ended.
6. **Given** a bug fix that ends exhausted, **When** the operator views it, **Then** every attempt's cause is
   available, not only the last.

---

### User Story 2 - A failure in the fix's own new test goes back to fix, not to a fresh assessment (Priority: P2)

When the test report shows that every check of the fix itself passed and the only failing checks are tests the
fix added or changed, and the report does not ask to reopen the assessment, the orchestrator keeps the
attempt's source changes and runs `fix` again with the test report as the thing to address, then runs `test`
again. The loop is bounded so it cannot cycle forever.

**Why this priority**: This is the most expensive observed failure: a sound fix discarded and an entire
attempt spent rebuilding it. It depends on US1 only to show what happened.

**Independent Test**: A scripted bug fix whose first `test` report marks only a new test as failing, with no
request to reassess. The next session is `fix` (not `assess`), the source changes of the attempt are still
on the branch, the `fix` session receives the test report, and the next `test` reports verified — the feature
finishes `done` within attempt 1.

**Acceptance Scenarios**:

1. **Given** a test report whose only failing checks are tests the fix added or changed and which does not ask
   to reopen the assessment, **When** the test phase ends, **Then** the next phase is `fix` of the same attempt,
   no revert happens, and the `fix` session is told to address that test report.
2. **Given** that re-fix, **When** `fix` ends applied, **Then** `test` runs again; a verified result finishes the feature.
3. **Given** the re-fix bound for this attempt is used up, **When** the next test report is again test-only,
   **Then** the attempt ends exactly as 070 row 11 does today (revert, next attempt or exhausted).
4. **Given** a test report where a reproduction or regression check failed, or which asks to reopen the
   assessment, or whose failing checks cannot be attributed to the fix's own tests, **When** the test phase ends,
   **Then** routing is unchanged from 070.
5. **Given** a re-fix happened, **When** the operator views the run, **Then** the re-fix and its cause ("test
   failure confined to the fix's own tests: <checks>") are shown with the attempt, as in US1.

---

### User Story 3 - A fix that can only be confirmed after merge finishes done with a "verify after merge" note (Priority: P3)

When the operator has turned this on for the target or the run, a test report in which every in-session check
passed and the only non-passing checks are marked deferred (they need CI, production or another post-merge
environment) finishes the feature `done` with an annotation. The annotation lists the deferred checks as a
"verify after merge" checklist in the run report, Run Detail and the PR body. A deferral blamed on something the
declared environment actually provides is not accepted.

**Why this priority**: It lowers the bar for `done`, so it is opt-in and comes last. It removes the guaranteed
exhaustion for bugs whose acceptance is only observable after merge.

**Independent Test**: With the setting on, a scripted test report with all in-session checks passing and one
check deferred "needs CI" finishes the feature `done` (not a new status) with a "verify after merge" list
containing that check, shown in the run report, Run Detail and the PR body. With the setting off, the same
report routes exactly as 070.

**Acceptance Scenarios**:

1. **Given** the setting is on and every in-session check passed and every non-passing check is deferred with a
   post-merge reason, **When** the test phase ends, **Then** the feature finishes `done` with a "verify after merge"
   annotation listing each deferred check and its reason.
2. **Given** the setting is off (the default), **When** the same report arrives, **Then** routing is identical to 070.
3. **Given** the setting is on and a check is deferred because a service or dependency is "unavailable" that the
   declared environment provides (e.g. the container engine is declared on, or the dependency is installable from
   the committed lockfile), **When** the test phase ends, **Then** that deferral is not accepted: the check counts
   as not run and routing follows the other rules.
4. **Given** the setting is on, **When** a `test` session starts, **Then** its prompt states which declared
   capabilities exist and that they must be brought up and used before any check is deferred, and how to mark a
   check deferred.
5. **Given** a deferred check alongside any failed or not-run in-session check, **When** the test phase ends,
   **Then** the deferral grants nothing and routing follows the other rules.
6. **Given** a feature finished with the annotation, **When** the operator lists runs or reads the status report,
   **Then** the status shown is `done`, with the annotation as a decoration, never a separate terminal status.

---

### User Story 4 - Operator guidance across attempts is predictable and documented (Priority: P3)

An operator who resumes a bug fix with guidance (`continue_run`/`resume` with a prompt) knows exactly which
sessions see that guidance across phases and attempts, because the rule is decided and written in the runbook.

**Why this priority**: Today guidance given at `test` of attempt 1 is unseen by attempt 2's earlier phases and
re-injected into attempt 2's `test`, where it may refer to attempt-1 specifics. Small change, mostly a decision.

**Independent Test**: Resume a bug fix at `test` of attempt 1 with guidance; let attempt 1 end and attempt 2
run. Only attempt 1's `test` session (and its re-fix, see FR-022) receives the guidance; no attempt-2 session does.
The runbook states the rule.

**Acceptance Scenarios**:

1. **Given** guidance given when resuming at phase P of attempt N, **When** sessions run, **Then** the guidance is
   delivered to the session(s) of phase P in attempt N only.
2. **Given** a later attempt reaches phase P, **When** its session starts, **Then** the earlier guidance is not delivered.
3. **Given** the runbook, **When** an operator reads the bug-fix resume section, **Then** it states this rule.

### Edge Cases

- The report marks a failing test as one the fix added, but its file was not changed in this attempt (or no
  file is named): not a test-only failure; 070 routing, with the mismatch recorded.
- The report marks a failing check as one the fix added, but a reproduction or regression check also failed:
  not a test-only failure; 070 routing.
- A report has a failing fix-added test and accepted deferrals: re-fix first (bound permitting); the next test
  report may then finish via verify-after-merge. With the re-fix bound spent, 070 routing.
- The report asks to reopen the assessment while only new tests failed: the request wins; 070 routing.
- A test-only failure arrives in the last attempt with the re-fix bound already spent: exhausted as today, with
  the cause recorded.
- A re-fix `fix` session reports partial / not applied, or asks for a new assessment: the existing `fix` rows
  apply (escalate, or reassess with revert).
- A session deadline, session death, branch drift or missing dependency during a re-fix: the existing session
  gate wins, unchanged (feature 071).
- The test report marks every check deferred, including the reproduction: not accepted — at least the
  reproduction and regression checks must have passed in session (FR-016).
- A deferral in category `environment` names something not declared (e.g. a licensed tool with no capability):
  accepted when the setting is on, unless the container engine is declared on (FR-017).
- A deferral in category `environment` names a service with no capability of its own (e.g. `postgres`) while the
  container engine is declared on: refused — the service can be brought up through the engine (the r000021 case).
- A deferral in category `ci` whose free text actually blames a missing local database: accepted on its category;
  the prompt (FR-018) is the guard for miscategorization, and the reason is shown verbatim in the checklist.
- Resume, continue or supersession drain while a re-fix is pending: the run resumes at the re-fix `fix` of the
  same attempt with the attempt's source intact; no counter is consumed by the drain (feature 069 discipline).
- An unreadable or malformed new report marker: treated as absent (never invent an outcome); 070 routing.
- Records written before this feature (no cause, no re-fix count, no annotation): load and render unchanged.

## Requirements *(mandatory)*

### Functional Requirements

**Attempt cause (US1)**

- **FR-001**: The system MUST durably record, for every bugfix attempt that ends without finishing the feature
  (reassess, re-fix, exhausted), the cause of that ending, keyed by attempt number, in the run's stored record,
  surviving orchestrator restart, resume and continue.
- **FR-002**: Causes MUST be rendered with the single existing bugfix wording ("review rejected the assessment:
  …", "fix asked for a new assessment: …", "test result <result> (unconfirmed: …)"), extended with one phrase for a
  re-fix ("test failure confined to the fix's own tests: <checks>"). No surface may compose its own wording.
- **FR-003**: Run Detail, the feature drawer and Mission Control MUST show, next to the attempt indicator, the
  cause of the most recent ended attempt (`attempt 2 · attempt 1 ended: <cause>`); Run Detail MUST list every
  ended attempt's cause.
- **FR-004**: The run status report's `bugfix:` line MUST name the cause of each ended attempt.
- **FR-005**: The orchestrator MUST log one informational line at each attempt transition naming feature,
  attempt and cause.
- **FR-006**: The PR body's bug-fix section MUST list why each earlier attempt ended, when any did.
- **FR-007**: Records written before this feature MUST load and render exactly as before (no cause shown).

**Test-only failure re-fix (US2)**

- **FR-008**: The test report reader (the one component that knows report wording) MUST expose a "test-only
  failure" signal, true only when (a) the result is not verified, (b) the reproduction and regression checks
  are present in the report and passed, (c) every failing or not-run check, other than an accepted deferral (FR-016/FR-017), is marked as a
  test the fix itself added or changed and names its test file, and (d) the report does not ask to reopen the assessment. Absent, unreadable or contradictory
  markers make it false.
- **FR-008a**: Before routing to a re-fix, the orchestrator MUST confirm that every test file named by a marked
  failing check is among the paths this attempt changed on the feature branch (added or modified since the
  attempt began). A check with no named file, or a file outside that set, makes the signal false (070 routing),
  and the mismatch is recorded with the attempt's cause.
- **FR-009**: When the signal is true and the attempt's re-fix bound is not spent, the next phase MUST be `fix`
  of the same attempt; the attempt's source changes MUST be kept (no revert); the `fix` session MUST be given the
  test report as what to address; `test` then runs again.
- **FR-010**: Re-fixes MUST NOT consume a bugfix attempt. Each attempt MUST allow at most a bounded number of
  re-fixes (default 1, configurable 0–3 through a `run.bugfix.*` key and a run option, with the same precedence as
  the existing bugfix attempt limit); 0 restores 070 routing exactly, and records no re-fix note in the cause.
- **FR-011**: When the signal is true but the bound is spent, or the signal is false, row 11 routing of 070 MUST
  apply unchanged.
- **FR-012**: The re-fix count of the current attempt MUST be checkpointed so resume, continue and drain restart
  at the right phase with the right remaining bound, consuming nothing on a drain.
- **FR-013**: The `fix` and `test` session instructions MUST tell the sessions how to mark checks the fix added
  or changed and how to state that the assessment need not be reopened, in wording the reader of FR-008 parses.

**Verify after merge (US3)**

- **FR-014**: A `run.bugfix.*` key and a run option MUST control acceptance of deferred checks; default off. Off
  ⇒ routing and prompts identical to before this feature for deferrals.
- **FR-015**: The test report reader MUST expose, per check, whether it is marked deferred, its deferral category
  — exactly one of `ci`, `production`, `repeated-runs`, `external-service`, `environment` — and its free-text
  reason. A deferral with a missing or unknown category is never accepted (the check counts as not run).
- **FR-016**: With the setting on, a test report MUST finish the feature `done` with a "verify after merge"
  annotation when, and only when: the reproduction and regression checks passed in session, every other check
  passed or is an accepted deferral, and at least one check is an accepted deferral.
- **FR-017**: A deferral in category `environment` MUST NOT be accepted when the service, tool or dependency it
  names is provided by the declared environment (a declared capability that is on, or a project dependency
  installable from the committed manifest/lockfile); such a check counts as not run. When the container engine
  (`docker`) is declared on, every `environment` deferral MUST be refused, whatever it names, because any service
  can be brought up through the engine (the r000021 database case); a check on a genuinely third-party system
  belongs in `external-service`. `ci`, `production`,
  `repeated-runs` and `external-service` deferrals are accepted on their category. The recognition of declared capabilities
  MUST reuse the existing declared-capability knowledge (feature 067), not a second list.
- **FR-018**: With the setting on, the `test` prompt MUST list the declared capabilities that are on, require
  that they be used before deferring a check, and state how to mark a check deferred.
- **FR-019**: The annotation MUST be a decoration on `done`, never a new terminal status, and MUST be shown in the
  run report, Run Detail and the PR body's bug-fix section as a checklist of each deferred check with its reason.
- **FR-020**: The annotation MUST be stored with the feature's run record and survive restart.

**Contract, guidance, compatibility**

- **FR-021**: The 070 transition contract MUST be amended in this feature's contracts with the new rows (re-fix,
  verify-after-merge) placed ahead of row 11 in the order re-fix, then verify-after-merge, keeping rows 0–10 and
  every existing invariant; the only `done`
  rows are the clean verified row and the verify-after-merge row.
- **FR-022**: Operator resume guidance MUST be delivered to the session(s) of the resumed phase in the attempt it
  was given (including that phase's re-fix loop when the resumed phase is `test` or `fix`), and never to sessions
  of a later attempt. The runbook MUST state this rule.
- **FR-023**: Spec-driven (`sdd`) features MUST be unaffected: same transitions, prompts, records and surfaces.
- **FR-024**: The constitution note for the bugfix workflow MUST be amended to describe the new routes and the
  opt-in deferral, with a version bump.
- **FR-025**: The stored-record schema MUST advance by exactly one version for the new attempt causes, re-fix
  count and annotation, with migration of earlier records to "none".

### Key Entities

- **Attempt outcome**: one per ended bugfix attempt — attempt number, cause term (rejected / reassess / test /
  test-only re-fix), time. Belongs to a feature run. Rendered through the single bugfix wording.
- **Re-fix count**: per attempt, the number of `test → fix` re-fixes used; part of the bugfix checkpoint.
- **Deferred check**: a check of the test report marked deferred, with its category, its stated reason and whether it was
  accepted (and, if refused, which declared capability or dependency source refuted it).
- **Verify-after-merge annotation**: on a `done` feature run — the list of accepted deferred checks with reasons.
- **Bugfix settings**: existing attempt limit, plus re-fix bound (default 1) and deferral acceptance (default off).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: For 100% of bugfix attempts that end without finishing the feature, the operator can read the cause
  in the console and the status report without opening any report file, including after an orchestrator restart.
- **SC-002**: Replaying the r000020 / 105 situation (only a new test of the fix fails, report says do not reopen),
  the feature finishes `done` within the first attempt and zero source changes are reverted.
- **SC-003**: Replaying the r000021 / 106 situation with the setting on, the feature finishes `done` in one
  attempt with a "verify after merge" list naming the CI-only check; with the setting off, the outcome is
  identical to 070.
- **SC-004**: A deferral blamed on a service the declared environment provides is accepted 0% of the time — in
  particular, with the container engine declared on, no `environment` deferral is accepted (r000021 replay).
- **SC-005**: No run can perform more re-fixes per attempt than the configured bound; a bound of 0 reproduces 070
  routing for every report in the existing test corpus.
- **SC-006**: Every spec-driven transition, prompt and record is byte-identical before and after this feature
  (parity sweep), and every pre-feature record loads and renders unchanged.

## Assumptions

- The re-fix loop has its own small bound per attempt (default 1, 0–3; confirmed in Clarifications) rather than
  consuming attempts, because a re-fix keeps the attempt's work and is much cheaper than a fresh attempt; 0
  disables it. The bound resets at each new attempt.
- Reverting is unchanged for every route that still reassesses; the re-fix route never reverts.
- The upstream Spec Kit `bug` extension's `test.md` has no deferred or "fix-added test" marker today; the markers
  are defined by our instructions to the test session and parsed only by the report reader. Unknown wording means
  "absent" — the system never infers a re-fix or deferral from free prose.
- "Reproduction" and "regression suite" checks must pass in session for either new route; only other checks
  (notably new/updated tests, or additional acceptance checks) can be test-only failures or deferrals.
- The deferral guard recognizes declared capabilities (feature 067) and project dependencies; a deferral blamed on
  something not declared (a third-party production system, CI timing, multi-run flakiness) is accepted.
- Guidance scoping follows the attempt (FR-022): it was given about that attempt's state, and a new attempt starts
  from a reverted tree where it may no longer apply.
- A session deadline in the last attempt still ends the feature (feature 071, issue #99); this feature does not
  change deadline handling.
- Source issues #95, #96, #97 hold the full observations; they are closed in favour of #100.
