# Feature Specification: Capabilities in the target image

**Feature Branch**: `055-capabilities-in-target-image`

**Created**: 2026-11-23

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/002-minimal-base/001-capabilities-in-target-image.md" — a target that needs browsers, a virtual display, an Android emulator or a container engine says so in `.autonomous.toml`, and only that target pays for it.

## Clarifications

### Session 2026-11-23

- Q: When a target declares `docker = true` but the engine sidecar image (`autonomous-engine:local`) is not built yet on a local (non-published) setup, what does the start do? → A: The start builds `autonomous-engine:local` from the engine stage when it is missing, then reuses it; a build failure uses the existing build-failure exit (84). Published starts keep pulling the published engine image.
- Q: What does `android = true` do on a published base, and on a host where `/dev/kvm` is not usable? → A: Allowed on published bases (the recipe installs Android in the target layer). When `/dev/kvm` is not usable: warn, give no device access, and continue, as the `--android` flag does today.
- Q: On a base built with a capability flag (e.g. `build --web`) and a file that leaves that capability off, what do the "holds no browser / no recipe variables" claims mean? → A: They apply only to what the target layers add; absence is tested on a base built without capability flags; content baked into a flagged base stays (FR-024).
- Q: Which strings count as an exact version for `web.playwright`? → A: `MAJOR.MINOR.PATCH`, digits only (`^\d+\.\d+\.\d+$`); prerelease suffixes are refused.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A target declares browsers for end-to-end tests (Priority: P1)

An operator adds `web = { playwright = "1.49.1" }` under `[image.capabilities]` in a target's `.autonomous.toml`. At the next start the target image contains the three browsers of that version. A session in that target launches all three. A target that does not declare `web` gets no browsers.

**Why this priority**: The browser stack is the heaviest capability and the one a published image cannot serve today, because the version is a build flag. It proves the whole mechanism: schema, recipe, layer order and hash.

**Independent Test**: Declare `web = { playwright = "1.49.1" }`, start, and from a session launch the three browsers. Remove the declaration, start again, and confirm no browser is present.

**Acceptance Scenarios**:

1. **Given** a file that declares `web = { playwright = "1.49.1" }`, **When** a session launches the three browsers, **Then** each launches at that version.
2. **Given** a base built without capability flags and a file that declares `web = false` or omits `web`, **When** the image is built, **Then** it holds no browser and none of the variables that belong to the web recipe.
3. **Given** a file that declares `web` with a version that is not an exact `MAJOR.MINOR.PATCH` version (a range, an empty string, a tag, a prerelease suffix), **When** the operator starts, **Then** the start is refused and the violation names `image.capabilities.web.playwright`.
4. **Given** a file that declares `web` with a key other than `playwright`, **When** the operator starts, **Then** the start is refused and the violation names the key.

---

### User Story 2 - `docker = true` brings up the engine sidecar without a flag (Priority: P1)

An operator declares `docker = true`. A plain `shell`, `console` or `release` start adds the container client to the image and brings up the rootless engine sidecar. A session starts a container. With `docker = false`, or with the key absent, no sidecar exists and the start prints nothing about an engine.

**Why this priority**: The sidecar today follows a start flag that cannot be given to a published image's target and that every operator must remember. Tying it to the file makes it a property of the target.

**Independent Test**: Declare `docker = true`, start with no flag, and from a session run a container. Set `docker = false`, restart, and confirm there is no sidecar.

**Acceptance Scenarios**:

1. **Given** a file with `docker = true`, **When** the operator starts with no flag, **Then** the image holds the container client, the sidecar is up and ready, and a session starts a container.
2. **Given** a file with `docker = false`, **When** the operator starts, **Then** no sidecar is created.
3. **Given** `docker = true` and a sidecar that cannot start or is not ready in time, **When** the operator starts, **Then** the start is refused with the same exit codes and the same cleanup the `--docker` start flag has today.
4. **Given** `docker = true`, **When** the operator also passes the existing `--docker` flag, **Then** the start behaves as it does today for that flag and does not bring up a second sidecar.

---

### User Story 3 - `--viewer` requires `desktop = true` (Priority: P1)

An operator passes `--viewer` for a target whose file does not declare `desktop = true`. The start is refused before anything is created, and the message names the missing declaration. With `desktop = true`, the virtual display is in the image and `--viewer` works.

**Why this priority**: Without this refusal a viewer request on an image with no display fails late and obscurely, after containers exist.

**Independent Test**: Start with `--viewer` for a target without `desktop = true` and confirm the refusal and that no container, network or volume exists. Declare `desktop = true`, start with `--viewer`, and confirm the viewer connects.

**Acceptance Scenarios**:

