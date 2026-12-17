# Feature Specification: Bugfix workflow

**Feature Branch**: `070-bugfix-workflow`

**Created**: 2026-12-17

**Status**: Draft

**Input**: User description: "Add a second workflow kind to autonomous, driven by Spec Kit's bundled `bug` extension (assess → review gate → fix → test), with an Opus reviewer standing in for the upstream human gate and a bounded re-assess loop when the fix does not hold."

## Context

Autonomous drives one workflow: the spec-driven loop specify → clarify → plan → tasks → analyze →
implement → converge. For a bug that loop costs too much: a spec, a plan, a task list and an
analysis for what is often a change to one or two files and a regression test.

Spec Kit ships a bundled extension, `bug` (Spec Kit 0.9.5 and later; the targets here pin 1.4.2;
installed with `specify extension add bug`), and a bundled workflow, `bugfix`, that uses it:

| Step | Command | Writes | Outcome field |
|------|---------|--------|---------------|
| assess | `/speckit.bug.assess <report> slug=<slug>` | `.specify/bugs/<slug>/assessment.md` | `Verdict: valid \| likely valid, needs reproduction \| invalid`, `Severity: critical \| high \| medium \| low`, `[NEEDS CLARIFICATION: …]` markers |
| review | human gate (approve / reject) | — | — |
| fix | `/speckit.bug.fix slug=<slug>` | source changes + `fix.md` | `Status: applied \| partial \| not-applied`, `Deviations from Assessment` |
| test | `/speckit.bug.test slug=<slug>` | `test.md` | `Result: verified \| partial \| failed` |

The commands already define a non-interactive mode: they never overwrite an existing report, they
stop instead of guessing when the slug is ambiguous, and assess and test never modify source code.
Autonomous runs with no human at the keyboard, so the human gate is replaced by an Opus reviewer
session, the same way the clarify reviewer stands in for a human at clarify today.

This feature adds the bugfix workflow as a second kind of feature run. A run of today's kind
(`sdd`) is unchanged.

## Clarifications

### Session 2026-12-17

- Q: What replaces the upstream human review gate after assess? → A: An Opus reviewer session (a
  routed phase, like clarify), preceded by deterministic checks on the assessment.
- Q: What happens when the fix does not hold? → A: A bounded re-assess loop: assess runs again with
  the evidence of the failed attempt, then review, fix and test, up to a per-run attempt limit;
  exhaustion escalates.
- Q: When an attempt's fix fails verification and a new attempt starts, what happens to the failed
  attempt's source changes? → A: They are reverted (a revert commit on the feature branch) before
  the next attempt; the failed attempt's reports stay on the branch as evidence.
- Q: When the reviewer rejects an assessment, escalate at once or reassess? → A: Start a new
  attempt at assess with the reviewer's reasons as evidence, within the same attempt limit;
  escalate when the limit is reached.
- Q: Is `Result: verified` enough to finish, or is its evidence checked? → A: Checked
  deterministically: the report's checks table must show the post-fix reproduction, the new or
  updated tests and the regression suite as `pass`; otherwise the result counts as `partial`.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Fix a reported bug end to end (Priority: P1)

An operator has a bug report (pasted text, or an issue of the target repository). They start a
single-spec run and choose the bugfix workflow. Autonomous assesses the report against the code,
has the reviewer approve the assessment, applies the fix, verifies it, and opens a pull request
that links the three reports.

**Why this priority**: This is the whole value of the feature: a bug goes from report to reviewed
pull request at a fraction of the cost of the full spec-driven loop.

**Independent Test**: On a fixture target with a seeded bug and the `bug` extension installed,
start a bugfix run from a report describing it. The feature ends done; the branch carries the
assessment, review, fix and test reports and a source change; the target's tests pass; the pull
request body links the reports.

**Acceptance Scenarios**:

1. **Given** a target with the `bug` extension installed and a valid bug report, **When** the
   operator starts a single-spec run with the bugfix workflow, **Then** the feature runs assess,
   review, fix and test in that order and no spec-driven phase runs.
