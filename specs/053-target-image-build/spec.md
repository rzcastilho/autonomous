# Feature Specification: Target image build

**Feature Branch**: `053-target-image-build` (stacked on `052-target-file-start-refusal`)

**Created**: 2026-11-21

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/001-mvp/002-target-image-build.md, stack the branch over the current one" — every `shell`, `console` and `release` builds, or reuses, an image made from the target's own `.autonomous.toml` (system packages, toolchain managers, setup commands), so a session finds its tools present before it starts.

## Clarifications

### Session 2026-11-21

- Q: Do `install`, `run` and `setup` commands run as root or as the image user? → A: Root, inside the build only. The source recommends it and the feature brief states it. Installed tools are made usable by any non-root user.
- Q: Is the image tag recorded with the run, or only printed at start? → A: Only printed at start. The run record and the store are unchanged.
- Q: Which exit code does a failed build use? → A: `84`, the next free code after 83 (no target file).
- Q: How do a manager's `path` and `env` reach sessions? → A: Baked into the target image as its environment (`env` as variables, `path` as the `PATH` prefix and as `AUTONOMOUS_TARGET_PATH`). The wrapper passes nothing extra at start. *Amended at plan (2026-11-21):* the Erlang VM puts its own `erts-*/bin` and `bin` ahead of the `PATH` that sessions inherit, and in the dev shape `mise exec` puts the orchestrator's toolchain first. So the image `PATH` alone cannot put the manager `path` first. Each session's launch env therefore prepends `AUTONOMOUS_VOLUME_PATH` and `AUTONOMOUS_TARGET_PATH` to the inherited `PATH`. The entrypoint's first step removes the `AUTONOMOUS_TARGET_PATH` directories from `PATH` before any helper runs, and execs the VM with that cleaned `PATH`. The entrypoint and the VM therefore always run on the base toolchain. `docker exec` shells keep the image `PATH`. Manager `env` stays in the image environment. In the dev shape, the orchestrator's own `mise exec` can read a manager's `MISE_*` variables. This is a documented dev-shape limit. The application change is small. The store does not change.
- Q: What happens when two starts of the same target need the same new image at once? → A: A per-segment host lock is held only around the tag check and the build. The second start waits, then finds the image and reuses it. The existing exit-75 refusal for an already-served target is unchanged.
- Q: What does the operator see while a build runs? → A: One line per build step as it starts (packages, `<manager>: <command>`, `setup: <command>`). On failure, the end of the output. The full log goes to a file under the state root, and its path is printed.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A session finds the target's tools without installing anything (Priority: P1)

An operator starts the orchestrator against a target whose `.autonomous.toml` declares a `mise` manager with `files = ["mise.toml"]`. The start builds an image from that file. When a session begins, every tool that `mise.toml` lists is already on its `PATH`. Nothing is installed by hand at run time.

**Why this priority**: This is the point of the feature. Today one image serves every target and sessions install toolchains at run time. Without this story, nothing else here has value.

**Independent Test**: Declare a `mise` manager with `files = ["mise.toml"]` in a target. Start, open a shell in the container, and run each tool named in `mise.toml` with no install step. Confirm each one runs.

**Acceptance Scenarios**:

1. **Given** a valid file that declares a `mise` manager with `files = ["mise.toml"]`, **When** the operator starts and a session runs a tool listed in `mise.toml`, **Then** the tool is found on `PATH` and runs without any install.
2. **Given** a manager that declares `path` and `env`, **When** a session starts, **Then** the `path` directories precede the base `PATH` and the `env` variables are set in every session.
3. **Given** a manager that installs another version of the runtime that the base agent CLI uses, **When** a session starts, **Then** the agent CLI still works.
4. **Given** a file with `apt` packages, **When** the image is built, **Then** those packages are present before any manager runs.

---

### User Story 2 - The image is rebuilt only when its inputs change (Priority: P1)

An operator starts the same target many times. When nothing that shapes the image has changed, the start reuses the existing image and begins at once. When a declared input changes — for example one version in `mise.toml` — the next start builds a new image.

**Why this priority**: A build on every start would make the feature unusable. A reuse that ignores a real change would run sessions on a stale environment.

**Independent Test**: Start twice with no change and confirm the second start prints "reused" and runs no build. Change one version in `mise.toml`, start, and confirm a new tag and a build.

**Acceptance Scenarios**:

1. **Given** an image exists for the current inputs, **When** the operator starts, **Then** the start prints one line with the tag and "reused", and runs no build.
2. **Given** only a version in `mise.toml` changed, **When** the operator starts, **Then** the tag differs from the previous one and the image is built.
3. **Given** the normalized `[image]` table changed, **When** the operator starts, **Then** the tag differs and the image is built.
4. **Given** the base image changed (a new published reference, or a rebuilt local image), **When** the operator starts, **Then** the tag differs and the image is built.
5. **Given** two files that differ only in whitespace, ordering of unrelated keys or comments, **When** the operator starts, **Then** the normalized table is the same and the tag is the same.
6. **Given** a build, **When** the start prints its line, **Then** the line names what changed against the segment's previous image (base, packages, manager files, setup).

---

### User Story 3 - A failed build refuses the start and says where (Priority: P1)

An operator declares a `setup` command that fails. The start does not go on. It names the failing command, shows the end of the build output, exits with the build-failure code, and leaves nothing behind.

**Why this priority**: A broken declaration must be found at start, with enough output to fix it, and must not leave half a run on the host.

**Independent Test**: Declare a `setup` command that exits non-zero. Start. Check the exit code, the named command, the output tail, and that no container, network, volume or store record exists.

**Acceptance Scenarios**:

1. **Given** a `setup` command that exits non-zero, **When** the operator starts, **Then** the start names that command and exits with `84`.
2. **Given** a manager `install` or `run` command that fails, **When** the operator starts, **Then** the message names the manager and the command.
3. **Given** a system package that cannot be installed, **When** the operator starts, **Then** the message names the package step.
4. **Given** any failed build, **When** the start exits, **Then** the last lines of the build output are shown, and no container, network, volume or store record exists.
5. **Given** a failed build, **When** the operator fixes the file and starts again, **Then** the build runs again; a failure is never reused.

---

### User Story 4 - Tools work under any non-root user (Priority: P2)

A published image runs under the operator's host UID, which may be any non-root value. A tool installed by a manager must run for that user, not only for root.

**Why this priority**: Commands run as root in the build, so a tool can end up readable by root only. Published images already run under any UID, and the target layer must not break that.

**Independent Test**: Start the container under UID 1003 and run a tool installed by the manager. Confirm it executes.

**Acceptance Scenarios**:

1. **Given** the container runs under UID 1003, **When** a session runs a tool a manager installed, **Then** the tool executes.
2. **Given** a manager `path` directory, **When** the container runs under any non-root UID, **Then** that user can read and execute the files in it.

---

### User Story 5 - Build commands run in isolation (Priority: P2)

An operator reads a target file that comes from a repository they do not fully trust. The commands in it run only inside the build. They see no host path and no credential.

**Why this priority**: Declared commands are arbitrary shell. The boundary that makes this acceptable is that the build holds nothing of the host.

**Independent Test**: Declare a `setup` command that lists host-mounted paths and prints credential variables. Start. Confirm that no host path is visible, and that no credential is present.

**Acceptance Scenarios**:

1. **Given** any declared command, **When** it runs, **Then** no host path is mounted into the build.
2. **Given** any declared command, **When** it runs, **Then** no credential is present: no publishing variable, no SSH agent, no host login.
3. **Given** the target repository holds files other than the declared manager `files`, **When** the image is built, **Then** the build context holds the declared manager files and nothing else from the target.

---

### User Story 6 - Old images do not pile up (Priority: P3)

Each rebuild creates a new image for the segment. After a build succeeds, the segment's older target images that no container (running or stopped) uses are removed. `stop --purge` removes all of the segment's target images.

**Why this priority**: Toolchain images are large. Without cleanup, disk use grows with every file change.

**Independent Test**: Build three images for one segment by changing the file twice. Confirm only the latest remains after the last build. Run `stop --purge` and confirm none remain.

**Acceptance Scenarios**:

1. **Given** a successful build, **When** the segment has other target images that no container (running or stopped) uses, **Then** they are removed.
2. **Given** a target image that a container still uses, **When** another build succeeds, **Then** that image is kept.
3. **Given** a failed build, **When** the start exits, **Then** no existing image is removed.
4. **Given** `stop --purge`, **When** it completes, **Then** all target images of the segment are removed.
5. **Given** images of another segment, **When** any cleanup runs, **Then** they are untouched.

---

### Edge Cases

