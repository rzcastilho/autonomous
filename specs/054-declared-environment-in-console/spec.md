# Feature Specification: Declared environment in the console

**Feature Branch**: `054-declared-environment-in-console` (stacked on `053-target-image-build`)

**Created**: 2026-11-21

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/001-mvp/003-declared-environment-in-console.md, stack the branch over the current one" — an operator looking at the console sees which environment the running container was built from, so "is Go in this image, and from which file?" is answered without reading build output.

## Clarifications

### Session 2026-11-22

- Q: The wrapper refusals (no `.autonomous.toml` = exit 83, build failure = exit 84) stop on the host before any container starts, so no application term carries them. Should this slice still add reason-formatter clauses for them? → A: No. The wrapper message is the rendering; the former User Story 4 and its requirements are dropped and recorded in the Scope Boundary.
- Q: A manager's `env` table takes any literal string, and the 052 checks reject only credential-named keys, never credential-like values. Should the page mask secret-looking `env` values? → A: Yes, through the existing `CredentialMask` before rendering; variable names are always shown. `CredentialMask` replaces exact occurrences of the known orchestrator credential values (`CredentialMask.names/0` plus the publish tokens), not arbitrary secret-looking strings.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - The Configuration page shows what the container was built from (Priority: P1)

An operator starts the orchestrator against a target whose `.autonomous.toml` declares two system packages and one manager with `files = ["mise.toml"]`. They open the Configuration page. A "declared environment" group lists the target image tag printed at start, both system packages, the manager name with its declared file `mise.toml` (and its exported path and variables), and the number of setup steps. They can answer "is Go in this image, and from which file?" from the page alone.

**Why this priority**: This is the point of the feature. Today the answer exists only in build output that has scrolled away.

**Independent Test**: Start a target with two system packages and one `mise` manager with `files = ["mise.toml"]`. Open Configuration. Confirm the group lists both packages, the manager name, `mise.toml`, the setup step count and the image tag printed at start.

**Acceptance Scenarios**:

1. **Given** a target that declares two system packages and one manager with `files = ["mise.toml"]`, **When** the operator opens the Configuration page, **Then** the group lists both packages, the manager name and `mise.toml`, and the image tag printed at start.
2. **Given** a manager that declares `path` and `env`, **When** the operator opens the page, **Then** the manager row shows its exported path directories and its variables.
3. **Given** a target that declares no system packages and no manager, **When** the operator opens the page, **Then** the group still shows the image tag and the setup step count, and says that no packages and no managers are declared.
4. **Given** a target that declares setup commands, **When** the operator opens the page, **Then** the group shows how many there are. It does not show the commands.

---

### User Story 2 - A start outside the wrapper degrades, never breaks (Priority: P1)

The orchestrator is sometimes started without the wrapper (a development shell, a release run by hand, an older wrapper). No declared environment reaches the container, or what reaches it is damaged. The console must still load.

**Why this priority**: The Configuration page is the operator's control surface. A missing or bad value in an optional group must never take the whole console down.

**Independent Test**: Start the application with the delivered data unset, then with it set to text that is not valid. Open the console and the Configuration page each time. Confirm both load and the group is marked unavailable.

**Acceptance Scenarios**:

1. **Given** the delivered data is absent, **When** the operator opens the Configuration page, **Then** the page loads and the group says the declared environment is unavailable.
2. **Given** the delivered data is malformed (not valid structured data, or missing a required part), **When** the operator opens the page, **Then** the page loads and the group says it is unavailable.
3. **Given** the delivered data is absent or malformed, **When** the operator opens any other console page, **Then** that page loads as before.
4. **Given** the delivered data carries a version this console does not know, **When** the operator opens the page, **Then** the group says it is unavailable and the page loads.

---

### User Story 3 - The page keeps showing the configuration the container started with (Priority: P2)

An operator edits `.autonomous.toml` on the host while the container runs. The file on disk and the container no longer agree. The page keeps showing the configuration the container started with. A change takes effect at the next start. `continue_run/1` and `resume/2` inside the running container use the container's configuration, not the edited file.

**Why this priority**: The page must tell the truth about the running container, not about the file. Showing the edited file would mislead an operator who has not restarted.

**Independent Test**: Start a container, note the group. Edit the file on the host (add a package). Reload the page. Confirm the group is unchanged. Restart and confirm the new package appears.

**Acceptance Scenarios**:

1. **Given** a running container, **When** the operator edits the file and reloads the page, **Then** the group shows the configuration the container started with.
2. **Given** a running container, **When** `continue_run/1` or `resume/2` runs, **Then** it uses the container's configuration and does not read the edited file.
3. **Given** the operator restarts the container after the edit, **When** they open the page, **Then** the group shows the new configuration.

---

### Edge Cases

- **Many packages or managers**: the group lists all of them. The page does not truncate silently. Long lists wrap within the existing layout.
- **Manager with no `files`, no `path` and no `env`**: the row shows the name and says nothing else is declared. It does not show empty labels.
- **Duplicate manager names or files**: shown as delivered. The page does not deduplicate or reorder.
- **Very long values** (a long path, a long variable value): shown in full inside the existing wrapping rules. No new layout literal is added for them.
- **Variable values that look like secrets**: the target file refuses credential-named keys but does not inspect `env` values. The delivered data carries what the file declares; the page passes each `env` value through the existing credential masker before rendering, and always shows the variable name. The masker hides exact occurrences of the orchestrator's own known credential values; any other secret-looking value is shown as delivered.
- **Image tag unknown to the container** (data present but the tag part missing): the whole group is unavailable. A group with a hole is not shown.
- **Start with no `.autonomous.toml` effect** (an older release): same as absent data. The group is unavailable.
- **Console reloaded many times**: the group is read once from the container's configuration. Nothing re-reads the file.
- **Setup count of zero**: shown as `0`, not hidden.
- **Unknown extra parts in data of a known version**: ignored. The group shows what it knows.