2. **Given** assess reports `Verdict: valid` with no open clarification markers and the reviewer
   approves, **When** fix reports `Status: applied` and test reports `Result: verified` with the
   reproduction, new tests and regression suite all `pass` in its checks table, **Then**
   the feature ends done and its pull request is opened like any single-spec feature.
3. **Given** the run was started from issue #N (feature 051), **When** the feature ends done,
   **Then** the issue's title and body are the bug report given to assess and the pull request
   body follows the existing `Closes #N` / `Refs #N` rule.
4. **Given** a bugfix feature in progress, **When** the operator opens Run Detail or Mission
   Control, **Then** the feature shows its workflow kind and its own phase strip (assess, review,
   fix, test), with the current attempt number.

---

### User Story 2 - Reject a report that is not a real bug, without touching code (Priority: P1)

The report turns out to be expected behaviour, a duplicate, missing information, or a proposal
the reviewer does not trust. Autonomous stops before any source change and tells the operator why.

**Why this priority**: A wrong fix merged into a target is worse than no fix. The gate before fix
is the safety of the whole workflow.

**Independent Test**: Start bugfix runs from (a) a report describing documented behaviour,
(b) a report with missing reproduction details, (c) a report whose assessment the reviewer is
scripted to reject on every attempt. Each feature ends escalated, the reason names the cause, and the branch has
no change outside the bug's report directory.

**Acceptance Scenarios**:

1. **Given** assess writes `Verdict: invalid`, **When** the assessment is checked, **Then** the
   feature ends escalated with the reason "bug report assessed invalid" and the assessment's
   stated reason, the reviewer does not run, and no source file changes.
2. **Given** the assessment still carries one or more `[NEEDS CLARIFICATION: …]` markers, **When**
   it is checked, **Then** the feature ends escalated as needing a human, listing each open
   question, and the reviewer does not run.
3. **Given** the deterministic checks pass, **When** the reviewer rejects the assessment and the
   attempt limit is not reached, **Then** fix does not run and the next attempt starts at assess
   with the reviewer's reasons as evidence.
4. **Given** the reviewer rejects the assessment on the last allowed attempt, **When** review
   ends, **Then** the feature ends escalated with the reviewer's reasons and the attempts used,
   and fix never ran on that attempt.
5. **Given** assess ends without writing `assessment.md`, **When** the phase ends, **Then** the
   artifact gate fails the feature naming the missing assessment, as for a missing spec-driven
   artifact today; an assessment that is empty or still the upstream skeleton is retried once.

---

### User Story 3 - A fix that does not hold is reassessed, within a bound (Priority: P1)

The first fix compiles but the verification fails, or the fix session finds the assessment was
wrong. Autonomous reassesses with the new evidence and tries again, up to the configured number of
attempts, then stops and escalates rather than looping or declaring success.

**Why this priority**: A failed first attempt is common for real bugs; without the loop every
such run would need a human, and without the bound it could run unattended indefinitely.

**Independent Test**: On a fixture whose first fix is scripted to fail verification and whose
second succeeds, the feature ends done after two attempts. On a fixture where every fix fails, the
feature ends escalated after exactly the attempt limit, with every attempt recorded.

**Acceptance Scenarios**:

1. **Given** test reports `Result: failed` or `Result: partial` on attempt n and n is below the
   attempt limit, **When** the step ends, **Then** attempt n+1 starts with assess, given the
   original report plus the previous attempt's reports as evidence, followed by review, fix and test;
   before it starts, attempt n's source changes are reverted by one commit and only its reports remain.
2. **Given** fix reports a `Deviations from Assessment` entry recommending reassessment, **When**
   the step ends and the attempt limit is not reached, **Then** test is skipped for that attempt
   and the next attempt starts with assess.
3. **Given** the last allowed attempt ends with test `failed` or `partial`, or with a fix
   recommending reassessment, **When** the step ends, **Then** the feature ends escalated with a
   reason naming the attempts used and the last result; it never ends done.
4. **Given** any attempt, **When** it runs, **Then** each of its sessions is recorded as its own
   phase attempt with its cost, its conversation and its attempt number.
