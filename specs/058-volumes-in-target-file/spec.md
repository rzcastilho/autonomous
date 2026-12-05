# Feature Specification: Volumes in the target file

**Feature Branch**: `058-volumes-in-target-file`

**Created**: 2026-11-24

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/003-target-settings/001-volumes-in-target-file.md" — the volumes that keep a target's caches and build output across restarts are declared in the tracked `.autonomous.toml`, so every operator of that target gets the same volumes without copying a private file between machines.

## Clarifications

### Session 2026-11-24

- Q: How do `volumes --target`, `reset-cache --volume` and `stop --purge` treat `.autonomous.toml`, given spec 052 says they never read it? → A: `volumes` and `reset-cache` read only the `[[volume]]` table (validating only volume entries, ignoring other tables; absent file = no declaration); `stop` never reads the file; the 052 rule is amended for those two commands.
- Q: What do `volumes --target` and `reset-cache` do when a host `volumes.toml` still exists for the segment? → A: Ignore it silently; only the start (FR-009) detects and refuses it.
- Q: Which exit code do the host-file start refusal and `volumes --init` use? → A: Exit 2 for both; the host-file refusal ends with the target-file closing line `nothing was started; fix .autonomous.toml and retry`.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Volumes declared in the tracked file (Priority: P1)

An operator adds `[[volume]]` entries to the target's `.autonomous.toml` and starts the target. The start validates the entries, creates the labelled volumes, prepares their ownership and applies their variables and `PATH` prefix to the agent services. A second operator who checks out the same target gets the same volumes with no private file to copy.

**Why this priority**: This is the point of the slice. Today the declaration lives in a host-only file that each operator must create and keep in step by hand.

**Independent Test**: Declare one volume with `name`, `path`, `env` and `path_dirs` in a target file, start the target, and check that the volume exists with its labels, that the declared variable and the `PATH` prefix reach agent services only, and that `volumes --target <repo>` lists it as declared and present.

**Acceptance Scenarios**:

1. **Given** a target file declaring a volume `go-cache`, **When** the target starts, **Then** a labelled named volume for that target segment exists, is mounted at the declared path, and its variables and `PATH` prefix apply to agent services only.
2. **Given** a target file with no `[[volume]]` entry, **When** the target starts, **Then** no volume is created and the start behaves as it does today for a target with no declaration.
3. **Given** declared volumes, **When** the operator runs `reset-cache --volume <name>` or `stop --purge`, **Then** the named volume (or all declared volumes) is cleared or removed, as before.
4. **Given** declared volumes, **When** the operator opens the Configuration page, **Then** the declared-volumes group shows each volume with its space used, as before.

---

### User Story 2 - Existing cached data survives the move (Priority: P1)

An operator who already declared `go-cache` in the host `volumes.toml` moves the same entry into the target file, deletes the host file and starts. The start reuses the existing volume and its content.

**Why this priority**: The cut is hard. If the move discarded caches, every operator would pay a cold rebuild, and the migration path would have a cost that nothing justifies.

**Independent Test**: Start with a populated `go-cache` volume created by a host declaration, move the entry into the file, delete the host file, start, and check the volume is the same one with its content intact.

**Acceptance Scenarios**:

1. **Given** a volume created from a host declaration, **When** the same entry appears in the target file and the start runs, **Then** the existing volume is reused with its name, labels and content unchanged.

---

### User Story 3 - The host declaration is retired and refused (Priority: P1)

An operator who still has a host `volumes.toml` for the target's segment starts the target. The start is refused with a message that names the host file and says to move its entries into `[[volume]]` and delete it. An operator who runs `volumes --init` is refused by name.

**Why this priority**: Two sources of truth for one declaration would silently disagree. Refusing the old one, loudly and with the fix in the message, is what makes the cut safe.

**Independent Test**: Place a host `volumes.toml` for the segment and start: the start is refused naming the file and nothing is created. Run `volumes --init`: it is refused, naming the command.

**Acceptance Scenarios**:

1. **Given** a host `volumes.toml` for the target's segment and no `[[volume]]` entries, **When** the target starts, **Then** the start is refused, the message names the host file and says to move its entries into `[[volume]]` and delete the file.
2. **Given** both `[[volume]]` entries and a host `volumes.toml`, **When** the target starts, **Then** the start is refused naming the host file; the tracked entries are not used silently.
3. **Given** any state, **When** the operator runs `volumes --init`, **Then** the command is refused by name and no starter text is produced.
4. **Given** a refused start, **When** the refusal is reported, **Then** no target image is built and no container, network or volume remains (the ephemeral identity container, removed on exit, and the `--published` base-image pull are allowed).