## Requirements *(mandatory)*

### Functional Requirements

**Delivery**

- **FR-001**: At every `shell`, `console` and `release` start, after the target file validates, the wrapper MUST deliver the resolved configuration to the container as structured data, the same way the applied volume declaration already travels. The Elixir application MUST read it without gaining a TOML parser or reading `.autonomous.toml`.
- **FR-002**: The delivered data MUST carry a version, the target image tag, the declared system packages, each manager (name, declared files, exported path directories, exported variables) and the number of setup steps.
- **FR-003**: The delivered data MUST NOT carry the text of setup, install or run commands. It carries only the setup step count.
- **FR-004**: The tag in the delivered data MUST be the tag printed at start for that same start.
- **FR-005**: The delivered data MUST be fixed for the life of the container. A change to the file MUST take effect at the next start. `continue_run/1` and `resume/2` inside a running container MUST use the container's configuration.
- **FR-006**: A start that does not run the wrapper's target-file step (a start outside the wrapper) MUST NOT fail because the data is missing.
- **FR-007**: The delivery MUST NOT change the session environment of any phase. It adds no variable to a session's launch env and passes no part of the data to a session.

**Reading and view rows**

- **FR-008**: A pure module MUST turn the delivered data into view rows, following the existing pattern of the applied-volumes decoder and its view module. It MUST return one of: unavailable (with a reason), or the rows.
- **FR-009**: Decoding MUST treat each of these as unavailable, never as a crash: absent or empty data, text that is not valid structured data, an unknown version, and a missing or wrongly typed required part.
- **FR-010**: Decoding MUST ignore unknown extra parts in data of a known version.
- **FR-011**: View rows MUST keep the order delivered for packages and for managers. View rows MUST pass every manager `env` value through the existing credential masker (`CredentialMask.mask/2` with `CredentialMask.pairs/0`) before it reaches markup, so an exact known orchestrator credential value never renders. Variable names MUST be shown unmasked. No new masking rule is added.

**Configuration page**

- **FR-012**: The Configuration page MUST show a "declared environment" group with the target image tag, the system packages, the managers with their files, path directories and variables, and the setup step count.
- **FR-013**: When the data is unavailable, the group MUST say so in plain words, MUST NOT show partial rows, and the page and the rest of the console MUST still load.
- **FR-014**: A target that declares nothing beyond `version = 1` MUST show the tag, a "no packages" note, a "no managers" note and a setup count of `0`.
- **FR-015**: The group MUST be read-only. No setting becomes editable from the console, and run-setting sources are not shown here.
- **FR-016**: The group MUST NOT change any other Configuration group, and a console without a declared environment MUST keep every other page byte-identical to today.

**Markup and design**

- **FR-017**: The new markup MUST follow the design constitution: no new color, radius, font-size or spacing literal, and no raw `inspect/1`. The design contract guard MUST pass without a new exception.

**Compatibility**

- **FR-018**: The run record and the store MUST NOT change.
- **FR-019**: `build`, `stop`, `port`, `viewer`, `remote`, `rpc`, `reset-cache`, `volumes` and `test` MUST NOT deliver this data, because they do not start a container from a target file.

### Key Entities

- **Declared environment**: The resolved configuration the container was started with. It has a version, an image tag, a list of system packages, a list of managers and a setup step count.
- **Manager entry**: One declared toolchain manager. It has a name, the files it was declared with, the path directories it exports and the variables it exports.
- **Delivered data**: The structured form of the declared environment inside the container. Fixed at start. Absent when the start did not go through the wrapper.
- **Environment view state**: What the page renders: unavailable with a reason, or a set of rows for the tag, packages, managers and setup count.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: For a target that declares two packages and one manager with `files = ["mise.toml"]`, 100% of those items and the tag printed at start appear in the group on the Configuration page.
- **SC-002**: An operator answers "is tool X in this image, and from which file?" from the Configuration page alone, with zero need to open build output.
- **SC-003**: With the delivered data absent, malformed, or of an unknown version, the console and the Configuration page load in 100% of cases and the group shows as unavailable.
- **SC-004**: After the file is edited on a running container, 100% of page loads still show the configuration the container started with.
- **SC-005**: The design contract guard passes with no new exception, and no other console page changes.
- **SC-006**: No session launch env differs from today's, in 100% of phases.
- **SC-007**: The store and the run record are unchanged. No schema version moves.

## Assumptions

- **Prerequisite**: The target file (spec 052) and the target image build (spec 053) are in place. The tag is already computed and printed at start.
- The structured data format is JSON, as for the applied volume declaration. The exact variable name and layout are a planning choice. Version `1` is the first.
- The wrapper already parses and validates the file on the host. This slice reuses that result and does not parse the file a second time.
- Variable names that a manager exports are shown as declared; their values are masked by the existing `CredentialMask`, so this slice adds no masking rule of its own.
- The page shows setup steps as a count only, because commands may be long and are visible in the file.
- The "agent root" row, the volumes group and the run-setting sources are handled by other slices. This slice neither removes nor changes them.
- The console is a single-operator surface. No per-user view differs.

## Scope Boundary

No setting becomes editable from the console, and run-setting sources are not shown here. The start refusals (no target file, exit 83; build failure, exit 84) get no `Report.format_reason/1` clause: they stop on the host before any container starts, no application term carries them, and the wrapper's own message is their rendering. Volumes, registries, capabilities and the removal of the "agent root" row belong to later slices.