5. **Given** a later attempt, **When** its assess runs, **Then** its reports go to a new directory
   for that attempt and the earlier attempts' reports stay unchanged on the branch.

---

### User Story 4 - Configure and route the bugfix workflow like the existing one (Priority: P2)

An operator sets the attempt limit and the model (and harness) of each bugfix phase in the
target's `.autonomous.toml` or as run options, with the same precedence and the same validation
as the existing run defaults.

**Why this priority**: Operators already manage runs this way; the new phases must not be a
special case.

**Independent Test**: Declare `run.bugfix.max_attempts = 3` and `run.models.review = "sonnet"` in
the target file and start a bugfix run; the run uses three attempts at most and routes review to
the declared model, and Run Detail shows each setting's source. Declare an invalid value; the
start is refused naming the key.

**Acceptance Scenarios**:

1. **Given** no declaration, **When** a bugfix run starts, **Then** the attempt limit is 2, review
   is routed to Opus, and assess, fix and test use their default models.
2. **Given** `run.bugfix.max_attempts` outside 1 to 5, or a `run.models.<phase>` naming a model
   the routed harness does not offer, **When** the target file is checked, **Then** the start is
   refused naming the key, with the same wording in both validators.
3. **Given** a run option and a file declaration for the same setting, **When** the run starts,
   **Then** the run option wins, then a recorded checkpoint, then the file, then the default.
4. **Given** `[run.harness]` routes a bugfix phase to another harness, **When** that phase runs,
   **Then** it runs on that harness and the attempt records it, as for spec-driven phases.

---

### User Story 5 - Interrupted bugfix runs resume where they stopped (Priority: P2)

A bugfix feature is parked, escalated, superseded or interrupted by a restart. The operator
resumes or continues it, and it restarts at the checkpointed bugfix phase of the attempt it was
in, not from assess of attempt 1.

**Why this priority**: The existing recovery paths must keep working for the new workflow.

**Independent Test**: Halt a bugfix feature as superseded during fix of attempt 2; resume it; it
restarts at fix of attempt 2 and keeps attempt 1's records.

**Acceptance Scenarios**:

1. **Given** a drain is requested during any bugfix session, **When** that session ends, **Then**
   no further session starts (including a loop attempt or a retry) and the feature ends halted as
   superseded, resumable at the phase it would have run next (feature 069 semantics).
2. **Given** a bugfix feature escalated by the reviewer, **When** the operator resumes it with
   guidance at review or assess, **Then** it restarts at that phase of the current attempt with
   the guidance in the prompt.
3. **Given** a bugfix feature, **When** `resume/2` is asked to start at a spec-driven phase (for
   example plan), **Then** it is refused naming the bugfix phases.

### Edge Cases

- The target lacks the `bug` extension: the bugfix run is refused at preflight naming the missing
  commands and the install command; nothing is created. A spec-driven run on the same target is
  unaffected.
- The report is unintelligible: upstream assess stops without writing a report. The artifact
  gate fails the feature with the missing assessment named, and no source file changes.
- assess reports `likely valid, needs reproduction` with no open clarification markers: the checks
  pass and the reviewer decides.
- A failed attempt's source changes cannot be reverted (a git command fails while restoring or
  removing a path, or while committing): the feature fails naming the revert, and no further
  attempt starts.
- An assess or review session edits a source file despite its instructions: the feature fails
  naming the phase and the paths (FR-009a); fix never runs.
- A bugfix phase runs again in the same attempt (retry after an unfilled report, session death,
  or resume): its previous report and the later ones of that attempt are removed first
  (FR-020a), so the new session writes to the same directory.
- test reports `Result: verified` but its checks table shows the regression suite `skipped` (for
  example the session judged it too slow): counted as `partial`; the next attempt or the
  escalation names the skipped check.
- fix reports `Status: partial` or `not-applied` without recommending reassessment: the feature
  ends escalated naming the status.
- A fix session changes files under another bug's report directory or under `specs/`: not
  prevented; visible in the pull request like any change.
- A session needs a system package that is missing (fixed environment, feature 063): it records
  the missing dependency in the attempt's report directory; the feature escalates as today with
  the dependency names.