1. **Given** a file without `desktop = true`, **When** the operator starts with `--viewer`, **Then** the start is refused before any container, network, volume or image build, and the message names `image.capabilities.desktop`.
2. **Given** a file with `desktop = true`, **When** the operator starts with `--viewer`, **Then** the display stack is in the image and the viewer works.
3. **Given** a file with `desktop = true`, **When** the operator starts without `--viewer`, **Then** the image holds the display stack and no viewer is opened.

---

### User Story 4 - `android = true` adds the device access the emulator needs (Priority: P2)

An operator declares `android = true`. The image holds the Android SDK, the emulator and one system image, and the start gives the agent container the device access the emulator needs. Without the declaration, the container gets no such access.

**Why this priority**: Android is the least common capability, but it is the one that changes what the container is allowed to touch at start, so that change must follow the file and not a flag.

**Independent Test**: Declare `android = true`, start, and confirm the emulator can use hardware acceleration from a session. Set it to `false`, restart, and confirm the container has no such device access.

**Acceptance Scenarios**:

1. **Given** `android = true`, **When** the operator starts, **Then** the image holds the SDK, the emulator and one system image, and the container has the device access the emulator needs.
2. **Given** `android = false` or the key absent, **When** the operator starts, **Then** the container has no added device access.

---

### User Story 5 - A recipe change rebuilds the image (Priority: P2)

An operator upgrades the orchestrator. The upgrade changes the content of a capability recipe that a target uses. The next start rebuilds that target's image. A target that uses no changed recipe reuses its image.

**Why this priority**: Recipes are owned by the orchestrator. If an upgrade could change what a capability installs without changing the image identity, a target would silently run an image that no longer matches what its file asks for.

**Independent Test**: Build a target image with one capability. Change the recipe content. Start again and confirm a rebuild. Change the recipe of a capability the target does not use and confirm the image is reused.

**Acceptance Scenarios**:

1. **Given** a built image that uses the `web` recipe, **When** the recipe content changes, **Then** the next start builds a new image and the start line says capabilities changed.
2. **Given** a built image that does not use the `android` recipe, **When** the `android` recipe content changes, **Then** the next start reuses the image.
3. **Given** the same file and the same recipes, **When** the operator starts twice, **Then** the second start reuses the image.

---

### User Story 6 - The Configuration page lists the declared capabilities (Priority: P3)

An operator opens the Configuration page. The declared-environment group lists which capabilities are on, the Playwright version when `web` is on, and says plainly when none is declared.

**Why this priority**: It answers "does this container have browsers, and which version?" without reading the file or the build output. It is read-only and adds no behavior.

**Independent Test**: Start with `web` and `docker` on, open Configuration, and confirm both rows with the Playwright version. Start with none and confirm the "no capabilities" note.

**Acceptance Scenarios**:

1. **Given** a target that declares `web = { playwright = "1.49.1" }` and `docker = true`, **When** the operator opens the page, **Then** the group lists `web` with `1.49.1` and `docker`, and does not list `desktop` or `android` as on.
2. **Given** a target that declares no capability, **When** the operator opens the page, **Then** the group says no capabilities are declared.
3. **Given** delivered data from a start that predates this feature (no capabilities part), **When** the operator opens the page, **Then** the rest of the group renders as today and the capabilities part says nothing is declared.

---

### Edge Cases

- **A file with only `version = 1`**: every capability is off and the target image is the base unchanged. No capability layer exists.
- **`[image.capabilities]` empty or absent**: same as every capability off.
- **A capability set to a wrong type** (`docker = "yes"`, `desktop = 1`, `web = true`): violation naming the key. `web = true` is refused because `web` has no default recipe parameters: a version is required.
- **An unknown capability name** (`gpu = true`): violation naming the key, reported with all other violations in one start.
- **A key that tries to change a recipe** (an extra package list, a custom install command, a browser list, an Android system image): violation. The file cannot alter a recipe.
- **A capability recipe fails to build** (a Playwright version that does not exist): the start is refused with the existing build-failure exit and names the capability as the failing step.
- **Capabilities together with packages, managers and setup steps**: capability layers come first. A change to `apt`, a manager file or a setup step does not reinstall capabilities.
- **Hash stability**: a change to `[run]`, `[[volume]]` or `[[registry]]` does not change the image identity, with or without capabilities.
- **`--viewer` on a start that is refused for another reason**: the refusal that comes first in start order is the one reported. No partial state is left by either.
- **`--viewer` with a published image**: the check reads the file, not the base image. Even when a published base still carries a display (until the minimal published base slice), `--viewer` without `desktop = true` is refused.
- **Existing build flags still given** (`--web`, `--desktop`, `--android`, `--docker`): they keep working as today and are not reconciled with the file in this slice; retiring them is a later slice.
- **Two declared capabilities that set the same variable**: each recipe owns its variables, so no overlap exists by construction. A manager or volume that sets a variable a recipe owns is a violation under the existing reserved-variable rule.
- **`android = true` on a host without a usable `/dev/kvm`**: the start warns, gives no device access, and continues; the emulator runs without hardware acceleration or not at all, which is the operator's to fix.
- **`android = true` on a published base**: accepted; the Android content comes from the target layer, not the base.
- **Sidecar cleanup on refusal**: a refused sidecar start under `docker = true` removes what it created, as the flag does.

