# Feature Specification: Minimal published base

**Feature Branch**: `057-minimal-published-base` (stacked on `056-fixture-target-image-in-ci`)

**Created**: 2026-11-23

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/002-minimal-base/003-minimal-published-base.md, stack the branch over the current one" — the image CI publishes contains only what every target uses, so pulling it is fast and its size stops growing with needs that belong to single targets.

## Clarifications

### Session 2026-11-23

- Q: Does the `dev` image the CI `images` job builds follow the release-image rule (no browsers, display stack or container client) and lose its `browsers`/`display`/`viewer` checks? → A: Yes. `dev` follows the release rule: no web, desktop or container-client options, and its `browsers`, `display` and `viewer` checks are removed.
- Q: Is the `dev.autonomous.variants` label removed from published images or published empty? → A: Removed. The build definition sets no such label, and the guard test requires its absence.
- Q: What happens to the CI step "Report published and local-only variants"? → A: It is removed entirely. Sizes come only from the "Published images" table that the publish script already writes.
- Q: How are US2 (declared capability works on the new base) and US3 (no capability, no browser) verified? → A: By the existing CI. The spec 056 fixture covers US2. The release runtime check covers US3, plus one new release check that asserts no browser and no container client (SC-001). The by-hand `capabilities` smoke stays optional. No new end-to-end job.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - The published release image is the minimal base (Priority: P1)

A maintainer merges to `main`. The pipeline builds the release image with no browser, no display stack, no Android SDK, no container client, no `sudo` and no toolchain manager, and runs the runtime check on it. The check passes and the image is published. An operator who pulls it downloads only what every target uses.

**Why this priority**: This is the point of the slice. Today the published image is one fixed flavor with browsers, a desktop stack and a container client for every target, so every pull pays for needs that belong to single targets.

**Independent Test**: Build the release image as the pipeline does, then inspect it: no browser binary, no container client, no `sudo`, no toolchain manager are present; the orchestrator release, git, the GitHub CLI, the coding-agent CLI and its runtime, a Python 3 interpreter, the SSH client with the pinned GitHub host keys, the account-identity support and the default package list are present; the runtime check passes.

**Acceptance Scenarios**:

1. **Given** the pipeline builds the release image, **When** the image is inspected, **Then** it contains no browser binary and no container client.
2. **Given** the release image just built, **When** the runtime check runs on it under the default identity and under a non-default host UID/GID, **Then** `start`, `entrypoint`, `identity`, `worktree` and `stop` pass.
3. **Given** the release image just built, **When** it is inspected, **Then** it contains every item the minimal base requires (orchestrator release, git, GitHub CLI, coding-agent CLI and runtime, Python 3, SSH client with pinned host keys, account-identity support, default package list).
4. **Given** the release image just built, **When** its environment is inspected, **Then** it sets none of the capability variables that only a capability recipe provides.

---

### User Story 2 - A target that declared a capability gets it on the new base (Priority: P1)

A target that relied on the old flavor declares `web` (or `desktop`, or `docker`) under `[image.capabilities]` in its `.autonomous.toml`. It starts on the new published base. The target image is built with browsers on top of the base, and a session launches them.

**Why this priority**: Without this, removing the capabilities from the base breaks every target that used them. The declaration in the file is the migration path.

**Independent Test**: The CI fixture target image from spec 056, built on the new release image, passes its `browsers`, `display`, `viewer` and `docker` checks. No new end-to-end job is added.

**Acceptance Scenarios**:

1. **Given** a target file declaring `web`, **When** the target starts on the new published base, **Then** its target image is built with browsers and a session launches them.
2. **Given** a target file declaring `desktop` or `docker`, **When** the target starts on the new published base, **Then** its target image has that capability, as it had on the old flavor.
3. **Given** a target file declaring a system package or a toolchain manager, **When** the target starts on the new published base, **Then** the package or manager is available in the target image.

---

### User Story 3 - A target with no capability declared starts without browsers (Priority: P1)