- The same report is started twice: two features with distinct numbers and distinct report
  directories; the existing duplicate-issue guard (051) still refuses a second run for an issue
  with an open run.
- An existing sdd run, a backlog run, or a pre-070 record: workflow reads as `sdd`; every surface
  is byte-identical to today.
- A bugfix run with interactive clarify enabled: interactive clarify does not apply; escalations
  park as usual.

## Requirements *(mandatory)*

### Functional Requirements

**Workflow kind**

- **FR-001**: Every feature MUST carry a workflow kind, `sdd` or `bugfix`, fixed when the feature
  is created and never changed afterwards. A feature with no recorded kind (every record before
  this feature) MUST read as `sdd`.
- **FR-002**: The kind MUST be chosen only when starting a single-spec run: an option of
  `run_spec/2` and a choice on the console single-spec form, default `sdd`. Backlog features MUST
  be `sdd`. `run/1`, `resume/2`, `continue_run/1` and `resume_run/1` MUST refuse the option by name.
- **FR-003**: A `sdd` feature MUST behave byte-identically to today on every surface (phases,
  gates, prompts, records, report, console, pull request).
- **FR-004**: A `bugfix` feature MUST run the phases assess → review → fix → test in that order,
  and no spec-driven phase.

**Bug report and slug**

- **FR-005**: The bug report given to assess MUST be the single-spec description; for an
  issue-started run it MUST be the issue's title, body and URL, presented as third-party data as
  feature 051 does today.
- **FR-006**: Autonomous MUST give every bugfix command an explicit slug, so no command resolves
  the slug from conversation context or by listing candidates. The slug of attempt 1 MUST be the
  feature's spec id and single-spec slug (`<id>-<slug>`); attempt n > 1 MUST use `<id>-<slug>-<n>`.
  Each attempt's reports MUST live in `.specify/bugs/<that slug>/` on the feature branch.
- **FR-006a**: Spec-number allocation MUST count the numbered report directories under
  `.specify/bugs/` of the base branch as taken, alongside `specs/`, so a merged bugfix feature's
  number is never allocated again.
- **FR-007**: The feature branch, worktree, commits and pull request MUST follow the existing
  single-spec rules; the workflow kind MUST NOT change branch naming.

**Assess and review gate**

- **FR-008**: After assess, autonomous MUST check the attempt's `assessment.md` in this order:
  missing → artifact-gate failure (not retried, as for spec-driven phases); empty or still the
  upstream skeleton → unfilled-artifact failure (retried once, as today); `Verdict: invalid` →
  escalated, reason "bug report assessed invalid" plus the assessment's stated reason; one or
  more `[NEEDS CLARIFICATION: …]` markers left → escalated as needing a human, listing each
  question. Only when all pass does review run.
- **FR-009**: Review MUST be a routed session phase (default Opus) that reads the attempt's
  assessment against the code and writes a decision, `approve` or `reject`, with its reasons, to
  `review.md` in the attempt's report directory. It MUST NOT modify source code.
- **FR-009a**: After every assess and review session, a change to any path outside
  `.specify/bugs/` MUST fail the feature with a reason naming the phase and the paths; fix does
  not run. This is checked from the worktree, not from the session's report.
- **FR-010**: A `reject` decision MUST NOT let fix run. It MUST start the next attempt at assess
  with the reviewer's reasons and `review.md` given as evidence (no revert is needed: assess and
  review change no source), or, when the attempt limit is reached, end the feature escalated
  with the reviewer's reasons and the attempts used. A missing or unreadable decision MUST be treated as an artifact-gate failure of review.
- **FR-011**: The review prompt MUST tell the reviewer to reject an assessment whose root cause is
  not supported by the code it cites, whose remediation goes beyond the report, or whose proposed
  change would weaken or remove an existing test.

**Fix, test and the re-assess loop**

- **FR-012**: After fix, the attempt's `fix.md` MUST decide: `Status: applied` with no
  recommendation to reassess → test; a `Deviations from Assessment` entry recommending
  reassessment → next attempt (or exhaustion); `Status: partial` or `not-applied` otherwise →
  escalated naming the status. A missing `fix.md` is an artifact-gate failure.
