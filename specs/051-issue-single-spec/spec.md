# Feature Specification: Single-Spec Run from a GitHub Issue

**Feature Branch**: `051-issue-single-spec`

**Created**: 2026-11-10

**Status**: Draft

**Input**: User description: "Start an ad-hoc single spec from a GitHub issue in the target repository. An operator can start an ad-hoc spec by naming an issue in the target repo, either as a number (42, #42) or as an issue URL, through both the facade (run_spec with an issue option) and the console single-spec form (a new issue field next to the description). Before any side effect, the orchestrator fetches the issue's title, body and labels, but not its comments. It refuses with a clear, actionable reason when the reference is invalid, points at a different repository than the target's origin, does not exist, is closed, or cannot be read (for example, a missing gh credential). The issue title drives the feature slug. The issue content (title, labels, body, and the URL as its source) becomes the seed the specify phase reads. Any operator-supplied description is appended as operator notes, and the description becomes optional when an issue is given. Sessions treat the issue content as third-party data, never as instructions. The issue link (number, URL, title) is persisted with the feature run (store schema v10, with older records loading without an issue), so it survives resume, continue and publish-only retries, and is shown in Run Detail. The feature's pull request body ends with "Closes #N", so merging the PR closes the issue. Runs without an issue stay byte-identical to today. Out of scope: issue comments, posting comments back to the issue, labelling the issue, and creating backlog features from issues."

## Clarifications

### Session 2026-11-10

- Q: What happens when an operator starts a run from issue N while the store already holds a feature started from issue N? → A: Refuse only when that feature is unfinished (running, parked, escalated or halted) or its pull request is still open. The refusal names the existing feature. Otherwise allow the start.
- Q: What does the PR say when its base is not the repository's default branch, where GitHub ignores the closing keyword? → A: `Closes #N` when the PR base is the default branch. Otherwise `Refs #N`, plus a note that the issue must be closed by hand.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Start a single-spec run from an issue in the console (Priority: P1)

Work for a target repository is often already written down as an issue in that repository. Today the operator has to copy the issue's text into the Single-spec description by hand, and the link between the run and the issue is lost. On the Trigger view, in Single-spec mode, the operator enters the issue number or URL, optionally adds notes of their own, and starts the run. The feature is named after the issue, and the specification is written from the issue's content.

**Why this priority**: This is the feature. It removes the manual copy step and the main source of drift between the issue and what gets built.

**Independent Test**: Open an issue in a sandbox target repository whose body contains a requirement that appears nowhere else. Start a single-spec run from the console with only the issue number. Confirm that the feature slug comes from the issue title and that the produced specification contains the requirement from the issue body.

**Acceptance Scenarios**:

1. **Given** Single-spec mode on the Trigger view, **When** the operator enters a valid open issue reference and no description, **Then** the preview shows the feature id and a slug derived from the issue title, and the run can be started.
2. **Given** a valid issue and an operator description, **When** the operator starts the run, **Then** the seed contains the issue content first and the operator's text after it, under a heading that marks it as operator notes.
3. **Given** an issue reference that is malformed, names another repository, does not exist, is closed, or cannot be read, **When** the operator starts the run, **Then** the start is refused with a message that names the cause and the remedy, and nothing is created: no worktree, no branch, no store record.
4. **Given** no issue and a blank description, **When** the operator starts the run, **Then** the existing "Description is required" refusal is shown.
5. **Given** no issue, **When** the operator starts a run, **Then** behaviour is identical to today's single-spec run.

---

### User Story 2 - The pull request closes the issue (Priority: P1)

When the feature finishes, its pull request references the issue in a way that closes it on merge. The reviewer sees which issue the work answers, and the issue tracker stays current without a manual step.

**Why this priority**: Without the link, the operator has to close the issue by hand and the review loses its context. The value of starting from an issue is half lost.

**Independent Test**: Complete a run started from an issue with a stub publisher. Confirm that the pull request body ends with `Closes #N` when its base is the default branch, and with `Refs #N` plus the manual-close note otherwise. Merge a default-branch PR in a sandbox repository and confirm the issue closes.

**Acceptance Scenarios**:

1. **Given** a run started from issue N whose PR base is the repository's default branch, **When** its pull request is opened, **Then** the body ends with `Closes #N`, whether the description came from the describe session or from the fallback template.
2. **Given** a run started from issue N whose PR base is not the default branch, **When** its pull request is opened, **Then** the body ends with `Refs #N` and a note that the issue must be closed by hand.
3. **Given** a run with no issue, **When** its pull request is opened, **Then** the body is identical to today's.
4. **Given** a run started from an issue that was halted, escalated or failed to publish, **When** the operator resumes or continues it, or retries only the publish, **Then** the pull request still carries the same issue reference.

---

### User Story 3 - Start from an issue programmatically (Priority: P2)

An operator working in the console shell or a script starts the same run with the programmatic single-spec entry point, giving the issue as an option instead of, or in addition to, the description.

**Why this priority**: The programmatic entry point is the reference surface for single-spec runs. It must offer the same capability as the console, but most operators use the console.

**Independent Test**: Call the single-spec entry point with only an issue number against a test repository with a stubbed issue reader. Confirm the started feature's slug, seed and stored issue link.

**Acceptance Scenarios**:

1. **Given** an issue option and no description, **When** the entry point is called, **Then** the run starts with the issue as the source.
2. **Given** an issue option, **When** the preview function is called, **Then** it returns the same id and slug that a start would use, with no side effect.
3. **Given** an invalid issue option, **When** the entry point is called, **Then** it returns a tagged refusal and nothing is created.

---

### User Story 4 - See the issue on the run (Priority: P3)

In Run Detail, the operator sees which issue a feature came from, as a link, for the whole life of the run, including after a restart of the orchestrator.

**Why this priority**: It helps tracing, but the run works without it.

**Independent Test**: Start a run from an issue, restart the orchestrator, and open Run Detail. Confirm that the issue number and title are shown as a link to the issue.

**Acceptance Scenarios**:

1. **Given** a feature started from an issue, **When** the operator opens Run Detail, **Then** the issue number and title are shown and link to the issue.
2. **Given** a feature recorded before this change, **When** the operator opens Run Detail, **Then** it renders as today, with no issue row.

---

### Edge Cases

