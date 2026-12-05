# Feature Specification: Retire build flags

**Feature Branch**: `064-retire-build-flags`

**Created**: 2026-11-27

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/005-removals/002-retire-build-flags.md" — there is one way to say what a target needs, the target's `.autonomous.toml`. The command line stops offering a second, per-operator way that silently differs between machines: `--web`, `--desktop`, `--android`, `--apt` and `--docker`, and the Playwright version taken from the operator's shell, are removed.

## Clarifications

### Session 2026-11-27

- Q: Where should the single source of truth for capability pins live once the base recipe's capability blocks and their ARG defaults are removed? → A: The recipe pins in `scripts/capabilities/` (through the `scripts/capabilities.py` registry) are the source of truth; the pin-parity guards check the CI fixture against the recipes, and the Dockerfile keeps no capability ARG.
- Q: Should `DOCKER_VERSION` stay in the Dockerfile only as the engine sidecar stage's base-image pin, with a guard requiring it to equal the docker recipe's client pin? → A: Yes; `DOCKER_VERSION` stays as the engine-stage pin only, a guard asserts it equals `scripts/capabilities/docker.sh`'s client pin, and every other capability ARG is removed.
- Q: Once `--docker` is gone, should plain `build` always build the engine sidecar image, or should it be built only on demand at a start whose file declares `docker = true`? → A: On demand only; `build` builds dev (and release with `--release`), the engine image is built at start when the file declares `docker = true` (feature 055), and every message that said `build --docker` is reworded.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A removed flag is refused and names its place in the file (Priority: P1)

An operator who still types `scripts/autonomous build --web`, `build --apt "libpq-dev"`, `release --docker` or `console --docker` gets a refusal, not a silent ignore and not a changed shared image. The message names the key in the target file that replaces the flag: `image.capabilities.web`, `.desktop`, `.android`, `.docker`, `image.apt`. Nothing is built or started. The shell variable that used to choose the Playwright version is refused the same way, naming `image.capabilities.web.playwright`.

**Why this priority**: This is the rule for every retired setting in the project: a value the system will not act on must not be accepted. Without the refusal, an operator would believe the flag still shapes their environment while the image comes from the file alone.

**Independent Test**: Invoke each removed flag on every command that accepted it, with and without `--published`. Check that each exits with a refusal naming its file key and that no image, container, volume or network was created.

**Acceptance Scenarios**:

1. **Given** the command `build --web`, **When** it is invoked, **Then** it is refused, nothing is built, and the message names `image.capabilities.web`.
2. **Given** the command `release --docker`, **When** it is invoked, **Then** it is refused, nothing is started, and the message names `image.capabilities.docker`.
3. **Given** `build --desktop`, `build --android` or `build --apt "<pkg>"`, **When** invoked, **Then** each is refused naming `image.capabilities.desktop`, `image.capabilities.android` and `image.apt` respectively.
4. **Given** `shell --docker` or `console --docker`, **When** invoked, **Then** each is refused naming `image.capabilities.docker`.
5. **Given** `release --published <ref> --android`, `--apt` or `--docker`, **When** invoked, **Then** each is refused with the same file-key message as without `--published`, not with the old build-time-option refusal.
6. **Given** a non-empty Playwright version variable in the operator's shell, **When** `build` runs, **Then** it is refused naming `image.capabilities.web.playwright`.
7. **Given** two flags supplied together that are both removed, **When** invoked, **Then** the refusal names the replacement of each one, not only the first.

---

### User Story 2 - The base image carries no optional capability (Priority: P1)

The locally built base image contains exactly what the minimal published base contains: no browser, no display stack, no container client, no Android SDK, and none of the browser or Android environment variables. A capability's variables and files appear only in a target image whose file asks for it. The optional capability and extra-package blocks of the image recipe's base stage, the variables it set unconditionally for capabilities that were off, the record of extra packages inside the image and the smoke check that read that record are removed. The committed default package list stays.

**Why this priority**: The flags were the second way to put content into the shared image. Retiring the flags without removing what they fed would leave dead blocks that look like a supported path.

**Independent Test**: Build the local base. Inspect it: no browser, no display stack, no container client, no Android SDK, and no browser or Android variable in its environment. Check that the default package list is installed and still recorded as before, and that no extra-package record exists in the image.

**Acceptance Scenarios**:

1. **Given** the local base built with `scripts/autonomous build`, **When** it is inspected, **Then** it has no browser, no display stack, no container client and no Android SDK.
2. **Given** that base, **When** its environment is read, **Then** it sets no browser variable and no Android variable.
3. **Given** that base, **When** its package records are read, **Then** the default package list record is present and no extra-package record exists.
4. **Given** the image recipe, **When** it is read, **Then** the base stage has no optional capability block, no extra-package block and no unconditional capability variable.
5. **Given** `build --release`, **When** it runs, **Then** it builds the local dev and release images (not the engine image), and takes no option that changes their content.

---

### User Story 3 - A capability comes from the file alone, and the sidecar follows it (Priority: P1)

A target that declares `docker = true` starts on the minimal base and gets its target image with the container client; the engine sidecar comes up. A target that does not declare it gets no client and no sidecar, whatever the operator typed before. Every start decides the engine sidecar from the file alone. The same holds for web, desktop and Android: the capability exists in the target image if and only if the file declares it.

**Why this priority**: This is the acceptance of the whole slice. If a capability reached sessions in any other way, the flags would not truly be retired.

**Independent Test**: Start a fixture target with `docker = true` on the local base and check its target image has the client and the sidecar is ready. Start one without it and check there is neither.

**Acceptance Scenarios**:

1. **Given** a target with `docker = true` and the local base, **When** it starts, **Then** its target image has the container client and the engine sidecar comes up.
2. **Given** a target without `docker`, **When** it starts, **Then** its image has no container client and no sidecar is started.
3. **Given** a target with `web`, `desktop` or `android` declared, **When** it starts, **Then** the capability is present with its own variables, set by its recipe in the target image, not by the base.
4. **Given** two targets on one machine with different declarations, **When** both start, **Then** each gets exactly its own capabilities and neither depends on how the base was built.

---

### User Story 4 - Operator documentation names the file as the only place (Priority: P1)

The container guide (system packages, volumes, published images, testing capabilities, Android), the runbook, the enforcement guide, the project instructions file and the example environment file describe `.autonomous.toml` as the only place where a target's needs are stated. The removed flags and the Playwright shell variable appear only in notes that mark them as retired surfaces and point to the file key.

**Why this priority**: An operator reads the guides before the code. A guide that still shows `build --web` as a working command contradicts the refusal.

**Independent Test**: Search the operator documentation, the project instructions and the example environment file for each removed flag and for the Playwright variable. Check every hit sits in a retired-surface note.

**Acceptance Scenarios**:

1. **Given** the operator documentation, **When** it is searched for `--web`, `--desktop`, `--android`, `--apt`, `--docker` and the Playwright shell variable, **Then** each appears only in a retired-surface note that names its replacement key.
2. **Given** the example environment file, **When** it is read, **Then** it offers no variable that chooses capabilities or the Playwright version.
3. **Given** the container guide's sections on system packages, volumes, published images, testing capabilities and Android, **When** read, **Then** each explains how to get the thing through the target file.
4. **Given** the exit-code tables of the guides and the wrapper's usage text, **When** read, **Then** they list no refusal for build-only flags meeting a published image and no flag that was removed.

---

### User Story 5 - Smoke checks exercise a capability through a fixture file (Priority: P2)

Every smoke check that used a flag to get a capability now gets the same capability through a fixture target file, and checks the same thing it checked before. No smoke check or guard depends on a removed flag, except one that proves the refusal.

**Why this priority**: The checks are how the team knows the capabilities still work after the flag surface disappears. Dropping them would hide a regression.

**Independent Test**: Run each affected smoke subcommand and confirm it builds its capability from a fixture file and passes; search the checks for removed flags and find only refusal checks.

**Acceptance Scenarios**:

1. **Given** a smoke check that built an image with `--web` or `--desktop`, **When** it runs, **Then** it declares the capability in a fixture target file and asserts what it asserted before.
2. **Given** the Android and engine checks, **When** they run, **Then** they declare `android` or `docker` in a fixture file.
3. **Given** the default test suite and the image runtime checks, **When** they run, **Then** none starts a build or start with a removed flag except to assert its refusal.

---

### Edge Cases