- **Missing or invalid file**: the start is refused as in the target-file slice (83 or 2) before any hash or build. This slice never builds from a file that did not validate.
- **File with only `version = 1`**: valid. The tag is still computed and an image is built or reused; no layer beyond the base adds content.
- **No `mise.toml` change but a file named in `files` changed**: any manager file's content changes the hash. Whitespace-only edits to a manager file do change it, because its content is hashed as written.
- **Manager `files` entry missing at build time**: already a violation at validation (exit 2). It never reaches the build.
- **Base differs per start shape**: `release --published <ref>` uses the pulled reference; `shell`, `console` and `release` otherwise use the locally built dev or release image. The same file under two bases gives two tags.
- **Two targets build at once**: builds of different targets do not block each other.
- **Two starts of the same target**: one holds the segment's build lock and builds; the other waits, then reuses the image. Afterwards the existing exit-75 refusal decides which start gets the instance.
- **Build output very long**: the terminal shows step lines only; on failure it shows the last lines of output, bounded. The full output stays in the log file.
- **No previous image in the segment**: the build line says it is the first image of the segment. It does not invent a "changed" list.
- **A container uses an old image while a new one is built**: the old image is kept until no container uses it. It is removed by a later successful build or `stop --purge`.
- **Build interrupted** (Ctrl-C, host failure): no half-built image counts as present. The next start builds again.
- **A tool the manager installs shadows a base tool** (a second runtime version): the base agent CLI keeps working.
- **A manager ships `python3`, `node` or `git` on its `path`**: the entrypoint's helpers still use the base tools; sessions and `docker exec` shells see the manager's.
- **Capabilities** (browsers, display, Android, container client): not built here. They stay where the base image has them today.

## Requirements *(mandatory)*

### Functional Requirements

**Tag and identity**

- **FR-001**: On every `shell`, `console` and `release`, after the target file validates, the wrapper MUST compute a tag of the form `autonomous-target-<segment>:<hash>`, where `<segment>` is the existing instance segment.
- **FR-002**: `<hash>` MUST cover the digest of the base image, the normalized `[image]` table, and the content of every declared manager file.
- **FR-003**: The normalized `[image]` table MUST NOT depend on comment text, key order or whitespace of the file.
- **FR-004**: Changes to anything outside `[image]` and the declared manager files MUST NOT change the tag.
- **FR-005**: The base MUST be whatever the start would have used: the published reference given to `release --published`, or the locally built dev or release image otherwise.
- **FR-006**: The wrapper MUST build the image when no image with the computed tag exists, and MUST reuse it when one exists.

**Layers and build context**

- **FR-007**: The generated layers MUST follow a fixed order: system packages; then each manager in file order (its `install` commands, a copy of its `files` at their repository-relative paths, its `run` commands, then its `path` and `env`); then `setup` commands.
- **FR-008**: The build context MUST hold the declared manager files and nothing else from the target.
- **FR-009**: Commands MUST run as root inside the build, with no host path mounted and no credential present.
- **FR-010**: Installed tools MUST be readable and executable by any non-root user.
- **FR-011**: A manager's `path` and `env` MUST be part of the target image's environment, so every container started from the tag has them. In every session, its `path` MUST follow only the declared volume path directories and MUST precede every other `PATH` entry, including the directories that the orchestrator's VM and toolchain put on `PATH`. The session launch env MUST prepend the declared volume path and then the manager `path` to the inherited `PATH`. The orchestrator VM MUST boot on its own toolchain, never on one a manager installed. The container entrypoint and the orchestrator VM MUST run with the manager `path` directories removed from `PATH`.
- **FR-012**: The agent CLI of the base MUST keep working when a manager installs another version of the runtime the CLI uses.
- **FR-013**: Capabilities (browsers, display, Android, container client) MUST NOT be built by this feature and MUST stay as the base image has them today.

**Start output and cleanup**

- **FR-014**: The start MUST print one line with the tag and whether the image was reused or built.
- **FR-014a**: During a build, the start MUST print one line per build step as the step starts: the system packages step, `<manager>: <command>` for each manager command, and `setup: <command>` for each setup command. It MUST NOT stream the raw build output to the terminal.
- **FR-014b**: Every build MUST write its full output to a log file under the state root, and the start MUST print the log file's path on failure.
- **FR-015**: When it builds, the line MUST name what changed against the segment's previous image (base, packages, manager files, setup). When the segment has no previous image, the line MUST say so.
- **FR-016**: After a successful build, the wrapper MUST remove the segment's other target images that no container (running or stopped) uses.
- **FR-017**: `stop --purge` MUST remove all target images of the segment.
- **FR-018**: Cleanup MUST NOT touch images of another segment, the base image, or an image that any container uses.
- **FR-019**: The tag MUST be printed only. It MUST NOT be written to the run record or the store.

