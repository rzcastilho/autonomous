# Feature Specification: Target file and start refusal

**Feature Branch**: `052-target-file-start-refusal`

**Created**: 2026-11-20

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/001-mvp/001-target-file-and-start-refusal.md" — version 1 of the tracked target file (`.autonomous.toml`, `[image]` table only), validated on the host before any start creates anything, with a dedicated refusal when the file is missing and Constitution Principle III amended to 9.0.0.

## Clarifications

### Session 2026-11-20

- Q: Which exit code should a start use when the target checkout has no `.autonomous.toml`? → A: `83`, the next free code after 75–82.
- Q: Should the start also warn when a declared manager file differs from its committed version? → A: Yes. One warning per file that differs, `.autonomous.toml` and each manager `files` entry. The start proceeds.
- Q: When a start has more than one problem, which check runs first? → A: Argument and target checks (2, 4, 79, 80) first, then the target file (83 or 2), then `docker pull`, engine and volume steps (81, 82, 77, 78).

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A start without the target file is refused cleanly (Priority: P1)

An operator starts the orchestrator against a target repository that does not declare its environment. The start stops at once, says that the target file is missing, tells the operator which command creates it, and leaves nothing behind.

**Why this priority**: This is the gate every later slice depends on. Without a mandatory file, a target's needs stay spread over build flags, a host-only file and the operator's memory. It is also the smallest slice that can ship alone.

**Independent Test**: Run `release --target <repo>` against a checkout with no `.autonomous.toml`. Check the exit code, the message, and that no image, container, network, volume or store record exists afterwards.

**Acceptance Scenarios**:

1. **Given** a target checkout with no `.autonomous.toml`, **When** the operator runs `release --target <repo>`, **Then** the command exits with code 83, the message names `scripts/autonomous init`, and nothing is created.
2. **Given** the same checkout, **When** the operator runs `shell` or `console`, **Then** the result is identical to scenario 1.
3. **Given** the same checkout, **When** the operator runs `build`, `stop`, `port`, `viewer`, `remote`, `rpc` or `reset-cache`, **Then** the command does not refuse for a missing file.

---

### User Story 2 - A valid target file is accepted (Priority: P1)

An operator declares system packages, setup commands and toolchain managers in `.autonomous.toml` at the target root. The start reads the file and accepts it. The file states what the target needs; it never lists a tool with a version.

**Why this priority**: Refusing a missing file is useful only if a correct file passes. This story defines version 1 of the schema.

**Independent Test**: Place a file with `version = 1`, an `[image]` table with `apt`, `setup` and one `[[image.manager]]` entry in a target checkout. Start against it and confirm the start proceeds past validation.

**Acceptance Scenarios**:

1. **Given** a file containing only `version = 1`, **When** the operator starts, **Then** the file is valid.
2. **Given** a file with `image.apt` (names in the same grammar as today's `--apt`), `image.setup` (ordered single-line commands) and a manager entry with `name`, `install` and `run`, **When** the operator starts, **Then** the file is valid.
3. **Given** a manager entry with `files`, `path` and `env`, **When** the operator starts, **Then** each key is checked by its rule and a conforming entry is valid.
4. **Given** two manager entries with the same `name`, or a `name` with uppercase letters, **When** the operator starts, **Then** the file is invalid and the message names the key.

---

### User Story 3 - An invalid target file reports every violation at once (Priority: P1)

An operator edits the file by hand and makes several mistakes. One start lists all of them, each naming its key, then exits. The operator fixes them in one pass.

**Why this priority**: A start that reports one error per attempt wastes a build cycle per mistake. All-violations reporting follows the rule that user-defined volumes already use.

**Independent Test**: Put an unknown table, a `token` key and a manager whose `files` entry is `../x` in one file. Start once. Confirm all three violations are reported, each naming its key, and the exit code is 2.

**Acceptance Scenarios**:

1. **Given** a file with an unknown table, a `token` key and a manager `files` entry of `../x`, **When** the operator starts, **Then** one start reports all three violations, each naming its key, and exits 2.
2. **Given** a file with `version = 2` or no `version`, **When** the operator starts, **Then** the start reports a version violation and exits 2.
3. **Given** a file that uses the `capabilities`, `volume`, `registry` or `run` tables, **When** the operator starts, **Then** each is reported as an unknown table.
4. **Given** a manager `env` entry that sets a reserved variable, or a variable another entry already sets, **When** the operator starts, **Then** the start reports a violation naming the variable and exits 2.
5. **Given** an invalid file, **When** the start exits, **Then** no image, container, network, volume or store record exists.

---

### User Story 4 - The checkout's file is the one that counts (Priority: P2)

An operator tries a change to the file in their checkout before committing it, and a session in a feature worktree may edit the file too. The start always reads the operator's checkout, warns when the file is not committed as written, and ignores any copy in a worktree.

**Why this priority**: The file steers the environment of every session. Reading it from a place a session can write would let a session change its own environment. The warning lets an operator try an uncommitted change without hiding that it is uncommitted.

**Independent Test**: Edit the file in the checkout without committing, start, and check for one warning. Then edit it in a feature worktree and start again, and check the start used the checkout's copy.

**Acceptance Scenarios**:

1. **Given** a valid file that differs from its committed version, **When** the operator starts, **Then** the start prints one warning naming the file and proceeds.
2. **Given** a valid file identical to its committed version, **When** the operator starts, **Then** no warning is printed.
3. **Given** a session edited `.autonomous.toml` in a feature worktree, **When** the operator starts again, **Then** the start uses the checkout's copy and ignores the worktree's.
4. **Given** the checkout's working tree has edits not yet committed, **When** the operator starts, **Then** the uncommitted content applies.
5. **Given** a valid file whose manager lists `mise.toml` in `files`, and `mise.toml` has uncommitted edits, **When** the operator starts, **Then** the start prints one warning naming `mise.toml` and proceeds.

---

### User Story 5 - The constitution allows the file (Priority: P2)

The project constitution forbids the orchestrator from reading any configuration from a target. It is amended so that this one file is allowed, with its limits written down.

**Why this priority**: The file contradicts the current text of Principle III. The amendment must land with the feature so the rule and the behaviour never disagree.

**Independent Test**: Read the constitution after the change. Check the version is 9.0.0, the Sync Impact Report explains the bump, and Principle III states the three limits below.

**Acceptance Scenarios**:

1. **Given** the amended constitution, **When** a reviewer reads Principle III, **Then** it says the orchestrator reads this one file from the operator checkout only.
2. **Given** the amended constitution, **When** a reviewer reads Principle III, **Then** it says a target without the file is refused.
3. **Given** the amended constitution, **When** a reviewer reads Principle III, **Then** it says the orchestrator still writes no configuration into a target, except through an operator-invoked `init` that proposes the file as a pull request.

---

### Edge Cases

- The file exists but is empty or is not valid TOML: the start reports a parse violation and exits 2. The message does not name a key that cannot be located.
- The file is a directory, a symbolic link out of the repository, or unreadable: the start reports a violation and exits 2.
- `version` is present but is not an integer (`"1"`, `1.0`, `true`): version violation.
- A command string in `setup`, `install` or `run` holds a line break, or is empty or whitespace only: violation naming the key and the list index.
- A `files` entry is absolute, has a drive prefix, holds a backslash, normalizes outside the repository (`a/../../x`), or names a path that is a directory or does not exist in the checkout: violation naming the key and the entry.
- A key named like a credential (`token`, `password`, `secret`, `token_env`) is refused as an unknown key, and the message does not echo the value.
- A `path` entry is not absolute: violation.
- The target is not under version control, or the file is untracked: the start cannot compare with a committed version. It prints the same warning and proceeds, because a file that is not committed differs from its committed version.
- The `--target` checkout is a worktree itself: the start reads that working tree. It never reads a different worktree.
- A `release --published <ref>` start with `--apt` and no target file exits 79, not 83, because option checks run first. A `--published` start with no target file exits 83 before any `docker pull`.
- Two violations name the same key: each is listed once per distinct cause.
- Python 3.11 or later is missing on the host: the start refuses with a message that names the requirement, as user-defined volumes do today, and nothing is created.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The target file MUST be named `.autonomous.toml` and sit at the root of the target repository.
- **FR-002**: The file MUST contain `version = 1`. A missing `version`, a non-integer value or any value other than `1` MUST be a violation.
- **FR-003**: The file MUST accept an `[image]` table with `apt`, `setup` and `manager` keys, and no other table or key.
- **FR-004**: `image.apt` MUST be a list of system package names that follow the same name grammar as the existing `--apt` build option.
- **FR-005**: `image.setup` MUST be an ordered list of single-line shell commands. A command with a line break MUST be a violation.
- **FR-006**: Each `[[image.manager]]` entry MUST have `name`, `install` and `run`. `name` MUST use lowercase letters, digits and hyphens, MUST start with a letter or digit, and MUST be unique across entries. `install` and `run` MUST be lists of single-line commands.
- **FR-007**: A manager entry MAY have `files`, `path` and `env`. `files` MUST hold repository-relative, normalized paths that stay inside the repository and name regular files that exist in the checkout. `path` MUST hold absolute directories. `env` MUST be a table of strings.
- **FR-008**: Manager `env` names MUST follow the reserved-variable rules that user-defined volumes already apply. One variable MUST be set by at most one manager entry.
- **FR-009**: The schema MUST NOT have a key that lists a tool together with a version. The orchestrator MUST NOT know any manager by name.
- **FR-010**: The file MUST contain no secret. A key named like a credential MUST be refused as an unknown key. The file MUST NOT name a host variable: no key takes a host variable name (such keys, like `token_env`, are unknown), and `env` values are literal strings that are never expanded from the host environment.
- **FR-011**: The `capabilities`, `volume`, `registry` and `run` tables MUST be refused as unknown tables in this version.
- **FR-012**: The start MUST read the file from the working tree of the `--target` checkout at every `shell`, `console` and `release`, and MUST NOT read it from a feature worktree.
- **FR-013**: Uncommitted edits in the checkout MUST apply.
- **FR-014**: The file MUST be parsed and validated on the host before any image, container, network, volume or store record is created.
- **FR-014a**: The target-file check MUST run after the argument and target checks (exit codes 2, 4, 79, and 80 for a root host identity) and before `docker pull`, the engine sidecar and volume steps (exit codes 81, 82, 77, 78). An earlier refusal keeps its code even when the target file is also missing or invalid. The published image label check (80 for a pre-050 reference) runs after `docker pull`, so after the target-file check.
- **FR-015**: One start MUST report all violations, each naming its key, and MUST exit with code 2.
- **FR-016**: When the checkout has no `.autonomous.toml`, `shell`, `console` and `release` MUST exit with a dedicated code, MUST print a message that names `scripts/autonomous init`, and MUST create nothing.
- **FR-017**: The dedicated "no target file" exit code MUST be `83`. It MUST be recorded where the wrapper documents its exit codes.
- **FR-018**: `build`, `stop`, `port`, `viewer`, `remote`, `rpc` and `reset-cache` MUST NOT require the file.
- **FR-019**: When a valid `.autonomous.toml`, or a file named in a manager's `files`, differs from its committed version, the start MUST print one warning per such file, naming it, and MUST proceed. Files identical to their committed version MUST produce no warning.
- **FR-020**: A start with a missing or invalid file MUST leave the host as it was: no image, container, network, volume or store record.
- **FR-021**: Validation MUST run with the host's standard-library Python only, and MUST add no new dependency to the host or to the Elixir application.
- **FR-022**: The constitution MUST be amended to version 9.0.0. Principle III MUST state that the orchestrator reads this one file from the operator checkout only, refuses a target without it, and writes no configuration into a target except through an operator-invoked `init` that proposes the file as a pull request.
- **FR-023**: The amendment MUST include a Sync Impact Report that explains the major bump, and the documents that describe the old rule (`CLAUDE.md`, `docs/container.md`, `docs/runbook.md`, `docs/enforcement.md`) MUST be updated in the same change.

### Key Entities

- **Target file**: The tracked `.autonomous.toml` at a target repository's root. It states what the target needs in order to run. Version 1 holds one table, `image`.
- **Image declaration**: The `[image]` table. It holds a list of system package names, an ordered list of setup commands, and zero or more manager entries.
- **Manager entry**: A free-form description of one tool that installs other tools. It has a unique name, install commands, run commands, and optionally the target files it reads, directories to put on the search path, and environment variables.
- **Violation**: One finding about the file. It names the key it concerns, states the cause, and counts toward the exit code.
- **Checkout**: The working tree that `--target` names. It is the only source of the file.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A start against a checkout without the file exits with the dedicated code, names `init` in its message, and leaves zero images, containers, networks, volumes and store records created, in 100% of the runs of `shell`, `console` and `release`.
- **SC-002**: A file with three different violations produces one report that lists all three, each with its key, after one start — not one per attempt.
- **SC-003**: The commands `build`, `stop`, `port`, `viewer`, `remote`, `rpc` and `reset-cache` behave exactly as before on a target with no file: same output and same exit code.
- **SC-004**: Each file (target file or declared manager file) whose content differs from its committed version produces exactly one warning per start; files that match their commit produce none.
- **SC-005**: After a session edits the file in a feature worktree, the next start uses the checkout's content in every case.
- **SC-006**: A target that already declares volumes in its host-only file starts as before, with output and behaviour unchanged, because this slice adds no use of the new file beyond validation.
- **SC-007**: A reviewer can find the 9.0.0 amendment, its three limits and its Sync Impact Report in the constitution without reading any other file.

## Assumptions

- The dedicated exit code `83` collides with nothing: the wrapper already uses 1–5 and 75–82.
- The message wording for a missing file is not fixed here, except that it names `scripts/autonomous init`.
- This slice only validates and refuses. It builds no image and changes no running behaviour; a valid file has no effect other than letting the start proceed.
- `init` is delivered by a later slice. Until then the message names a command that does not yet exist, which is accepted because no target can start without the file either way.
- The existing host-only volumes file keeps working unchanged in this slice. Moving volumes into the target file is a later slice.
- Validation rules for package names and reserved variables are reused from the existing build option and the existing volumes validation. This slice defines no new grammar for them.
- A target that has no version control is treated as having no committed version, so the warning is shown (see edge cases).
- Operators run the wrapper on a host with Python 3.11 or later, as user-defined volumes already require once a declaration exists. From this slice the requirement applies to every `shell`, `console` and `release`.
- The Elixir application does not read the file. The wrapper hands the resolved configuration to it in a later slice.

## Scope Boundary

This slice validates and refuses. It builds no image. The `capabilities`, `volume`, `registry` and `run` tables are still refused as unknown.