- A flag is supplied with `=` form (`--apt=pkg`) or repeated (`--apt a --apt b`): the first occurrence refuses, as the plain form does; the refusal does not depend on the value.
- A removed flag is supplied to a command that never took it (for example `stop --web`): the command's existing unknown-option error applies; the new refusal is only for the places that accepted the flag.
- A removed flag is combined with an invalid option: the retired-flag refusal and the usage error are both exit 2; the message names the retired flag when it is the first problem found.
- An operator runs a local base built before this change that still has a browser or client: this slice does not inspect or repair it. The next build produces the minimal base, and a target image built on it follows the file.
- An operator had a local image built with `--apt`: the extra packages are gone after the next build; the refusal of `--apt` already told them to put the packages in `image.apt`.
- The Playwright variable is set in the shell for another tool and no `build` runs: nothing is refused; only `build` reads the shell for it today, so only `build` refuses it.
- A target declares `docker = true` and the operator starts with an old `--docker` habit: the flag is refused; without the flag the declaration alone starts the sidecar.
- An existing record, log or earlier spec mentions a removed flag: nothing is rewritten; history keeps its words, and only the current operator documentation changes.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The flags `--web`, `--desktop`, `--android`, `--apt` and `--docker` MUST be removed from every command that accepted them (`build`, `shell`, `console`, `release`, including `release --published`).
- **FR-002**: Wherever a removed flag can still be supplied, it MUST be refused with exit code 2 and a message that names its replacement: `image.capabilities.web`, `image.capabilities.desktop`, `image.capabilities.android`, `image.capabilities.docker` and `image.apt` respectively. The refusal MUST be raised before any docker call and MUST create nothing: no image, container, volume or network.
- **FR-003**: The refusal MUST name every removed flag supplied in the invocation, not only the first.
- **FR-004**: The same refusal MUST apply under `--published`; a removed flag MUST NOT reach the exit-79 refusal that existed only because build-only flags could meet a published image. That refusal, and the part of the usage and exit-code text that described it, MUST be removed. The exit-79 refusal for `--published` with a command other than `release` MUST stay.
- **FR-005**: The Playwright version taken from the operator's shell MUST no longer be read by any build. A non-empty value in the shell MUST be refused by `build` with exit 2, naming `image.capabilities.web.playwright`. The version of the web capability MUST come only from the target file (`image.capabilities.web.playwright`).
- **FR-006**: The base stage of the image recipe MUST lose its optional capability blocks (web, desktop, Android, container client) and its extra-package block. It MUST NOT set, in any build, a variable for a capability that is off. A capability's variables MUST arrive only with its recipe in the target image.
- **FR-007**: The record of extra packages inside the image and the smoke check that reads it MUST be removed. The committed default package list and its record MUST stay, with the checks that guard them.
- **FR-008**: `scripts/autonomous build` MUST build the local dev image, plus the release image with `--release`, and MUST take no option that changes their content (`--release` stays: it selects which images, not what they hold). `build` MUST NOT build the engine sidecar image (`autonomous-engine:local`). That image MUST be built only on demand by a local start whose target file declares `docker = true` (feature 055, FR-014a). Published starts keep pulling the published engine image.
- **FR-008a**: No wrapper message MUST tell the operator to run `build --docker` (or any removed flag). The exit-5 messages for a missing engine image or an agent image without a docker client MUST instead name `image.capabilities.docker` in the target file as the way to get them.
- **FR-009**: The locally built base MUST contain no browser, no display stack, no container client and no Android SDK, and MUST set no browser or Android variable.
- **FR-010**: Every start MUST decide the engine sidecar from the target file alone: `docker = true` starts it; absence does not. No flag or environment value MUST change that decision.
- **FR-011**: A target with `docker = true` started on the local base MUST get a target image with the container client, and the sidecar MUST come up ready. A target without it MUST get neither.
- **FR-012**: The operator documentation MUST be rewritten to match: the container guide (system packages, volumes, published images, testing capabilities, Android), the runbook, the enforcement guide, the project instructions file and the example environment file MUST describe the target file as the only place for target needs, and MUST NOT show a removed flag or the Playwright variable as a working option.
- **FR-013**: A search of that documentation for the removed flags and the Playwright shell variable MUST find them only in notes that mark them as retired surfaces and name the replacement key.
- **FR-014**: Smoke checks that exercised a flag MUST exercise the same capability through a fixture target file and assert what they asserted before. No check in the default test suite or the image runtime checks MUST use a removed flag except to assert its refusal.
- **FR-015**: No capability MUST be removed or changed in content. Recipes, pins, the capability registry, the target-image build and the file schema MUST be unchanged. Commands and runs that never involved a removed flag MUST behave byte-identically.
- **FR-015a**: The capability recipes in `scripts/capabilities/`, listed by the `scripts/capabilities.py` registry, MUST be the only source of truth for capability pins (Playwright, docker client, compose, buildx, Android tools). The Dockerfile MUST keep no capability ARG (`PLAYWRIGHT_VERSION`, `COMPOSE_VERSION`, `BUILDX_VERSION`, Android ARGs), with one exception: the global `DOCKER_VERSION` ARG stays, used only as the base-image tag of the `engine` stage. The Playwright version has no recipe pin: the web recipe requires it as a parameter, and the target file is its only source. So `ci_fixture_guard_test` MUST assert that the CI fixture's Playwright pin is an exact `MAJOR.MINOR.PATCH` and that the Dockerfile declares no `PLAYWRIGHT_VERSION`. `capability_recipes_test` MUST assert that the Dockerfile declares no capability ARG other than the global `DOCKER_VERSION`. Recipe pins are then guarded against drift only through FR-015b.
- **FR-015b**: A guard in the default test suite MUST assert that the Dockerfile's `DOCKER_VERSION` equals the docker client pin in `scripts/capabilities/docker.sh`, so the client in a target image and the sidecar engine cannot drift apart.
- **FR-016**: The constitution MUST be amended, following the project's amendment rules, because Principle III still names the explicit `--docker` option as a way to create the privileged sidecar. The amendment MUST remove that option clause, so `docker = true` in the target file is the only way. It MUST also add build-time capability and package options to Principle II's retired-settings examples. Removing an operator path is a MAJOR change (version 17.0.0), as for features 039 and 063. Principle III limits (5)–(8) stay unchanged.