- **FR-013**: After test, the attempt's `test.md` MUST decide: `Result: verified` with confirmed
  evidence (FR-013a) → done; `partial`, `failed`, or `verified` without confirmed evidence → next
  attempt (or exhaustion). A missing `test.md` is an artifact-gate failure.
- **FR-013a**: Evidence is confirmed only when the report's "Checks Performed" table has a
  post-fix reproduction row, at least one new-or-updated-tests row, and a regression-suite row,
  each with result `pass`. A missing row, or a result of `fail`, `skipped` or `not-run`, MUST make
  the result count as `partial`, and the escalation or next-attempt reason MUST name the
  unconfirmed checks. Autonomous MUST NOT run the target's tests itself or infer how to run them.
- **FR-014**: Before a next attempt starts, autonomous MUST revert every change the previous
  attempt made outside its report directory, as one revert commit on the feature branch, so the
  next attempt starts from the code as it was before attempt 1's fix. The previous attempts'
  report directories MUST stay. The next attempt MUST start at assess with the original report
  plus the paths of the previous attempt's reports and the reverted commit given as evidence, and
  MUST then go through the same checks, review, fix and test.
- **FR-015**: Every next attempt, whatever started it (a rejected review, a fix recommending
  reassessment, a test result of `partial` or `failed`), MUST count against the same limit. The
  number of attempts MUST be bounded by the run's attempt limit (default 2,
  integer 1 to 5). When the last allowed attempt would start another, the feature MUST end
  escalated with a reason naming the attempts used and the last result. A bugfix feature MUST
  NOT end done without a `verified` test result whose evidence is confirmed.
- **FR-016**: Every session of every attempt MUST be recorded as its own phase attempt, carrying
  its attempt number, cost, harness and conversation, and every attempt's spend MUST enter the
  run's cost accounting.

**Cross-cutting gates and recovery**

- **FR-017**: Every bugfix session MUST go through the same session gates as spec-driven
  sessions: branch drift, session death (one retry), incomplete session, backgrounded command,
  missing dependencies (fixed environment) and the session deadline.
- **FR-018**: For a bugfix feature the fixed-environment instruction MUST point the session at a
  `needs-human.md` file in the attempt's report directory instead of `spec.md`; the escalation
  reason and rendering MUST be those of feature 063 / 067.
- **FR-019**: A pending supersession drain MUST be honoured at every phase boundary, every retry
  and every loop boundary: no session starts after it, and the feature ends halted as superseded
  at the phase it would have run next.
- **FR-020**: Checkpoints MUST record the bugfix phase and attempt; `resume/2` and
  `continue_run/1` MUST restart a bugfix feature at its checkpointed phase and attempt, or at an
  earlier bugfix phase of the same attempt given with `:from`, and MUST refuse a spec-driven phase.

**Preflight**

- **FR-020a**: Before every session of a bugfix phase (first run, retry or resume), autonomous
  MUST remove from the working tree that phase's report file and the report files of the later
  phases of the same attempt, so the upstream command never finds an existing report and never
  switches to another slug.

- **FR-021**: A bugfix run MUST be refused before anything is created when the target's
  integration directory lacks a skill for any of the three `bug` commands, naming the missing ones
  and the install command. The skills specific to the spec-driven loop MUST NOT be required for
  it; the other preflight checks stay. Autonomous MUST NOT install the extension or write into the
  target.

**Run defaults and routing**

- **FR-022**: `run.models.assess`, `run.models.review`, `run.models.fix`, `run.models.test` and
  `run.bugfix.max_attempts` MUST be accepted in the target file's `[run]` table and as run options,
  validated by both validators with identical rules and wording, with precedence run option >
  recorded checkpoint > file > default, and with their source shown in Run Detail.
- **FR-023**: `[run.harness]` MUST accept the four bugfix phases as routable keys, and a model
  declared for one of them MUST be validated against its routed harness.

**Operator surfaces**

