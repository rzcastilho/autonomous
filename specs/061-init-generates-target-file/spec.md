# Feature Specification: Init generates the target file

**Feature Branch**: `061-init-generates-target-file`

**Created**: 2026-11-25

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/004-init/001-init-generates-target-file.md" — an operator bringing a new repository under the orchestrator runs one command and gets a first `.autonomous.toml` written by an agent that read the repository, already proven to validate and to build, committed on a dedicated branch.

## Clarifications

### Session 2026-11-25

- Q: How should the operator reach an `init` session's conversation, given that the console refuses to start (exit 83) for a target with no `.autonomous.toml`? → A: Each `init` session is recorded in a conversation file (credentials masked) and `init` prints every attempt's file path at the end; console access is out of scope for this slice.
- Q: Which model should the `init` session use, given that the target has no `[run]` table to route it? → A: A new routed phase `:init`, default `opus`, overridable like other phase routes in the app config; never read from the target file.
- Q: Should `init` fetch the base branch from the remote first, then check for an existing file and fork the dedicated branch from the fetched remote ref? → A: Yes: bounded fetch like `refresh_base`; check the checkout and the fetched `<pr_remote>/<base>`; fork from that ref; a failed fetch refuses before any session, naming the remote.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - One command produces a proven first file (Priority: P1)

An operator runs `scripts/autonomous init --target <repo>` against a repository that has no `.autonomous.toml`. One agent session starts on the base image, in a dedicated worktree of the target on a dedicated branch. The agent reads the repository and writes the file. Afterwards the orchestrator checks that the worktree changed only `.autonomous.toml`, that the file validates, and that the target image builds. On success the file is committed on the dedicated branch and the command prints the branch and the worktree.

**Why this priority**: This is the whole point of the slice. Today the operator works out by trial which packages and toolchains a target needs; `init` replaces that trial with a file that is already known to validate and to build.

**Independent Test**: Run `init` against a repository that has `mise.toml` and a CI workflow that installs `libpq-dev`. Check that the committed file declares a manager with `files = ["mise.toml"]` and the package `libpq-dev`, that the proof image built, and that the command printed the branch and worktree.

**Acceptance Scenarios**:

1. **Given** a repository with `mise.toml` and a CI workflow that installs `libpq-dev` and no `.autonomous.toml`, **When** the operator runs `init`, **Then** the committed file declares a manager with `files = ["mise.toml"]` and that package, the proof image builds, and the command prints the dedicated branch and the worktree.
2. **Given** a successful `init`, **When** the operator inspects the dedicated branch, **Then** it holds one new commit that adds only `.autonomous.toml`, and the target's own checkout and base branch are unchanged.
3. **Given** a successful `init`, **When** the committed file is later present in the checkout and a start uses the same base image `init` used, **Then** the start validates it and reuses the image `init` proved (same tag, no build). A start on a different base image builds its own image, as any base change does. *(Pushing and merging are the next slice.)*

---

### User Story 2 - Refuse before any session when the file already exists (Priority: P1)

An operator runs `init` against a target that already has `.autonomous.toml`, in the checkout or on the base branch. The command exits before any session, any worktree or any branch exists, and says where it found the file.

**Why this priority**: `init` is the one command allowed to run a session for a target with no file. A session that overwrites or competes with an existing file costs money and may destroy hand-written configuration. There is no regenerate command, so the refusal has to be absolute.

**Independent Test**: Put a `.autonomous.toml` in the checkout and run `init`; check it exits non-zero before starting a session and creates no worktree or branch. Remove it from the checkout, commit it on the base branch, run `init` again, and check the same.

**Acceptance Scenarios**:

1. **Given** a checkout that already has `.autonomous.toml`, **When** the operator runs `init`, **Then** the command exits before starting a session, names the checkout as where the file was found, and creates no worktree, branch, image or run record.
2. **Given** a checkout without the file but a remote base branch that holds it (merged but not yet pulled), **When** the operator runs `init`, **Then** the command fetches the base, exits before starting a session, names `<pr_remote>/<base>`, and creates nothing.
3. **Given** a target with no file anywhere, **When** the operator runs `init`, **Then** no refusal from this check occurs and the session starts.
4. **Given** a remote that cannot be fetched, **When** the operator runs `init`, **Then** the command exits before starting a session, names the remote, and creates nothing.