## Requirements *(mandatory)*

### Functional Requirements

**Schema**

- **FR-001**: The target file MUST accept an `[image.capabilities]` table with the keys `web`, `desktop`, `android` and `docker`, each optional, and no other key.
- **FR-002**: `web` MUST be `false` or a table with exactly one key, `playwright`, whose value is an exact version string: `MAJOR.MINOR.PATCH`, digits only (`^\d+\.\d+\.\d+$`, e.g. `1.49.1`); a range, tag, empty string or prerelease suffix (`1.50.0-beta-1`) is not exact. `desktop`, `android` and `docker` MUST be booleans.
- **FR-003**: Every capability MUST default to off. A file with no `[image.capabilities]` table MUST be valid and MUST produce the same image and the same start as today's target image build.
- **FR-004**: An unknown capability name, a wrong type, a `web` table with an unknown or missing key, and a `playwright` value that is not an exact version MUST each be a violation naming its key. The start MUST report all violations in one run, exit with the validation exit code (2) and the closing line of the existing target-file refusal, before any image, container, network or volume is created.

**Recipes**

- **FR-005**: Each capability MUST be a recipe owned by the orchestrator and versioned with it. A recipe MUST install what the corresponding build flag installs today and MUST set the variables that belong to it.
- **FR-006**: A recipe MUST take only the parameters the schema allows. `web` takes the Playwright version; `desktop`, `android` and `docker` take none. The file MUST NOT be able to add, remove or change anything a recipe installs, including the browser set and the Android system image.
- **FR-007**: The variables a recipe sets MUST be present in the target image only when its capability is on. The `web` recipe MUST set the browser location and download-skip variables and the module path it needs; the `android` recipe MUST set the SDK location.
- **FR-007a**: Every statement that a capability is absent from an image (FR-007, US1–US4, SC-001, SC-002, SC-006) MUST be read as "no target layer adds it". Content baked into a base built with a capability flag MUST stay in place, and an undeclared capability on such a base MUST NOT cause a refusal or a warning. Absence MUST be tested on a base built without capability flags.
- **FR-008**: A manager or volume `env` entry that names a variable a recipe in use sets MUST be a violation under the existing one-setter rule.

**Image layers and identity**

- **FR-009**: Capability layers MUST come first in the target image, before system packages, managers and setup steps. Within capabilities the order MUST be fixed.
- **FR-010**: The image hash MUST include the content of every recipe in use and the declared parameters of each. The content of a recipe that is not in use MUST NOT change the hash.
- **FR-011**: When a recipe's content changes with an orchestrator upgrade, the next start of a target that uses it MUST build a new image. The start line MUST name capabilities among what changed.
- **FR-012**: A failed capability build MUST refuse the start with the existing build-failure exit, naming the capability as the failing step and showing the end of the build output. Nothing is started and no image is removed.
- **FR-013**: The identity of an image MUST NOT change when only `[run]`, `[[volume]]` or `[[registry]]` change.

**Start behavior**

- **FR-014**: With `docker = true`, the image MUST hold the container client, and every `shell`, `console` and `release` start MUST bring up the rootless engine sidecar with the same readiness wait, the same refusals (exit codes for sidecar not started and not ready), the same cleanup of what the start created, and the same advertisement to the application that the `--docker` start flag has today.
- **FR-014a**: With `docker = true` on a local (non-published) start, a missing `autonomous-engine:local` image MUST be built by the start from the engine stage (under the per-segment build lock) and reused by later starts, instead of the exit-5 "run build --docker" refusal. A failure of that build MUST refuse the start with the existing build-failure exit (84), naming the engine image as the failing step. A published start MUST keep pulling the published engine image as today. Building the engine image MUST NOT change the base image.
- **FR-015**: With `docker = false` or the key absent, no sidecar MUST be created by the start.
- **FR-016**: Passing `--docker` while the file declares `docker = true` MUST NOT bring up a second sidecar or change the outcome. Passing `--docker` while the file does not declare `docker = true` MUST behave as today.
- **FR-017**: With `android = true`, the image MUST hold the SDK, the emulator and one system image, and the start MUST give the agent container the device access the emulator needs. With it off, that access MUST NOT be given. `android = true` MUST be accepted on a published base (no exit 79; that refusal stays only for the `--android` flag). When the host's `/dev/kvm` is not usable, the start MUST print the same warning the `--android` flag prints today, give no device access, and continue.
- **FR-018**: `--viewer` MUST be refused when the target file does not declare `desktop = true`. The refusal MUST name `image.capabilities.desktop`, MUST happen in start order after the target file validates and before any image build, container, network or volume is created, and MUST leave no state behind.
- **FR-019**: With `desktop = true`, the image MUST hold the virtual display stack and `--viewer` MUST work as it does today with the corresponding build flag.
- **FR-020**: Capability declarations MUST be read from the operator checkout's `.autonomous.toml` only, as every other key of the file is.