---

### User Story 4 - Overlap between managers and volumes is a violation (Priority: P2)

An operator declares a toolchain manager that exports a directory on `PATH` and a volume whose path contains that directory. Validation reports the overlap before anything is built, because the mounted volume would hide the tools installed in the image.

**Why this priority**: The two tables now live in one file, so the conflict can be seen at validation time. Without the rule the failure shows up later as a tool that is installed yet missing at run time.

**Independent Test**: Declare a manager with `path = ["/opt/toolchain/mise/shims"]` and a volume with `path = "/opt/toolchain"`, then validate: the overlap is reported, naming both entries.

**Acceptance Scenarios**:

1. **Given** a manager `path` inside a volume's `path`, **When** the file is validated, **Then** the overlap is a violation naming the manager and the volume.
2. **Given** a manager `path` that contains a volume's `path`, **When** the file is validated, **Then** the overlap is a violation naming the manager and the volume.
3. **Given** a manager `path` and a volume `path` that share no ancestor relation, **When** the file is validated, **Then** no overlap is reported.
4. **Given** two entries (manager or volume, in any mix) that set the same variable, **When** the file is validated, **Then** the duplicate is a violation naming the variable and both entries.

---

### User Story 5 - A volume change does not rebuild the image (Priority: P2)

An operator changes only a `[[volume]]` entry and starts. The target image is reused.

**Why this priority**: Volumes do not enter the image. A rebuild on a volume edit would cost minutes for nothing.

**Independent Test**: Build the target image, edit only a `[[volume]]` entry, start again, and check the start line reports the image as reused with the same tag.

**Acceptance Scenarios**:

1. **Given** a built target image, **When** only `[[volume]]` entries change and the target starts, **Then** the image tag is unchanged and the image is reused.

---

### Edge Cases

- A host `volumes.toml` exists for the segment but the target file has no `[[volume]]` entry: refused the same way; the file is found, so the move is still owed.
- A host `volumes.toml` exists for a different segment (another target): ignored; only the target's own segment counts.
- The target file has violations and a host `volumes.toml` also exists for the segment: the target-file violations are reported first (one block, exit 2); the host-file refusal comes on the next start, once the file is valid. SC-004's single pass covers violations inside the target file only, because the host-file check needs the segment, which only the identity lookup after validation provides.
- A host `volumes.toml` exists for the segment when `volumes`, `reset-cache` or `stop` runs: ignored silently; only a start refuses it.
- A volume entry breaks any rule at once (bad name, duplicate name, protected path, nested path, duplicate path, reserved variable, `path_dirs` outside its own `path`): all violations are reported together, each naming its entry and key, and nothing is started.
- A volume's `path` equals a manager `path`: treated as inside, so it is an overlap violation.
- The target has no `.autonomous.toml`: the start is refused as for any target without the file, before any volume work.
- `volumes --target <repo>`, `reset-cache` and `stop --purge` against a target with no file: no declaration exists, so labelled volumes that remain are shown as leftovers and can still be cleared or purged.
- Declared volumes were renamed or removed from the file since the last start: the old labelled volumes appear as leftovers, as for a removed host declaration today.
- `--published` and local images follow the same path: the source of the declaration is the file in both.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The target file MUST accept `[[volume]]` entries with the keys `name`, `path`, `env` and `path_dirs`, as the host declaration has today.
- **FR-002**: Each entry MUST be validated with the rules the host declaration has today: name grammar and uniqueness, protected paths, no nested or duplicate paths, reserved variable names, and `path_dirs` inside the entry's own `path`.
- **FR-003**: One variable MUST be set by at most one entry across toolchain managers and volumes. A second setter is a violation naming the variable and both entries.
- **FR-004**: A manager `path` that is inside a volume's `path`, equals it, or contains it MUST be a violation naming both entries, because the mounted volume would hide tools installed in the image.
- **FR-005**: Validation MUST run on the host before any image, container, network or volume is created, MUST collect all violations, and MUST use the same refusal exit code and closing line as other target-file violations.
- **FR-006**: After validation, volume behaviour MUST be unchanged: labelled named volumes per target segment, ownership prepared before start, variables and `PATH` prefix applied to agent services only, `reset-cache --volume <name>`, `stop --purge`, and the declared-volumes group with space used on the Configuration page.
- **FR-007**: `scripts/autonomous volumes --target <repo>` MUST show declared volumes (which are present) and leftovers, with the declaration read from the target file.
- **FR-007a**: `volumes` and `reset-cache` MUST read only the `[[volume]]` table of the target file. They MUST validate the volume entries (FR-002) and refuse with the target-file refusal exit code on a volume violation. They MUST ignore every other table, so a violation elsewhere in the file does not block them. An absent file means no declaration. `stop` (including `--purge`) MUST NOT read the target file; it removes labelled volumes of the segment by label. This amends the spec 052 rule that these commands never read the file, for `volumes` and `reset-cache` only.
- **FR-008**: Changing `[[volume]]` entries MUST NOT change the target image tag.
- **FR-009**: A host `volumes.toml` found for the target's segment MUST refuse the start, whether or not the target file has `[[volume]]` entries. The message MUST name the host file and say to move its entries into `[[volume]]` and delete the host file. The refusal MUST exit 2 and end with the target-file closing line `nothing was started; fix .autonomous.toml and retry`.
- **FR-009a**: Only the start (`shell|console|release`) MUST look for a host `volumes.toml`. `volumes`, `reset-cache` and `stop` MUST NOT look for it and MUST print nothing about it.
- **FR-010**: The refusal in FR-009 MUST happen before any target image is built and before any container, network or volume is created that outlives the start. The ephemeral identity container (removed on exit) that derives the segment, and the base-image pull on `--published`, MAY precede it.
- **FR-011**: `volumes --init` and its starter text MUST be removed. Running `volumes --init` MUST be refused by name with exit 2.
- **FR-012**: A volume declared in the target file under a name and segment that already exist MUST reuse the existing volume and its content. Volume names and labels MUST be the same as the host declaration produced.
- **FR-013**: The host declaration's location guard (refusing a file inside the target repository) MUST be removed together with the host file, since the host file is no longer read as a declaration.
- **FR-014**: Volume behaviour inside the container MUST NOT change; only the source of the declaration changes.