A target whose file declares no capability starts on the new published base. No browser is installed, and the start succeeds.

**Why this priority**: Most targets need no browser. The start path must not assume a capability the base no longer carries.

**Independent Test**: The CI release runtime check passes `start` and `entrypoint` on the new release image, and the new negative check (FR-015) finds no browser and no container client in it.

**Acceptance Scenarios**:

1. **Given** a target file with no capability declared, **When** the target starts on the new published base, **Then** the start succeeds.
2. **Given** that same start, **When** the container is inspected, **Then** no browser is installed.

---

### User Story 4 - The publish summary reports the release image size (Priority: P2)

The pipeline publishes. The step summary lists each published image with its size, so the reduction is visible release over release. It lists no capability variants.

**Why this priority**: The size reduction is the benefit the slice delivers. If it is not observable, regressions in size go unnoticed.

**Independent Test**: Run the publish step. The summary has one row per published image, with a size for the release image and for the engine sidecar, and no column or text naming capability variants.

**Acceptance Scenarios**:

1. **Given** the pipeline publishes, **When** the summary is read, **Then** it shows the size of the release image and of the engine sidecar image.
2. **Given** the pipeline publishes, **When** the summary is read, **Then** it names no capability variant.

---

### User Story 5 - Documentation tells a target how to migrate (Priority: P2)

A target maintainer reads the documentation of published images. It says that the published image no longer carries browsers, a desktop stack or a container client; that a target which relied on them declares `web`, `desktop` or `docker` under `[image.capabilities]` in `.autonomous.toml`; and that every capability, system package and toolchain is available on a published base through that file.

**Why this priority**: The change is breaking for targets that relied on the old flavor. The only mitigation is that they can find out what to declare.

**Independent Test**: Read the container and runbook documentation about published images. Both name the three capabilities, the table and the file, and neither lists `web,desktop,docker` as the published flavor.

**Acceptance Scenarios**:

1. **Given** the documentation of published images, **When** a maintainer of a target that used browsers looks for what to do, **Then** it says to declare `web` under `[image.capabilities]` in the target file.
2. **Given** the same documentation, **When** a maintainer looks for what a published base offers, **Then** it says that every capability, system package and toolchain is available through the file.

---

### Edge Cases