- **FR-024**: Run Detail, Mission Control, Escalations, the run report and `print_status/0` MUST
  show a bugfix feature's workflow kind, its phase strip (assess, review, fix, test) and its
  current attempt; an escalation MUST render its reason (invalid, open questions, rejected,
  status, exhausted) in plain words, never as a raw term.
- **FR-025**: The pull request body of a bugfix feature MUST state that it is a bug fix, the
  attempts used, the final attempt's severity, and link its assessment, review, fix and test
  reports; the issue-link rule of feature 051 MUST stay unchanged.

### Key Entities

- **Workflow kind**: `sdd` or `bugfix`; a property of a feature, fixed at creation; decides the
  phase sequence, gates, preflight and surfaces.
- **Bugfix attempt**: one pass of assess → review → fix → (test), numbered from 1; owns one
  report directory and its phase attempts; ends `verified`, `reassess` (rejected review, fix
  recommending reassessment, or test `partial`/`failed`), or a terminal reason.
- **Bug report directory**: `.specify/bugs/<id>-<slug>[-<n>]/` with `assessment.md`,
  `review.md`, `fix.md`, `test.md` and optionally `needs-human.md`; written by sessions, read by
  the orchestrator, committed on the feature branch.
- **Review decision**: `approve` or `reject` with reasons, written by the reviewer session.
- **Attempt limit**: per-run setting, 1 to 5, default 2.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: For every existing spec-driven scenario in the test suite, records, reports,
  per-feature console output (Mission Control, Pipeline, Run Detail, Escalations, Transcripts) and
  pull request bodies are byte-identical before and after this feature. The Configuration page,
  which shows run settings, gains a "bugfix phases" model group.
- **SC-002**: On a fixture target with a seeded bug, a bugfix run ends done with four reports in
  one report directory, a source change, the target's tests passing, and a pull request linking
  the reports.
- **SC-003**: On reports that are invalid, open-ended, or rejected by the reviewer on every attempt, 100% of runs
  end escalated with no change outside the bug's report directory.
- **SC-004**: When no fix holds, a run makes exactly the configured number of attempts (1 to 5)
  and then escalates; no run ends done without a verified result.
- **SC-005**: A bugfix run on a fixed fixture uses fewer sessions than the spec-driven run of the
  same fix: at most 4 sessions per attempt plus retries.
- **SC-006**: A drain requested during any bugfix session lets the superseding run start within
  that session's deadline plus grace, with no further session started.
- **SC-007**: A bugfix run on a target without the `bug` extension is refused before any worktree,
  branch or record is created, and the message names every missing command.
- **SC-008**: In every bugfix pull request, the source diff equals the change of the final,
  verified attempt; no change from a failed attempt remains.

## Assumptions

- The `bug` extension's report formats (outcome fields listed in Context) are the contract;
  `docs/harness-contract.md`-style observation of a real run will be recorded during planning,
  and any field the orchestrator reads is parsed by one pure module only.
- The upstream commands' "automated mode" is what headless sessions trigger; the prompts tell
  each session it runs with no human and give the slug explicitly.
- Reports are committed on the feature branch (the `.specify/bugs/` path is not ignored by Spec
  Kit's own `.specify/.gitignore`).
- The reviewer is a separate session from assess, so assess cannot approve its own proposal.
- A `likely valid, needs reproduction` verdict without open markers is left to the reviewer, not
  escalated automatically.
- `Severity` is informational (reported in the PR body and Run Detail); it does not gate.
- The other preflight checks (committed constitution, push remote, publishing credential) apply
  to bugfix runs unchanged.
- Store schema moves to v13 for the feature's workflow kind and the attempt number on phase
  attempts and checkpoints; older records read as `sdd` and no attempt.
- The analyze gate, auto-remediation, implement chunking and interactive clarify do not apply to
  bugfix features.

## Out of Scope

- Bugfix features in a backlog (breakdown files).
- Interactive answers for bugfix escalations (feature 029's waiting state).
- Installing, upgrading or configuring the `bug` extension in a target.
- Spec Kit's other bundled workflows (for example `assess`) or a generic workflow engine that
  reads `.specify/workflows/*.yml`.
- Running `/speckit.bug.*` hooks registered by other extensions beyond what the commands
  themselves do in the session.
