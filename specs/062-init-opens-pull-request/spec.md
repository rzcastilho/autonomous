# Feature Specification: Init opens a pull request

**Feature Branch**: `062-init-opens-pull-request`

**Created**: 2026-11-26

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/004-init/002-init-opens-pull-request.md, use the current branch as base to the new one" — the file an agent generated for a target reaches the target's maintainers as a pull request they can review, with the agent's reasoning beside each choice, instead of as an uncommitted file on one operator's machine.

## Clarifications

### Session 2026-11-26

- Q: Which exit codes should `init` use for a missing publishing credential, a publish failure after a proven file, and a re-run that finds the pull request still open? → A: New distinct codes: 90 missing credential, 91 publish failure (file proven, branch and worktree kept), 92 open pull request found on re-run. 89 keeps meaning "no proven file"; 86–89 are unchanged.
- Q: After a pull request from the init branch was closed without merging, should the pre-session leftover check also look at the remote branch? → A: Yes. The leftover check also inspects `<remote>/autonomous-init`; if it exists and no pull request from it is open, `init` refuses with 87 before the session, naming the remote branch and the command that deletes it.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A proven file arrives as a reviewable pull request (Priority: P1)

An operator runs `scripts/autonomous init --target <repo>`. After the file is generated, validated, proof-built and committed on the dedicated branch (spec 061), `init` pushes the branch to the push remote and opens a pull request against the target's base branch. The pull request changes only `.autonomous.toml`. Its body explains what the file is, lists per section (managers, system packages, capabilities, setup steps, volumes, registries, run defaults) the repository evidence that led to each entry as the agent stated it, names the target image tag built as proof, and says that the file takes effect when it is in the operator's checkout and the container is started again. `init` prints the pull request URL and removes the init worktree.

**Why this priority**: This is the whole point of the slice. A committed branch on one machine is not reviewable by the people who own the target. The pull request puts the agent's choices and its reasons in front of them before anything takes effect.

**Independent Test**: Run `init` against a repository with `mise.toml` and a CI workflow that installs `libpq-dev`, with publishing credentials present. Check that a pull request exists whose only changed file is `.autonomous.toml`, that its body has a rationale for the declared manager, that it names the proof image tag, that the command printed the URL, and that the init worktree is gone.

**Acceptance Scenarios**:

1. **Given** a successful generation and publishing credentials present, **When** `init` finishes, **Then** a pull request exists against the target's base branch whose only changed file is `.autonomous.toml` and whose body has a rationale for each declared manager.
2. **Given** a created pull request, **When** its body is read, **Then** it states what the file is, has one part per section of the file with the agent's stated evidence, names the proof image tag, and says the file takes effect when it is in the operator's checkout and the container is started again.
3. **Given** a created pull request, **When** `init` ends, **Then** it prints the pull request URL and the init worktree no longer exists.
4. **Given** a successful `init`, **When** the operator inspects the target's checkout, any feature worktree and the base branch, **Then** none has changed: the file reaches the operator's checkout only by the pull request being merged and pulled.
5. **Given** a generation whose rationale for a section is empty because the file has no entries for it, **When** the body is written, **Then** that section is omitted or marked as having no entries, and no section is invented.

---

### User Story 2 - A missing publishing credential refuses `init` before any session cost (Priority: P1)

Before it starts the session, `init` checks the publishing credential with the same assessment the orchestrator uses before a run that will open pull requests. A missing push credential or pull-request credential refuses `init`, names what is missing, and exits before any session starts.

**Why this priority**: A generation costs real money. Spending it on a result that cannot be published leaves the operator with a branch to push by hand and a bill for nothing. The check is cheap and decides up front.

**Independent Test**: Run `init` with no push credential, then with no pull-request credential. Check that each exits non-zero naming the missing credential, that no session started, and that no worktree, branch or conversation file exists.

**Acceptance Scenarios**:

1. **Given** no usable push credential, **When** the operator runs `init`, **Then** the command exits before any session, naming the push credential as missing and the reason.
2. **Given** a push credential but no pull-request credential, **When** the operator runs `init`, **Then** the command exits before any session, naming the pull-request credential as missing and the reason.
3. **Given** both credentials present, **When** the operator runs `init`, **Then** this check does not refuse and the session starts.
4. **Given** a refusal for a missing credential, **When** `init` exits, **Then** it has created no worktree, branch, image, state directory or conversation file.

---

### User Story 3 - A failed publish keeps the work and says how to finish by hand (Priority: P1)

When the push or the pull request fails after a successful generation, `init` reports the failure with the existing publish-failure wording, keeps the branch and the worktree, and prints how the operator pushes the branch and opens the pull request by hand.

**Why this priority**: By then the generation is paid for and proven. A network failure or a rejected push must not throw that away or leave the operator guessing.

**Independent Test**: Run `init` against a remote that rejects the push. Check that `init` reports a publish failure, keeps the branch and the worktree, and prints a push command that works. Repeat with a remote that accepts the push but refuses pull-request creation.

**Acceptance Scenarios**:

1. **Given** a push the remote rejects, **When** `init` reports, **Then** it reports a publish failure with the existing wording, keeps the branch and the worktree, and prints how to push the branch.
2. **Given** a push that succeeds and a pull request that fails to open, **When** `init` reports, **Then** it reports a publish failure with the existing wording, keeps the branch and the worktree, and prints how to open the pull request for the already pushed branch.
3. **Given** a publish failure, **When** `init` ends, **Then** the committed file and its commit are untouched and exactly as the checks proved them.
4. **Given** a publish failure, **When** `init` ends, **Then** it still prints the conversation file paths and the proof image tag, as it does on success.

---

### User Story 4 - Running `init` again reports the open pull request (Priority: P2)

When `init` runs again while the pull request from its dedicated branch is still open, it reports that pull request and starts no session. It does not open a second one.

**Why this priority**: An operator who forgot that the proposal is waiting for review, or a teammate who runs `init` too, should be pointed at the existing pull request, not charged for a second generation and met by a duplicate.

**Independent Test**: Run `init` to a created pull request, run it again, and check that the second run prints the first pull request's URL, starts no session, and creates no new branch, worktree or pull request.

**Acceptance Scenarios**:

1. **Given** an open pull request from the init branch, **When** the operator runs `init` again, **Then** `init` prints that pull request's URL, says it is still open, starts no session, and opens no second pull request.
2. **Given** that same state, **When** `init` reports it, **Then** it creates, removes and overwrites nothing: the local branch, the remote branch and the pull request stay as they were.
3. **Given** a pull request from the init branch that was closed without being merged, **When** `init` runs again, **Then** it is not reported as open, and the refusal for a leftover branch (87) applies, naming the branch.
4. **Given** a closed pull request whose local init branch the operator deleted but whose remote branch still exists, **When** `init` runs again, **Then** it refuses with 87 before any session, naming the remote branch and the command that deletes it.
5. **Given** a pull request that was merged, **When** the merged file is on the base branch, **Then** the existing refusal for a target that already has the file applies, with no new behavior.

---

### Edge Cases