**Failure**

- **FR-020**: A failed build MUST refuse the start with the dedicated exit code `84`, and this code MUST be recorded where the wrapper documents its exit codes.
- **FR-021**: The message MUST name the failing step (system packages, the manager name and its command, or the `setup` command), MUST show the end of the build output, and MUST print the path of the full build log.
- **FR-022**: A failed build MUST leave no container, network, volume or store record, and MUST NOT remove any existing image.
- **FR-023**: A failed build MUST NOT be reused: the next start builds again.

**Concurrency and compatibility**

- **FR-024**: Builds of different targets MAY run at the same time.
- **FR-025**: The wrapper MUST hold a per-segment host lock around the tag check and the build. A second start of the same segment MUST wait for the lock, then reuse the built image. The lock MUST be released when the build ends, fails or is interrupted, and MUST NOT change the existing exit-75 refusal for an already-served target.
- **FR-026**: `build`, `stop` (without `--purge`), `port`, `viewer`, `remote`, `rpc`, `reset-cache`, `volumes` and `test` MUST NOT compute a tag or build a target image.
- **FR-027**: The wrapper MUST NOT pass manager `path` or `env` at start; the image carries them. The Elixir application MUST NOT read the file. The only application change is the session `PATH` prefix of FR-011, which comes from the container environment. When neither prefix variable is set, the launch env MUST be byte-identical to today's. The store does not change.

### Key Entities

- **Target image**: The image a target's sessions run in. It is the base plus the layers declared in the target file. It is identified by its tag.
- **Image tag**: `autonomous-target-<segment>:<hash>`. The segment names the instance; the hash names the inputs.
- **Image inputs**: The base digest, the normalized `[image]` table and the content of every manager file. Anything else has no effect on the tag.
- **Segment**: The existing instance segment that scopes a target's containers, volumes and now its images.
- **Build step**: One unit of the build that can fail: the system packages, one manager command, or one `setup` command. Each has a name that a failure message can show.
- **Build-failure code**: The dedicated exit code `84`.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: After a start, 100% of the tools declared through a manager's files are found by a session with zero install steps at run time.
- **SC-002**: A start with unchanged inputs runs no build and prints "reused", in 100% of repeated starts.
- **SC-003**: A change to one version in a declared manager file produces a different tag and a build on the next start, in 100% of cases.
- **SC-004**: Whitespace, comment or key-order edits to `.autonomous.toml` leave the tag unchanged.
- **SC-005**: A failing declared command refuses the start with exit `84`, names the command, and shows the end of the build output, in 100% of failures. The host has zero new containers, networks, volumes and store records.
- **SC-006**: Under UID 1003, every tool a manager installed executes.
- **SC-007**: After a successful build, the segment holds at most one target image that no container (running or stopped) uses, and `stop --purge` leaves none.
- **SC-008**: No declared command can read a host path or a credential during the build.
- **SC-009**: The build context holds the declared manager files and no other target file.
- **SC-010**: When the image is reused, starts of a target whose file declares nothing beyond `version = 1` behave as before. They add at most two image inspections and one lock, and print only the one tag line. The first start builds the minimal target image and prints its step lines.

## Assumptions

- **Prerequisite**: The target file and its validation (spec 052) are in place. This slice runs only on a file that validated.
- Exit code `84` collides with nothing: the wrapper uses 1–5 and 75–83.
- The failure tail shows the last 40 lines of build output by default.
- Old build log files are kept per segment and replaced by the next build of the same segment; they hold no credential, because none is present in the build.
- The format of the tag line is not fixed here, except that it holds the tag and "reused" or "built", and, for a build, the changed inputs.
- The set of "what changed" categories for this slice is: base, packages, manager files, setup. Capabilities are not built here.
- A target that has no image yet in its segment is a first build. The line says so.
- Registry credentials for private package registries are out of scope. No credential reaches the build in this slice.
- The `[run]`, `[[volume]]` and `[[registry]]` tables stay refused as unknown in this slice. They have no effect on the tag.
- The host has a working container engine and enough disk for the target image. A host that cannot build fails as any failed build does.
- Host-only volumes declared today keep working unchanged.

## Scope Boundary

Capabilities (browsers, display, Android, container client) are not built here. They stay where the base image has them today. This slice does not minimize the base image, does not add `init`, and does not move volumes, registries or run settings into the file.