**Console**

- **FR-021**: The Configuration page's declared-environment group MUST list the declared capabilities that are on, with the Playwright version for `web`, and MUST say plainly when none is on.
- **FR-022**: The delivered declared-environment data MUST carry the capabilities, and the decoder MUST treat data that lacks that part (a start from an earlier release) as no capabilities declared, never as unavailable. Data of a known version MUST keep ignoring unknown extra parts.
- **FR-023**: The new group content MUST NOT change any other Configuration group and MUST follow the design constitution: no new color, radius, font-size or spacing literal.

**Compatibility and scope**

- **FR-024**: The existing build flags (`--web`, `--desktop`, `--android`, `--docker` and the arguments that carry the Playwright version) and the capability content baked into the base image MUST be left in place. This slice adds the file-driven path beside them and retires nothing.
- **FR-025**: No store change MUST be made, and the Elixir application MUST NOT gain a TOML dependency or read `.autonomous.toml`.
- **FR-026**: `build`, `stop`, `port`, `viewer`, `remote`, `rpc`, `reset-cache`, `volumes` and `test` MUST NOT read or act on the capability declarations, as they do not read the target file today. The `viewer` command keeps its own behavior; the `--viewer` start option is the one this slice checks.
- **FR-027**: A session MUST NOT see any new variable because of this slice, other than those the recipes in use set in the image.

### Key Entities

- **Capability**: A named, optional addition to a target image: `web`, `desktop`, `android` or `docker`. Off by default. Declared in the file, one value each.
- **Capability recipe**: The orchestrator-owned definition of what one capability installs and which variables it sets. Versioned with the orchestrator. Takes only the parameters the schema allows. Its content is part of the image hash while in use.
- **Capability declaration**: The value of one key under `[image.capabilities]`. A boolean, or for `web` a table with one exact Playwright version.
- **Capability layer**: The image layer a recipe produces. Capability layers precede every other target layer.
- **Declared capabilities (delivered)**: The part of the declared-environment data that lists which capabilities are on and the Playwright version. Fixed at start.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: For a file that declares `web = { playwright = "1.49.1" }`, a session launches 3 of 3 browsers at that version; for a file that does not declare `web`, on a base built without capability flags, 0 browsers are present.
- **SC-002**: For `docker = true`, a start with no flag yields a ready sidecar and a session starts a container in 100% of starts that reach readiness; for `docker = false`, 0 sidecars exist.
- **SC-003**: A `--viewer` start for a target without `desktop = true` is refused in 100% of cases with 0 containers, 0 networks, 0 volumes and 0 image builds created.
- **SC-004**: A file with every capability off, or with no capabilities table, yields an image identity equal to the identity it had before this feature.
- **SC-005**: After a recipe content change, 100% of targets that use that recipe rebuild at their next start, and 0% of targets that do not use it rebuild.
- **SC-006**: A target that declares no capability gets no capability content from its target layers, so its image is no larger than the base plus its own packages, managers and setup steps.
- **SC-007**: A file with several capability violations reports all of them in one start, each naming its key.

## Assumptions

- The target file validator, the target image build, the per-segment lock, the build-failure exit and the declared-environment delivery from features 052–054 are in place and are extended, not replaced.
- No operator-supplied override of the Android system image or the browser set exists in version 1, as the source recommends: the recipes take only the parameters the schema lists. A later version may add one.
- The Playwright version a target declares is the version its own tests use. The orchestrator does not read the target's tests to check it; a mismatch is the operator's to fix.
- The recipes reuse what the existing build flags install, so a target that today builds with `--web --desktop --android --docker` obtains the same content from the file. Where that content depends on the base image's own stage, the recipe installs it in the target layer.
- `--docker` and the file's `docker = true` converge on one sidecar. Which one wins when both are present is not observable: the outcome is the same.
- The base image still carries capability content in this slice (FR-024). A target that declares a capability on such a base may find it already present; the recipe still runs and the image identity still reflects the declaration.
- The `docker` capability's client version is the one the existing flag installs.
- `desktop = true` is required only for the `--viewer` start option, not for the `viewer` command on an already running container.
