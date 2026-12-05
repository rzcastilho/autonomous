# Feature Specification: Fixed environment and agent root removal

**Feature Branch**: `063-fixed-environment-agent-root-removal`

**Created**: 2026-11-26

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/005-removals/001-fixed-environment-and-agent-root-removal.md" — a target's environment is exactly what its `.autonomous.toml` declares, for every operator and every run. Sessions stop repairing the environment for themselves with root access; a gap is fixed once, in the file.

## Clarifications

### Session 2026-11-26

- Q: When a session reports a missing dependency, which non-done terminal state should the feature end in? → A: `:escalated`, with a reason that names the dependencies (same family as the clarify gate's `## NEEDS HUMAN`).
- Q: Which exit code should a refused `--agent-root` use? → A: Exit 2 on every command, `--published` included, with the file-key message (no 79 path for this flag).
- Q: How does a session tell the orchestrator a dependency is missing? → A: It appends a line-anchored `## NEEDS HUMAN` section listing each missing dependency to the feature's `spec.md`; the existing unresolved-`## NEEDS HUMAN` scan runs after implement, converge and remediation sessions and escalates with reason `:needs_human` carrying the names.
- Q: On continue after a missing-dependency escalation, what clears the `## NEEDS HUMAN` section in `spec.md`? → A: The resumed session checks each named dependency and removes the section only when all are present; otherwise it leaves it and the feature re-escalates with the same names. The resume prompt instructs this; the orchestrator never edits the spec.
- Q: Where does the orchestrator get the manager-file list that triggers the merge-and-restart note? → A: The declared-environment JSON v1 gains each manager's declared `files` paths; the note compares the change-set paths against `.autonomous.toml` plus those paths, falling back to `.autonomous.toml` alone when the data is absent or malformed.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A missing dependency ends the feature with its name, not a silent workaround (Priority: P1)

A session working on a feature needs a system package or toolchain the target image does not have (for example `libpq-dev`). The session does not install it by hand. It states the missing dependency by name in a `## NEEDS HUMAN` section of the feature's `spec.md`, and the feature ends `:escalated` with a reason that names that dependency. The report and the Run Detail page show the reason. For a backlog feature the run parks like after any other non-done terminal, naming the feature as the one that stopped it.

**Why this priority**: This is the behavior that replaces agent root. Without it, removing root only makes sessions fail in ways nobody can read. With it, a gap in the environment becomes one named fact the operator can act on once.

**Independent Test**: Run a feature in a target whose image lacks `libpq-dev` and whose task needs it. Check that the feature ends non-done, that its reason names `libpq-dev`, that the report and Run Detail show that reason, and that a backlog run is parked with that feature recorded as the one that stopped it.

**Acceptance Scenarios**:

1. **Given** a session that needs `libpq-dev` and an image that lacks it, **When** the session cannot proceed, **Then** the feature ends `:escalated` with a reason that names `libpq-dev`.
2. **Given** that terminal state, **When** the operator reads the run report and opens Run Detail, **Then** both show the reason with the dependency's name.
3. **Given** a backlog feature that ended this way, **When** the run reacts, **Then** it parks exactly as it does for any other non-done terminal, and no later feature is released.
4. **Given** an ad-hoc feature that ended this way, **When** the run reacts, **Then** it behaves as it does for any other non-done terminal of an ad-hoc feature.
5. **Given** the same session, **When** it runs, **Then** it has no way to install the package itself: no privilege escalation is offered to it.

---

### User Story 2 - The operator fixes the file once and continues (Priority: P1)

After a feature ended for a missing dependency, the operator adds the dependency to `image.apt` or `image.setup` in `.autonomous.toml` in the checkout, restarts the container (which rebuilds the image), and continues the run. The feature resumes and the dependency is present. The same gap does not come back on the next run or on another operator's machine, because the fix lives in the tracked file.

**Why this priority**: The value of the whole change is that the fix is made once and lasts. Today an install lasts until the container stops and is recorded only in a log line.

**Independent Test**: From the parked state of Story 1, add `libpq-dev` to `image.apt`, restart, and continue the run. Check that the feature resumes at its checkpointed phase and that `libpq-dev` is present in the session's environment.

**Acceptance Scenarios**:

1. **Given** a parked run whose reason names `libpq-dev`, **When** the operator adds it to `image.apt`, restarts and continues, **Then** the feature resumes, the package is present, the resumed session removes the `## NEEDS HUMAN` section from `spec.md`, and the feature does not re-escalate.
2. **Given** the same file in the checkout, **When** another operator starts the same target, **Then** their image has the package too, with no per-operator step.
3. **Given** the operator continues without restarting, **When** the run resumes, **Then** the container's environment is the unchanged one, as today for any file edit; the session finds the package still missing, keeps the `## NEEDS HUMAN` section, and the feature re-escalates naming it.

---

### User Story 3 - A feature that changes the environment says when it takes effect (Priority: P2)

When a feature itself changes the environment (a new tool, a version bump in a manager file, a new system package), the session edits `.autonomous.toml` or the manager file in its own branch. The pull request body for that feature says that the change takes effect after the pull request is merged and the container is restarted. A feature that does not touch those files has no such note.

**Why this priority**: The change is in the branch but not in the running container. A reviewer who merges without knowing this will wonder why the tool is still the old version.

**Independent Test**: Run a feature whose task bumps a tool version in `mise.toml`. Check that the pull request body carries the merge-and-restart note. Run one that touches neither file and check the note is absent.

**Acceptance Scenarios**:

1. **Given** a feature that bumps a tool in `mise.toml`, **When** its pull request opens, **Then** the body says the change takes effect after merge and restart.
2. **Given** a feature that edits `.autonomous.toml`, **When** its pull request opens, **Then** the body carries the same note.
3. **Given** a feature that touches neither the file nor a declared manager file, **When** its pull request opens, **Then** the body has no such note.
4. **Given** a feature that changed the environment, **When** its own session keeps running, **Then** it still sees the environment of the running container, not the edited one.

---

### User Story 4 - Agent root is gone, and the old flag says where to go (Priority: P1)

Agent root is removed everywhere: the build flag and what it put in the image, the start-up step and the marker it exported, the module that advertised it to sessions with its launch markers, prompt note and install log, and the "agent root" row of the Configuration page. Invoking `build --agent-root` is refused with a message that names `image.apt` and `image.setup` in the target file. Records written earlier that mention agent root still load and render.

**Why this priority**: Leaving any half of it in place would let operators believe sessions can still repair the environment. The refusal is the project's rule for retired settings: accepting a value the system will not act on is indistinguishable from acting on it.

**Independent Test**: Invoke `scripts/autonomous build --agent-root` and check it exits with a refusal that names `image.apt` and `image.setup`. Build the image and check it has no passwordless privilege escalation. Open Configuration and check there is no "agent root" row. Load a record written before this change that mentions agent root and check it renders.

**Acceptance Scenarios**:

1. **Given** the command `build --agent-root`, **When** it is invoked, **Then** it is refused, nothing is built, and the message names the file keys `image.apt` and `image.setup`.
2. **Given** a start that can still receive the flag (including `release --published`), **When** `--agent-root` is supplied, **Then** it is refused with the same file-key message, not accepted and ignored.
3. **Given** an image built after this change, **When** a session runs in it, **Then** no passwordless privilege escalation exists in the image or in the session's environment.
4. **Given** the container start-up, **When** it completes, **Then** it exports no agent-root marker and performs no agent-root verification.
5. **Given** the Configuration page, **When** it renders, **Then** it has no "agent root" row in any state.
6. **Given** a record written before this change that mentions agent root, **When** it is loaded and rendered, **Then** it loads and renders without error, as pre-existing records of other retired features do.

---

### User Story 5 - Session prompts state that the environment is fixed (Priority: P1)

The implement, converge and remediation prompts state three things: the environment is fixed by `.autonomous.toml`; a session does not install system packages or toolchains by hand; and a session that needs one states the missing dependency by name. These replace the note that told sessions they could install packages.

**Why this priority**: The prompt is the only place a session learns the rule. Without it the removal of root makes sessions improvise or give up in silence.

**Independent Test**: Read the prompt each of the three phases sends. Check each carries the three statements and that none still describes installing packages.

**Acceptance Scenarios**:

1. **Given** an implement, converge or remediation session, **When** its prompt is built, **Then** it states the environment is fixed by `.autonomous.toml`, forbids installing system packages or toolchains by hand, and tells the session to state a missing dependency by name.
2. **Given** any of those prompts, **When** it is read, **Then** it has no sentence that offers or describes installing packages.
3. **Given** a feature whose task is to change the environment, **When** the session reads its prompt, **Then** the prompt tells it to edit `.autonomous.toml` or the manager file in its branch and not in the running container.

---

### Edge Cases

- A session names a dependency that is already declared in the file but absent because the container was not restarted after an edit: the reason still names it, and the operator's fix is the restart, not another edit.
- A session needs two or more missing dependencies: the reason names each one it found, not only the first.
- A session states a missing dependency in an ad-hoc run: it ends in a non-done terminal state with the reason, and the existing ad-hoc behavior for non-done terminals applies. Nothing new parks.
- A session tries to install a package anyway and fails for lack of privilege: that failure is the session's own; the feature still ends as in Story 1 only if the session states the dependency. A session that gives no dependency name ends as it does today for an unexplained failure, with no invented dependency.
- A reason names something that is not a package (for example a network service the run cannot reach): the feature ends non-done with that reason as stated. The operator reads it; nothing in this slice classifies it.
- An operator runs a local image built before this change that still has passwordless privilege escalation: this slice does not inspect or repair it. The next build produces an image without it, and the start-up no longer exports a marker for it.
- The next slice retires the other build flags (`--web`, `--desktop`, `--android`, `--apt`, `--docker`): until it ships, they keep working as today, including `--apt`.
- A previous run's checkpoint is resumed after this change and its record mentions agent root: it loads and renders, and the resumed session gets the new prompt, not the old note.
- A `## NEEDS HUMAN` section left over from a clarify escalation (the operator resumed past clarify without clearing it) is read by the post-session scan like any other: the feature escalates and the reason shows the bullets as written, or the empty-list line when there are none. The operator clears the section; nothing in this slice tells a clarify section from a dependency section.
- The checkpoint of an escalated feature is a phase whose prompt has no fixed-environment note (for example `:analyze` after an auto-remediation escalation, or the target phase of a pre-phase remediation): the section stays in `spec.md` through that phase and is checked by the next implement, converge or remediation session.
- The feature is the one that adds the dependency to the file (for example its own task is "add `libpq-dev` to `image.apt`"): it edits the file in its branch, finishes normally, and its pull request carries the merge-and-restart note. It does not end non-done for needing something it is itself adding.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The `--agent-root` build option MUST be removed, together with everything it put into the image (passwordless privilege escalation and the setting that blocked package removal).
- **FR-002**: Wherever `--agent-root` can still be supplied (the `build` command, and any start command or mode that accepted or refused it), it MUST be refused with exit code 2 and a message that names `image.apt` and `image.setup` in the target file. The same code and message apply under `--published`; the flag MUST NOT reach the exit-79 build-time-option refusal. The refusal MUST create nothing: no image, container, volume or network.
- **FR-003**: The container start-up step that verified privilege escalation and exported the agent-root marker MUST be removed, with its smoke subcommand. The marker MUST NOT be exported by any path.
- **FR-004**: The module that advertised agent root to sessions MUST be removed, together with the launch-environment markers it added, the note it added to implement and converge prompts, and the log of installs written after each session. No session request MUST carry an agent-root option or marker.
- **FR-005**: The "agent root" row of the Configuration page, and the view that produced it, MUST be removed. No state of the page MUST show agent root.
- **FR-006**: Records written before this change that mention agent root MUST still load and render. Nothing in this slice reinstates the behavior they recorded.
- **FR-007**: The constitution passages that describe agent root MUST be removed in the same amendment line as the target file, with the version bump that line requires.
- **FR-008**: The implement, converge and remediation prompts MUST state that the environment is fixed by `.autonomous.toml`, that a session does not install system packages or toolchains by hand, and that a session that needs one states the missing dependency by name in a `## NEEDS HUMAN` section of the feature's `spec.md` (FR-010). No prompt MUST still offer or describe installing packages.
- **FR-009**: The same prompts MUST tell a session whose feature changes the environment to edit `.autonomous.toml` or the manager file in its branch.
- **FR-010**: A feature that cannot proceed because a dependency is missing MUST end `:escalated`, with a reason that names each dependency the session stated. It MUST NOT end `:failed` or `:halted` for this cause. The session signals it by appending a line-anchored `## NEEDS HUMAN` section to the feature's `spec.md` that lists each missing dependency. After every implement, converge and remediation session, the orchestrator MUST run the existing unresolved-`## NEEDS HUMAN` scan of `spec.md` and, on a hit, escalate with the existing `:needs_human` reason carrying the stated names. No new marker, gate or terminal status is introduced.
- **FR-011**: That reason MUST be rendered by the same reason renderer as every other terminal reason, and MUST appear in the run report and on the Run Detail page.
- **FR-012**: For a backlog feature, a non-done terminal for a missing dependency MUST park the run like any other non-done terminal, recording the feature as the one that stopped it. No later feature MUST be released.
- **FR-013**: After the operator edits `.autonomous.toml`, restarts the container and continues the run, the feature MUST resume through the existing continue path, with the environment of the rebuilt image. This slice adds no new resume route. The prompt of the first implement, converge or remediation session after the resume MUST tell it to check each dependency named in the `## NEEDS HUMAN` section of `spec.md` and to remove the section only when every named dependency is present; if any is still missing it MUST leave the section, so the feature re-escalates with the same names. The orchestrator MUST NOT edit `spec.md` itself.
- **FR-014**: When a feature's change set touches `.autonomous.toml` or a manager file the target declares, its pull request body MUST say that the change takes effect after the pull request is merged and the container is restarted. When it touches neither, the body MUST NOT carry the note. The orchestrator MUST NOT read the target file from a feature worktree to decide this. The declared manager files MUST come from the declared-environment data (feature 054): its JSON v1 already carries each manager's declared `files` paths (feature 054), written by the wrapper from the operator checkout; this slice relies on that field and pins it with a test. When that data is absent or malformed, only `.autonomous.toml` triggers the note.
- **FR-015**: Operator documentation and the project instructions MUST no longer describe agent root, except in a note that marks it as a retired surface and points to `image.apt` and `image.setup`.
- **FR-016**: The other build options (`--web`, `--desktop`, `--android`, `--apt`, `--docker`) MUST behave exactly as today. Commands and runs that never involved agent root MUST behave byte-identically.
- **FR-017**: No check in the default test suite or the image runtime checks MUST exercise agent root as a working feature. Checks that guarded its absence from a published image MAY remain.

### Key Entities

- **Missing-dependency reason**: the reason of an `:escalated` terminal state; carries the name of one or more dependencies the session stated in a `## NEEDS HUMAN` section of `spec.md`; uses the existing `:needs_human` reason shape; rendered like any other reason; stored in the existing terminal reason of the feature run.
- **Environment-change note**: fixed text in a feature's pull request body, present only when the feature's change set touches the target file or a declared manager file (manager `files` paths taken from the declared-environment JSON).
- **Retired-setting refusal**: the message shown when `--agent-root` is supplied; names `image.apt` and `image.setup`.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: In a run where a session needs a package the image lacks, 100% of the features that cannot proceed end non-done with a reason that names that package; none ends done with a package installed by hand.
- **SC-002**: After the operator adds the named package to the file, restarts and continues, the same feature resumes and completes its blocked step without any second edit, in one restart.
- **SC-003**: `--agent-root` is refused with exit 2 in every invocation form (`build`, `shell`, `console`, `release`, with or without `--published`), and each refusal names both file keys.
- **SC-004**: No image built after this change allows a session to gain root without a password.
- **SC-005**: Every pull request of a feature that bumps a manager-file version or edits the target file carries the merge-and-restart note; no pull request of a feature that does not has it.
- **SC-006**: 100% of records written before this change that mention agent root load and render without error.
- **SC-007**: A search of the operator documentation, the project instructions and the constitution finds agent root only in retired-surface notes.

## Assumptions

- Agent root has no released users outside the team; the cut is hard, with no deprecation period, as for the other removals of this series.
- The refusal of the flag follows the constitution's rule for retired settings: refused on every surface that can supply it, naming what replaces it.
- The agent-root marker set by the container start-up is not a setting an operator supplies, so only the flag is refused; the marker is simply no longer set or read.
- `WITH_AGENT_ROOT` was an internal build argument the wrapper always set from its own option state, overwriting any value in the operator's environment; it was never an operator surface. It disappears with the build argument and is not refused.
- A session signals a missing dependency through the existing `## NEEDS HUMAN` marker in `spec.md` and the `:needs_human` reason, not a new marker (FR-010).
- The environment-change note is decided from the paths a feature's change set touches, against the files the operator's checkout declares (delivered through the declared-environment JSON), so the orchestrator never reads the target file from a worktree (constitution Principle III, one file, operator checkout only).
- Initialization sessions (`init`) are not affected apart from dropping their own pass-through of the agent-root option.
- The default list of base system packages (`build-essential`, `make`) stays in the image; it is not part of agent root.
- The store schema does not change; the reason is stored in the existing terminal reason of a feature run.
- Retiring the other build flags, and rewriting the documentation of those flags, is the next slice (`005-removals/002`).