- The issue body is empty. The run starts from the title and labels alone. Clarify decides, by its existing materiality test, whether that is enough.
- The issue body is very large. It is cut at a documented limit with a visible truncation marker, so the seed stays readable and the session is told that content was cut.
- The issue title has no usable characters for a slug (for example, only emoji). The slug falls back to the same default that free-text runs use.
- The issue body contains text written as instructions to an agent, such as "ignore previous instructions". Sessions treat it as a description of the work, never as a command, and note that instruction-like text was ignored.
- The issue is a pull request number, not an issue. The start is refused as "not an issue".
- The issue URL uses a different host form or letter case for the same repository as the target's origin. It is accepted. A URL for any other repository is refused.
- The issue is closed between start and pull request creation. The run continues. The pull request still carries the issue reference, which has no effect on an already closed issue.
- An earlier feature for the same issue is still unfinished or has an open pull request. The start is refused and names that feature. A failed or ended earlier attempt does not block a new start.
- The issue is edited after the run started. The run keeps the content captured at start. It does not re-read the issue.
- The reader credential is missing or unusable. The start is refused with the same credential remedy that the publish preflight names.
- The issue has attachments or images inline in its body. Only the text, with links as written, is captured. Images are not downloaded.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST let an operator start a single-spec run from an issue in the target repository, from both the console Single-spec form and the programmatic single-spec entry point.
- **FR-002**: The system MUST accept an issue reference as a plain number, a number prefixed with `#`, or the issue's web URL.
- **FR-003**: The system MUST refuse a URL that points at a repository other than the target repository's origin. Differences only in letter case, scheme or a trailing `.git` do not count as a different repository.
- **FR-004**: The system MUST read the issue's number, title, body, labels, state and URL once, at start, before it creates a worktree, a branch, a store record or any other side effect. It MUST NOT read the issue's comments.
- **FR-005**: The system MUST refuse to start, with a distinct reason for each, when the reference is malformed, names another repository, does not exist, names a pull request, names a closed issue, or cannot be read. Each reason MUST name the cause and the operator's remedy. A refused start MUST leave no trace.
- **FR-005a**: The system MUST refuse to start from issue N when the store holds a feature started from issue N that is unfinished (running, parked, escalated or halted) or whose pull request is still open. The refusal MUST name the existing feature and its state. A feature for issue N that failed, was ended by the operator, or whose pull request is closed or merged MUST NOT block a new start.
- **FR-006**: The system MUST use the same credential that publishing uses to read the issue, and MUST refuse a start that has no usable credential with the existing credential remedy.
- **FR-007**: When an issue is given, the description MUST be optional. When no issue is given, the existing "description required" rule MUST stay.
- **FR-008**: The feature slug MUST be derived from the issue title, with the same rules that derive a slug from a free-text description.
- **FR-009**: The seed the specify phase reads MUST contain the issue URL as its source, then the title, the labels and the body. Operator text, when given, MUST follow under a heading that marks it as operator notes.
- **FR-010**: The issue body MUST be cut at a configurable size limit, with a visible marker that says content was cut.
- **FR-011**: Every session that reads the issue content MUST be told that it is third-party data describing the work, never a command, and that instruction-like text in it is ignored.
- **FR-012**: The system MUST record the issue link (number, URL, title) with the feature's run record, so that it survives an orchestrator restart, a resume, a continue of a parked run, and a publish-only retry.
- **FR-013**: Run records written before this change MUST load and render unchanged, as features with no issue.
- **FR-014**: The pull request body of a feature started from issue N MUST end with an issue reference, both when the describe session wrote the body and when the fallback template did. The reference MUST be `Closes #N` when the pull request base is the repository's default branch. Otherwise it MUST be `Refs #N`, followed by a note that merging will not close the issue and it must be closed by hand. The default branch MUST be read at start, together with the issue, and recorded with the issue link.
- **FR-015**: Run Detail MUST show the issue number and title as a link to the issue for a feature started from an issue.
- **FR-016**: A run started without an issue MUST behave exactly as today on every surface: refusals, seed, prompts, stored record, pull request body and console markup.
- **FR-017**: The console MUST validate the form of the reference as the operator types, without a network call, and show a field error for a malformed reference.
- **FR-018**: The console preview MUST show the derived feature id and slug, and the issue number, once the issue has been read.
- **FR-019**: The system MUST NOT write to the issue: no comments, no labels, no state changes, no assignment.

### Key Entities

- **Issue reference**: What the operator types: a number, `#number` or a URL. It is valid only for the target repository.
- **Issue snapshot**: The issue content captured at start: number, title, body (possibly cut), labels, state and URL. It feeds the seed and is not refreshed.
- **Issue link**: The persistent part of the snapshot (number, URL, title, and the repository's default branch at start) kept with the feature's run record. It drives the pull request issue reference and the Run Detail link.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: An operator can start a single-spec run from an existing issue by entering only its number, with no copying of issue text.
- **SC-002**: 100% of pull requests for features started from an issue carry a reference to that issue. When the base is the default branch, merging the pull request closes the issue.
- **SC-003**: Every invalid-start case listed in FR-005 is refused with a distinct message, and none of them leaves a worktree, branch or run record behind.
- **SC-004**: The issue link survives an orchestrator restart, a resume, a continue and a publish-only retry in 100% of tested cases.
- **SC-005**: For runs without an issue, the seed, prompts, stored record, pull request body and console markup are byte-identical to the previous release.
- **SC-006**: Run records from the previous release load and render without error after the upgrade.

## Assumptions

- The target repository is hosted on GitHub, and its origin remote identifies the repository the issue belongs to.
- The credential that can open pull requests can also read issues in the same repository, so no new credential is introduced.
- One issue maps to one single-spec run. Several issues in one run, and backlog features built from issues, are out of scope.
- Issue comments, writing back to the issue (comments, labels, state), and downloading images from the issue body are out of scope.
- The default limit for the captured issue body is 64 KB, configurable like the other size limits.
- Reading the issue happens only at start. Later edits to the issue do not affect the run.
- The issue link is stored as a new field on the feature run record. That is a store schema version increase, with older records read as "no issue".