---

### User Story 3 - Deterministic checks gate the commit (Priority: P1)

After the session, three checks run in a fixed order: the worktree changed only `.autonomous.toml`; the file validates; the target image builds. A check that fails stops the later ones. Nothing is committed unless all three pass.

**Why this priority**: The value of `init` is a file "already proven". Without the gate, an agent could commit a source edit, an invalid file, or a file whose image does not build, and the operator would again find out by trial.

**Independent Test**: Run `init` with a session that also edits a source file; check the stray path is reported and nothing is committed. Run it with a file that fails validation and with one whose image fails to build; check each stops at its own check with its own output, in the fixed order.

**Acceptance Scenarios**:

1. **Given** a session that edits a source file besides `.autonomous.toml`, **When** the checks run, **Then** `init` reports the stray path, runs no later check, and commits nothing.
2. **Given** a session that creates, deletes, renames or leaves untracked any path other than `.autonomous.toml`, **When** the checks run, **Then** each such path counts as stray.
3. **Given** a session whose file has a violation, **When** the checks run, **Then** the violation text is the validator's own text, and the image is not built.
4. **Given** a file that validates but whose image fails to build, **When** the checks run, **Then** the failing build step and its output are reported, and nothing is committed.
5. **Given** all three checks pass, **When** `init` finishes, **Then** the file is committed on the dedicated branch.

---

### User Story 4 - One retry feeds the failure back to the agent (Priority: P2)

When a check fails, the failure goes back to the agent for exactly one retry: the stray path, the violation text, or the failing build step with its output. The checks run again in the same order. A second failure ends `init` with the failure shown, nothing committed, and the worktree kept for inspection.

**Why this priority**: Most first attempts that fail are one small mistake (an unknown key, a missing package) that the agent can fix once told exactly what the validator or the build said. One bounded retry captures that value without a loop that can spend without limit.

**Independent Test**: Run `init` with a first attempt that contains an unknown key; check the agent receives the violation and the second attempt validates. Run it with two failing attempts; check it ends with the failure shown, no commit, and the worktree kept.

**Acceptance Scenarios**:

1. **Given** a first attempt that contains an unknown key, **When** the validation check fails, **Then** the agent receives the violation text, and a second attempt that validates and builds is committed.
2. **Given** a first attempt whose image build fails, **When** the build check fails, **Then** the agent receives the failing build step and its output, and one retry runs.
3. **Given** a first attempt that fails and a second attempt that fails again at any check, **When** the second failure is detected, **Then** `init` ends with the failure shown, commits nothing, keeps the worktree, and starts no third attempt.
4. **Given** a first failure at one check and a second failure at a different check, **When** `init` ends, **Then** the failure shown is the second one, and the retry budget is one for the whole command, not one per check.

---

### User Story 5 - The agent decides; the prompt and the schema are its whole contract (Priority: P2)

The agent, not orchestrator code, reads the repository and decides every value: which toolchain managers exist and how each is installed and run, system packages, capabilities, setup steps, cache volumes, registries, and run defaults it can justify. The orchestrator contains no code that detects or infers a target's needs. The prompt tells the agent to state only what the repository states, to prefer a manager's own files over setup steps, to leave a key out when the repository gives no evidence, and to end with a rationale per section.

**Why this priority**: A detector in the orchestrator would be a second, drifting model of every ecosystem. Keeping the decision with the agent keeps the orchestrator small and keeps the file honest: every value traces to repository evidence.

**Independent Test**: Read the `init` prompt and check it states the four instructions. Search the orchestrator's `init` path for any code that reads repository contents to choose a value and check there is none. Run `init` on a repository whose evidence stops at `mise.toml` and check the file omits keys such as capabilities and volumes.

**Acceptance Scenarios**:

1. **Given** the `init` prompt, **When** it is read, **Then** it instructs the agent to state only what the repository states, to take an exact version from a repository file and never from a guess, to prefer a manager's own files over setup steps, to leave a key out when the repository gives no evidence, and to end with a rationale per section.
2. **Given** the orchestrator source for `init`, **When** it is reviewed, **Then** no code inspects a target's files to detect or infer toolchains, packages, capabilities, volumes, registries or run defaults; its only reads of the target are git state and the generated file.
3. **Given** a repository with no evidence for a key, **When** `init` finishes, **Then** the committed file does not contain that key.
4. **Given** a finished session, **When** the operator reads the session record, **Then** the agent's closing message holds a rationale per section of the file.

---

### User Story 6 - `init` leaves no run behind and its session is readable (Priority: P2)

`init` creates no run record and releases no feature. Its session is recorded in a conversation file like every other session, and `init` prints the path of each attempt's file when it ends. The console is not a way to reach it: the console refuses to start for a target with no file.

**Why this priority**: The operator needs to read what the agent did and why, especially after a failed `init` whose worktree is kept. A run record would wrongly put the target into the feature-run lifecycle (parking, continue, resume).

**Independent Test**: Run `init` and check the store holds no run record and no released feature for the target, while the session's conversation file exists, masks credentials, and its path is printed.

**Acceptance Scenarios**:

1. **Given** any `init` run, successful or failed, **When** the store is inspected, **Then** it holds no run record and no feature released by `init`.
2. **Given** an `init` session, **When** `init` ends (success or failure), **Then** it prints the path of the session's conversation file, and that file holds the full conversation with credentials masked like every other session.
3. **Given** the retry attempt, **When** `init` ends, **Then** the retry session has its own conversation file and its path is printed as well.

---

### Edge Cases