### Key Entities

- **Volume entry**: One declared persistent location for a target: name, mount path, optional variables, optional `PATH` directories inside its own path. Lives in the target file.
- **Toolchain manager entry**: A declared tool installer with an installation `path` and exported variables. Interacts with volumes through the overlap and variable-uniqueness rules.
- **Host declaration (retired)**: The operator-private file that held volume entries before this change. Detected only to be refused.
- **Declared volume / leftover**: A labelled volume that the current file declares, versus one that exists for the segment but is no longer declared.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A second operator who checks out a target with `[[volume]]` entries gets the same volumes as the first with zero files copied between machines.
- **SC-002**: An operator who moves a populated volume's entry from the host file into the target file keeps 100% of the volume's content; no cache is rebuilt.
- **SC-003**: Every start with a host `volumes.toml` for the segment is refused, and 100% of those refusals name the host file and the move to make.
- **SC-004**: A file with several volume and manager violations at once reports every violation in one start, so an operator fixes them in one pass. (This covers violations inside the target file; the host-file refusal of FR-009 is a separate, later check.)
- **SC-005**: A start after a change that touches only `[[volume]]` entries reuses the target image in 100% of cases.
- **SC-006**: The overlap of a manager `path` with a volume `path` is reported before any build in 100% of cases, naming both entries.

## Assumptions

- The target file schema, its validation entry point and its refusal exit code come from the earlier target-file features (052, 053). This slice adds one table and two rules to them.
- The volume validation rules that exist today are the contract; the slice moves them, it does not redesign them.
- Volume names and labels are derived from the target segment and the entry name exactly as before, so no migration of existing volumes is needed.
- A retired surface is refused as other retired surfaces are: by name, with the replacement in the message, exit 2.
- `volumes`, `reset-cache` and `stop` do not require the target file. When none exists they see no declaration and treat labelled volumes as leftovers (see FR-007a for which of them read it).
- The file is read from the operator's checkout, never from a feature worktree, as for every other table of the file.
- Container-internal volume behaviour, the Configuration page group and the stored run data do not change; there is no store change.
- Run-setting defaults and private registries are separate slices of the same wave and out of scope here.