- A target needs a capability and declares none: the start succeeds, and the capability's tools are absent. Nothing in the base or the wrapper installs them silently.
- An old pre-057 published image with `dev.autonomous.variants` present: the wrapper does not read the label, so such an image still starts.
- The release image is built on a runner that builds the engine sidecar too: the engine sidecar image stays in the pipeline unchanged in content and is still published.
- A local build with `--web`-style flags: the local build flags and their blocks in the image recipe still exist after this slice and still work; only what CI builds and publishes changes.
- The fixture target image from spec 056: it still turns on every capability and still runs the `browsers`, `display` and `viewer` checks, now on top of a base that carries none of them.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The published release image MUST contain the orchestrator release, git, the GitHub CLI, the coding-agent CLI and the runtime it needs, a Python 3 interpreter, the SSH client with the pinned GitHub host keys, the account-identity support that lets it run under any host UID/GID, and the committed default package list (`build-essential`, `make`).
- **FR-002**: The published release image MUST contain no browser, no display stack, no Android SDK, no container client, no `sudo` and no toolchain manager.
- **FR-003**: The published release image MUST NOT set any capability variable that only a capability recipe provides (the browser paths and Node path variables, the Android home variable).
- **FR-004**: The build definition used by CI MUST NOT enable the web, desktop or container-client options for any target it builds (`dev`, `release`, `engine`). There MUST be no build argument that varies the content of a published image.
- **FR-005**: The label `dev.autonomous.variants` MUST be absent from every image the CI build definition produces. The wrapper MUST NOT read it.
- **FR-006**: The engine sidecar image MUST still be built and published, with unchanged content.
- **FR-007**: The runtime check on the published base MUST keep the `start`, `entrypoint`, `identity`, `worktree` and `stop` steps, under the default identity and under a non-default one. The `browsers`, `display` and `viewer` steps MUST run only against the fixture target image from spec 056; they MUST NOT run against `dev`, `release` or `release-any`.
- **FR-008**: The publish step summary MUST report the size of each published image through the existing "Published images" table written by the publish script. The workflow step "Report published and local-only variants" MUST be removed, and no other step MUST list capability variants or local-only build options.
- **FR-009**: A target that declares `web`, `desktop` or `docker` under `[image.capabilities]` MUST get that capability in its target image when it starts on the new published base, with no change to how the target file is read.
- **FR-010**: A target that declares no capability MUST start successfully on the new published base, and no browser MUST be installed in its image.
- **FR-011**: The documentation of published images MUST state that a target that relied on the old flavor declares `web`, `desktop` or `docker` under `[image.capabilities]` in its `.autonomous.toml`, and that every capability, system package and toolchain is available on a published base through that file.
- **FR-012**: The documentation MUST NOT describe the published image as carrying web, desktop or container-client content.
- **FR-013**: The local build flags and their blocks in the image recipe MUST NOT be deleted by this slice. This slice MUST change only what CI builds and publishes, plus the documentation and guard tests that describe it.
- **FR-014**: The default test suite MUST guard the new contract: the build definition does not set the three options for any CI target, the label is absent, the runtime-check workflow runs `browsers`, `display` and `viewer` only for the fixture kind, and the workflow has no variants summary step.
- **FR-015**: The runtime check MUST gain a step that asserts the release image (both identities) holds no browser binary and no container-client binary. CI MUST run it on `release` and `release-any`. Verification of US2 and US3 MUST rely on this step, the existing release checks and the spec 056 fixture checks; this slice adds no end-to-end start job.

### Key Entities *(include if feature involves data)*

- **Minimal base**: the published release image. Holds only what every target uses; everything else arrives through a target's file.
- **Published image set**: the release base and the engine sidecar. Each has a size reported in the publish summary.
- **Capability declaration**: the `web`, `desktop` or `docker` entry under `[image.capabilities]` in a target's file; the only way a target gets that capability on a published base.
- **Fixture target image**: the CI-only target image from spec 056, built from the minimal base; carries every capability and is the only subject of the `browsers`, `display` and `viewer` checks.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: In the release image built by the pipeline, a search finds zero browser binaries and zero container-client binaries.
- **SC-002**: The runtime check on the release image passes on 100% of pipeline runs on an unchanged tree, for both identities.
- **SC-003**: The release image is smaller than the previous flavor's release image; the publish summary shows the size so the difference is readable at each release.
- **SC-004**: A target with `web` declared reaches a session that launches a browser on the first start on the new base, with no operator action beyond the declaration.
- **SC-005**: A target with no capability declared starts on the first attempt, and its container holds no browser.
- **SC-006**: A reader of the published-image documentation finds the migration instruction (declare the capability in the file) without reading any other document.
- **SC-007**: No pipeline output, label or summary names `web,desktop,docker` as the published flavor.

## Assumptions

- The `dev` image is never published; it keeps its toolchain manager (the `toolchain` stage), which FR-002 does not cover because FR-002 applies to the release image only.
- The `docker` capability's engine sidecar flow (spec 046, 055) is unchanged. A target that declares `docker` still gets the client in its target image and one sidecar.
- Capability recipes, the target image build and the fixture image already exist (specs 053, 055, 056); this slice adds no recipe and changes none.
- Removing the label is acceptable because no reader depends on it: the only use today is the CI "Report published and local-only variants" summary step, which this slice removes (see FR-008).
- Targets that relied on the old flavor learn about the change from the documentation; this slice adds no runtime message for them.
- Prerequisite spec 056 (fixture target image in CI) is merged or stacked below this branch, since the removed checks move to its fixture.