### Key Entities

- **Retired-flag refusal**: the message shown when a removed flag is supplied; names the file key that replaces each flag supplied; exit 2; raised before any container, image, volume or network exists.
- **Minimal local base**: the locally built base image; same content as the minimal published base apart from identity; no optional capability, no extra-package record, no capability variable.
- **Capability fixture file**: a target `.autonomous.toml` used by a smoke check to declare a capability instead of passing a flag.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Each of the five flags is refused with exit 2 in every command and mode that used to accept it, 100% of the time, naming the correct file key, with no image, container, volume or network created.
- **SC-002**: The locally built base has zero browsers, zero display components, no container client, no Android SDK and no browser or Android variable.
- **SC-003**: A target with `docker = true` reaches a ready engine sidecar from the file alone; a target without it never starts one, in 100% of starts.
- **SC-004**: A search of the operator documentation, the project instructions and the example environment file finds each removed flag and the Playwright variable only in retired-surface notes.
- **SC-005**: Every smoke check that exercised a flag passes using a fixture target file and asserts what it asserted before; no check outside a refusal check uses a removed flag.
- **SC-006**: Commands and starts that never used a removed flag produce byte-identical output and container arguments before and after this change.

## Assumptions

- The five flags have no released users outside the team; the cut is hard, with no deprecation period, as for the other removals of this series.
- The refusal exit code is 2, as for `--agent-root` (feature 063) and `volumes --init`. It replaces the exit-79 refusal that existed only for build-only flags under `--published`, so no exit code is added and 79 keeps its other meaning.
- The Playwright shell variable is refused only by `build`, the one command that read it. Refusing it on every command would break operators who set it for unrelated tools.
- `WITH_WEB`, `WITH_DESKTOP`, `WITH_ANDROID`, `WITH_DOCKER` and `EXTRA_APT_PACKAGES` are internal build arguments set by the wrapper from its own option state; they disappear with the blocks they fed and are not refused.
- The engine image (`autonomous-engine:local`) is no longer built by `build`; the sidecar's use is decided at start from the file, and the image is built on demand as feature 055 already does.
- The committed default package list (`build-essential`, `make`) stays in every image; it is not part of the flag surface.
- Targets that relied on a flag-built local image must declare the capability in their file; the previous slice (`005-removals/001`) and the capability slice (feature 055) already provide every key the refusals name.
- Earlier specs, records and logs keep their wording; only current operator documentation is rewritten.
- The store schema does not change.
- The rebuilt local base has a new image ID, and the base ID is an input of the target-image tag (feature 053). So every target image is re-tagged and rebuilt once after the next `build`. This is ordinary behaviour for any base rebuild, not a change to the target-image build. SC-006 and FR-015's byte-identity cover wrapper output and container arguments for the same images, not image tags across a base rebuild. The runbook release note says so.