- A re-run finds the open pull request but cannot reach the remote to look it up: `init` does not guess. It refuses before any session, naming the remote and the lookup failure, and creates nothing.
- The push succeeded and the pull-request step failed, then the operator runs `init` again before publishing by hand: the branch is local and remote, no pull request is open, so the leftover-branch refusal applies and names how to open the pull request.
- The branch on the remote already exists with different content than the local init branch: the push is rejected, `init` reports a publish failure, and it never force-pushes.
- The generated rationale is long: the pull request body keeps every section's evidence in full up to the limit the pull-request service allows, and when it would exceed it, `init` cuts the longest sections at a line boundary, says so in the body, and names the conversation file that holds the full text.
- The agent's closing message holds no usable rationale (absent or empty for a section the file declares): the body states "no rationale given" for that section. It does not invent one and does not fail `init`.
- Credentials, tokens or other secrets appear in the agent's rationale or in the proof build output: they are masked in the body as in every other recorded text, and the body quotes no build log.
- The body describes the registries the file declares: it names registries and the variables the build used, never a token value.
- The base branch moved after the branch was forked: the pull request opens against the base branch as it is on the remote; `init` neither rebases nor merges. A conflict, if any, is the reviewer's to see.
- The operator interrupts `init` after the push and before the pull request: the branch is pushed, nothing else is created, and the next run finds the leftover branch and refuses with the instruction to open the pull request.
- The worktree cannot be removed after a successful pull request: `init` still prints the URL and exits success, and states which worktree it could not remove and why. The pull request is not rolled back.
- `init` runs with the credential overlays that give the session no publishing credential: the push and the pull request run in the orchestrator's own publishing step, never inside the agent's session, so the agent never holds a credential.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: After `init` has committed a validated, proof-built `.autonomous.toml` on its dedicated branch (spec 061), it MUST push that branch to the push remote and open a pull request against the target's base branch.
- **FR-002**: The pull request's only changed file MUST be `.autonomous.toml`, and its only commit MUST be the commit `init` made.
- **FR-003**: The pull request body MUST state what the file is; MUST list, per section of the file (managers, system packages, capabilities, setup steps, volumes, registries, run defaults), the repository evidence that led to each entry, as the agent stated it in its closing message; MUST name the target image tag built as proof; and MUST say that the file takes effect when it is in the operator's checkout and the container is started again.
- **FR-004**: The body MUST have a rationale for each manager the file declares. A section the file does not declare MUST be omitted or marked as having no entries. A declared section whose rationale the agent did not give MUST say so and MUST NOT be filled by `init`.
- **FR-005**: `init` MUST NOT write, infer or improve the rationale: the body carries the agent's stated reasoning as recorded, plus fixed text (what the file is, the proof image tag, when it takes effect). Sections come from the file's own tables.
- **FR-006**: The body MUST pass through the same credential masking as every recorded text, MUST NOT quote build output, and MUST NOT contain any registry token value.
- **FR-007**: On success `init` MUST print the pull request URL and MUST remove the init worktree. The local dedicated branch stays, because it is the pull request's head.
- **FR-008**: The pull request is the only way the file leaves the dedicated worktree: `init` MUST write nothing into the operator's checkout or into any feature worktree. This is the single case in which the orchestrator writes a configuration file for a target, and it happens only on an operator's explicit `init` command and only as a pull request.
- **FR-009**: Before it starts the session, `init` MUST check the publishing credential with the same assessment the orchestrator uses before a run that will open pull requests. A missing push credential or a missing pull-request credential MUST refuse `init`, name what is missing and why, and exit before any session, worktree, branch, image, state directory or conversation file exists.
- **FR-010**: A push failure or a pull-request failure after a successful generation MUST be reported with the existing publish-failure wording, MUST keep the branch and the worktree, and MUST print how the operator pushes the branch, or opens the pull request for an already pushed branch, by hand.
- **FR-011**: `init` MUST NOT force-push, MUST NOT rewrite the committed file, and MUST NOT retry a rejected push or a failed pull request on its own.
- **FR-012**: When an open pull request from the init branch exists, `init` MUST report it (its URL and that it is still open), start no session, and open no second pull request. This check MUST run before any session, worktree or branch exists and MUST change nothing.
- **FR-013**: A failed lookup of an existing pull request or of the remote init branch MUST refuse `init` before any session, naming the remote and the failure, rather than assume there is none.
- **FR-014**: The conversation file paths of every attempt and the proof image tag MUST be printed on success and on every failure, as in spec 061.
- **FR-015**: The publishing credential MUST be used only by the orchestrator's own push and pull-request step. The agent's session MUST NOT receive it, directly or by inheritance.
- **FR-016**: Every refusal and every failure from this slice MUST show the reason, the path, remote or variable involved, and what the operator does next, like other refusals.
- **FR-017**: `init` still never updates an existing file and has no regenerate mode. A target that already has the file in the checkout or on the base branch is refused exactly as in spec 061.
- **FR-018**: Commands other than `init` MUST behave byte-identically to today.
- **FR-019**: `init` MUST exit with a distinct code per outcome of this slice: **90** for a missing push or pull-request credential (FR-009), **91** for a publish failure after a proven, committed file (FR-010), **92** when a re-run finds the init pull request still open (FR-012). A failed lookup (FR-013) exits **88**, like other remote failures before the session. An interrupt after the host commit (the file is proven and committed) exits **91** with reason `interrupted`, not 89. Exit codes 86–89 keep their spec 061 meaning; success stays 0.
- **FR-020**: The pre-session leftover check of spec 061 MUST also inspect the init branch on the push remote. When `<remote>/autonomous-init` exists and no pull request from it is open, `init` MUST refuse with 87 before any session, worktree or branch exists, naming the remote branch and the command that deletes it. An open pull request takes precedence and is reported per FR-012 (92).