- The checkout has no file but a previous `init` left its dedicated branch or worktree: `init` refuses before any session, naming the branch or worktree, and removes or overwrites neither.
- The base image is not built or not reachable: `init` refuses before any session naming the missing image and how to build it, like the other commands that need it.
- The repository has no manager file, no CI and no other evidence: the agent emits a minimal file holding only what the repository states (at least the version line), and `init` still validates and builds it. `init` does not fail for absence of evidence alone.
- The agent writes no file at all: the validation check fails with "file not found", goes back for the retry, and a second absence ends `init`.
- The agent writes the file outside the root of the worktree, or under another name: the root file is absent and the other path is stray.
- The session ends off the dedicated branch, or leaves a commit of its own: the checks run against the worktree's state and `init` commits nothing it did not verify; a session commit is reported as a stray change.
- The generated file declares a registry whose token variable is unset or shorter than 8 characters: the build check fails naming the variable (the same refusal text as a start), and the failure counts as the check's failure under the one-retry rule.
- Two `init` commands run at the same time against the same target: the second refuses, naming the first's branch or worktree, before any session.
- The session exceeds its deadline or dies at startup: the existing session-death handling applies (one restart of a session that died, inside the same attempt), the failure is shown, and the worktree is kept.
- The operator interrupts `init` at any point after the worktree exists: no later check or commit runs, nothing is committed, the worktree is kept, and `init` prints the conversation paths recorded so far.
- The generated file names a manager `files` entry that does not exist in the worktree: the validation check (check 2) reports it with the validator's own text, and the image is not built.
- The session changes the target's git control files (repository config, hooks, info attributes, worktree config): each change counts as stray under check 1, and no host-side git command runs against the worktree until that check passes.
- The generated file declares `docker = true`: the build check also builds the engine image a start would need, so the first start does not fail on it.
- Credentials are present in the repository files the agent reads: they must not appear in the committed file; sessions are masked like every other session.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: `scripts/autonomous init --target <repo>` MUST run exactly one attempt (plus at most one retry attempt, FR-012) on the base image, in a dedicated worktree of the target on a dedicated branch. An attempt is one agent session; a session that dies is restarted once inside the same attempt by the existing session-death handling, so an attempt holds at most two sessions and `init` at most four.
- **FR-001a**: The `init` session and its retry MUST use the model routed for a new phase `:init`, default `opus`, overridable like other phase routes in the app config. The route MUST NOT come from the target file.
- **FR-002**: `init` MUST be the one command that runs a session for a target that has no `.autonomous.toml`; the refusal of `shell`, `console` and `release` for a target without the file stays unchanged.
- **FR-003**: Before any session, worktree or branch exists, `init` MUST fetch the base branch with the same bounded fetch as `refresh_base` (spec 051), then refuse when `.autonomous.toml` exists in the target's checkout or on the fetched `<pr_remote>/<base>`, exit non-zero, and name where it found the file. A failed or timed-out fetch MUST refuse before any session, naming the remote.
- **FR-003a**: The dedicated branch MUST fork from the fetched `<pr_remote>/<base>`.
- **FR-004**: Before any session, `init` MUST refuse, creating nothing, when the dedicated branch or worktree already exists, when another `init` holds the target, or when the base image is missing, naming the cause.
- **FR-005**: The agent, not orchestrator code, MUST decide every value of the file: toolchain managers and how each is installed and run, system packages, capabilities, setup steps, cache volumes, registries, and run defaults it can justify. The orchestrator MUST contain no code that detects or infers a target's needs.
- **FR-006**: The `init` prompt MUST instruct the agent to read the repository (manager files, CI workflows, compose files, dependency manifests, container recipes, documentation); to state only what the repository states; to take an exact version from a repository file and never from a guess; to prefer a manager's own files over setup steps; to leave a key out when the repository gives no evidence; and to end with a rationale per section.
- **FR-007**: The prompt and the file schema MUST be the agent's whole contract: the orchestrator MUST NOT add hints, detected values or defaults to the session beyond them.
- **FR-008**: After the session, `init` MUST run these checks in this order and stop at the first failure: (1) the worktree changed only `.autonomous.toml`; (2) the file validates; (3) the target image builds.
- **FR-009**: Check 1 MUST treat as stray every created, modified, deleted, renamed, staged or untracked path other than `.autonomous.toml`, every commit the session made, and every change to the target's git control files (repository config, hooks, info attributes, the worktree's own config), and MUST report each stray item. The control-file comparison MUST run before any host-side git command reads the worktree.
- **FR-009a**: Every host-side git command `init` runs against the target (checks and commit) MUST disable repository-configured command execution (file-system monitor, hooks), so a session cannot make the host run code outside the container.
- **FR-010**: Check 2 MUST use the same validation as a start, and report the validator's own violation text, with its closing line.
- **FR-011**: Check 3 MUST build the target image from the generated file on the base image with the same build as a start (including the engine image when the file declares `docker = true`), and on failure MUST report the failing step and its output with the same bounds and masking as a start. Registry tokens reach this build exactly as they reach a start's build; `init` MUST print one line naming each token variable it hands to the build, because the build steps were written by the agent and not yet reviewed.
- **FR-012**: When a check fails, `init` MUST send the violation text, the stray paths, or the failing build step and output back to the agent for exactly one retry, then run all checks again from check 1. The budget MUST be one retry for the whole command.
- **FR-013**: A second failure MUST end `init` with the failure shown, nothing committed, and the worktree kept for inspection; `init` MUST start no third attempt.
- **FR-014**: On success `init` MUST commit the file on the dedicated branch, in a commit that adds only `.autonomous.toml`, and print the branch and the worktree. It MUST NOT push the branch or open a pull request.
- **FR-015**: `init` MUST NOT change the target's checkout, its current branch, or its base branch.
- **FR-016**: `init` MUST create no run record and release no feature.
- **FR-017**: The `init` session and its retry MUST each be recorded in a conversation file like every other session (full conversation, credentials masked), and `init` MUST print the path of every attempt's file when it ends, on success and on failure. Reaching `init` sessions from the console is out of scope for this slice.
- **FR-018**: The agent's closing message MUST hold a rationale per section of the file, kept in the session record, for the human reviewer. Carrying it into a pull request is out of scope.
- **FR-019**: `init` MUST show every refusal and every failure with the reason, the path or variable involved, and what the operator does next, like other refusals.
- **FR-020**: Commands other than `init` MUST behave byte-identically to today.