### Key Entities

- **Init pull request**: The pull request `init` opens from the dedicated branch to the base branch. It carries exactly one changed file and a body of fixed text plus the agent's rationale.
- **Pull request body**: What the file is, the per-section evidence the agent gave, the proof image tag, and when the file takes effect.
- **Publishing credential**: The push and pull-request credential the orchestrator assesses before a run that opens pull requests. For `init` it is checked before the session and used only after the checks pass.
- **Publish failure**: The existing failure class and wording for a push or pull-request step that did not complete. For `init` it keeps the branch and the worktree.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: For a repository with `mise.toml` and a CI workflow that installs `libpq-dev`, one `init` command with credentials present yields an open pull request whose only changed file is `.autonomous.toml` and whose body has a rationale for the declared manager, with no operator edit and no manual push.
- **SC-002**: In 100% of tested runs with a missing push or pull-request credential, `init` exits before any session starts and creates no worktree, branch, image, state directory or conversation file, naming what is missing.
- **SC-003**: In 100% of tested runs with a rejected push or a failed pull request, `init` reports a publish failure with the existing wording, keeps the branch and the worktree, and prints a hand-publish instruction that the operator can run as printed.
- **SC-004**: In 100% of tested runs where the pull request from the init branch is still open, `init` reports that pull request, starts no session, and leaves the count of open pull requests unchanged.
- **SC-005**: After any successful `init`, the operator's checkout, every feature worktree and the base branch are byte-identical to before, and the init worktree is gone.
- **SC-006**: In 100% of tested pull requests, the body has no credential or token value and no build output.
- **SC-007**: Every other command's start, argv and output are byte-identical to before this change.

## Assumptions

- Spec 061 exists and is unchanged in what it proves: the generated file is validated, proof-built and committed on the dedicated branch by the time this slice acts. The push remote and base branch are those the orchestrator already resolves for feature pull requests.
- The publishing credential assessment, the push and pull-request steps, and the publish-failure wording already exist (specs 027 and 048). This slice calls them for `init` and adds none of its own; the existing failure kinds cover this slice's failures.
- The agent's closing message is the source of the per-section evidence. Spec 061 already requires it to hold a rationale per section and keeps it in the session record. How the body reads it back is a plan decision; the body shape (fixed text, then one part per section) is not.
- After a success the init worktree is removed and the branch is kept, because the branch is the pull request's head. After a publish failure both are kept, and the leftover-branch refusal of spec 061 applies to a re-run; the printed instructions are the way out.
- A pull request closed without merging counts as no open pull request. The leftover branch, local or on the push remote (FR-020), then makes `init` refuse with 87, and the operator removes both deliberately. There is no regenerate mode and none is added here.
- Constitution 14.0.0 (Principle III limit (3)) says the pull request is a later slice and allows only a commit on a dedicated branch. This slice needs an amendment that lets an operator-invoked `init` push the branch and open the pull request from the orchestrator's publishing step, and that states the agent's session never holds the credential. It lands before implementation starts.
- The credential check at the start of `init` uses the same assessment as a feature run, so an operator whose credentials work for a run also passes `init`. A target with no pull-request host the assessment can handle is refused by it, not by this slice.
- A hand-run smoke against a real repository and a real agent observes the full path; the default suite proves it with a scripted session and a stubbed remote.