### Key Entities

- **Attempt**: One agent session that reads the repository and writes the file (restarted once inside the attempt only if the session dies). `init` runs one attempt plus at most one retry attempt. It belongs to no run and no feature.
- **Init session**: A recorded agent session of an attempt, each with its own conversation file.
- **Dedicated branch and worktree**: The branch and worktree `init` creates for the session. They carry the proposed file and nothing else; they are kept after a failure and after a success.
- **Deterministic checks**: The ordered post-session gate: only-the-file, validates, image builds. The only code in `init` that judges the agent's output.
- **Retry**: The single feedback round that returns the failing check's text to the agent. One per command.
- **Rationale**: The agent's closing text, one section per part of the file, saying which repository evidence led to each choice.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: For a repository with `mise.toml` and a CI workflow that installs `libpq-dev`, one `init` command yields a committed file that declares the manager and the package, and whose image builds, with no operator edit.
- **SC-002**: In 100% of tested runs where the file already exists in the checkout or on the base branch, `init` exits before starting a session and creates no worktree, branch, image or run record.
- **SC-003**: In 100% of tested runs, a commit exists only when all three checks pass, and that commit adds exactly one path, `.autonomous.toml`.
- **SC-004**: In 100% of tested runs a failed check is shown with its own text (stray path, violation, or failing build step with output), and a first failure followed by a second one ends `init` with no third attempt, no commit and the worktree kept.
- **SC-005**: A first attempt with an unknown key is fixed by the retry in the tested case: the agent receives the violation, and the second attempt validates. The default suite proves the mechanism with a scripted session; a real agent's fix is observed only in the hand-run smoke.
- **SC-006**: 0 lines of orchestrator code in the `init` path read a target's files to detect or infer a value of the file (verified by review and a guard test).
- **SC-007**: 0 run records and 0 released features exist after any `init` run, while 100% of `init` sessions are recorded in a conversation file whose path `init` prints.
- **SC-008**: Every other command's start, argv and output are byte-identical to before this change.

## Assumptions

- The file, its validation, the start refusal (exit 83), the target image build, the capability recipes, volumes, run defaults and private registries already exist (specs 052–060); this slice adds the command that produces the first file and uses them unchanged.
- "Base branch" is the branch a feature branch forks from for this target, as `refresh_base` resolves it (spec 051); `init` fetches it first, and the check reads the fetched `<pr_remote>/<base>` from git state only.
- The dedicated branch and worktree names are derived from the target in a fixed, documented way, so a leftover from a previous `init` is found and refused (FR-004). The exact names and the exit codes of the refusals are plan decisions.
- Absence of evidence is not a failure: the agent emits a minimal valid file and `init` proves it. This resolves the open question of the source in favor of a minimal file; if a minimal file proves useless in practice, a later slice can make `init` refuse instead.
- A stray path (check 1) feeds the one retry like any other failure, so the agent can revert it; a session that still leaves the path stray after the retry ends `init` with the path shown.
- The worktree is kept after a success too, because the next slice pushes the branch and opens the pull request from it. Removing it is that slice's job.
- The pull-request credential preflight of the source (FR-5.8, second half), the push, the pull request and its body carrying the rationale are out of scope: this slice ends with a committed branch.
- The retry runs as a second recorded session in the same worktree and receives the failure text as its prompt; the first session's conversation is not replayed.
- Session permissions, deadlines, shell timeouts, branch-drift detection and credential masking are those of every other session; the container stays the boundary. Constitution 13.0.0 allows an operator-invoked `init` only "as a pull request" and reads the file only from the operator checkout; this slice needs constitution 14.0.0 (Principle III limits (1)-(3), limit (8) for registry tokens in the proof build, and the Persistence conversation-file clause), which lands before implementation starts.
- `init` cost follows Principle IV like every phase attempt: the reported spend when the session reports one, the `:init` per-phase estimate otherwise, shown with its source. There is no Ledger because there is no run.
- Registry tokens reach the build check the same way they reach a start; a target with no file has no declared registries during the session itself.
