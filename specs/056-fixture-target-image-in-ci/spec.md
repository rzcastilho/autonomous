# Feature Specification: Fixture target image in CI

**Feature Branch**: `056-fixture-target-image-in-ci` (stacked on `055-capabilities-in-target-image`)

**Created**: 2026-11-23

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/002-minimal-base/002-fixture-target-image-in-ci.md, stack the branch over the current one" — a change to the base image or to a capability recipe that breaks target image builds is caught in the orchestrator's CI, before any operator hits it on a real target.

## Clarifications

### Session 2026-11-23

- Q: The fixture enables `docker`, but no fixture check covers it — should CI check the `docker` client in the fixture image? → A: Yes. Add a `docker` check: the client and the compose and buildx plugins run under the non-default identity, with no daemon and no network.
- Q: Should the default test suite keep a guard that fails when the fixture's Playwright version differs from the version the `web` recipe pins? → A: Yes. Keep the guard (FR-004): the versions must be equal, and a failure names both versions. A recipe pin bump includes the matching fixture edit.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A recipe change that breaks browser installation fails CI at the fixture build (Priority: P1)

A maintainer changes a capability recipe (for example the `web` recipe) in a way that makes browser installation fail. The `images` job builds a target image from the committed fixture file on top of the release image it has just built. The build fails, the job fails at that step, and the failure names the failing step, so the maintainer sees which recipe broke without reproducing it locally.

**Why this priority**: This is the reason the slice exists. Today nothing builds a target image in CI, so a broken recipe reaches an operator's first start on a real target.

**Independent Test**: Break the `web` recipe's browser installation on a branch and run the `images` job. The job fails at the fixture build step and the output names the failing capability step. Revert the break and the job passes.

**Acceptance Scenarios**:

1. **Given** a recipe change that makes browser installation fail, **When** the `images` job runs, **Then** it fails at the fixture build and the output names the failing step and shows the end of the build output.
2. **Given** a recipe change that does not break any step, **When** the `images` job runs, **Then** the fixture build succeeds.
3. **Given** the fixture build fails, **When** the job ends, **Then** no later check of the fixture image has run and the fixture's container, files and image are cleaned up.

---

### User Story 2 - A base image change that removes something a recipe depends on fails CI (Priority: P1)

A maintainer changes the base image (a package removed, a tool moved, a variable no longer set) and a recipe or a manager step relied on it. The fixture build, or a runtime check against the fixture image, fails and the `images` job fails, before the change is merged.

**Why this priority**: The follow-on slice shrinks the published base to a minimum. The fixture is the only proof that every recipe still builds on the slimmer base, so this coupling must be caught by CI and not by an operator.

**Independent Test**: Remove from the base a package that a recipe installs on top of, or that the fixture's manager or setup step needs, and run the `images` job. The fixture build or one of the fixture's runtime checks fails and the job fails.

**Acceptance Scenarios**:

1. **Given** a base change that removes something a recipe's install step needs, **When** the `images` job runs, **Then** the fixture build fails and names the failing step.
2. **Given** a base change that builds cleanly but leaves the fixture image unable to launch a browser, start the display or serve the viewer, **When** the `images` job runs, **Then** the matching runtime check fails and the job fails.
3. **Given** a base change that leaves the fixture image intact, **When** the `images` job runs, **Then** every fixture check passes.

---

### User Story 3 - An invalid fixture file fails at validation before any build (Priority: P2)

A maintainer edits the fixture file in a way that violates the target file schema (an unknown key, a wrong type, a missing manager file). The `images` job fails at a validation step that runs before any image is built, and reports every violation with the key it concerns, as an operator's start would.

**Why this priority**: A schema mistake in the fixture would otherwise surface after a long image build, as an obscure build error, or not at all.

**Independent Test**: Put an invalid key in the fixture file and run the `images` job. The job fails at the validation step, all violations are listed, and no image build has started.

**Acceptance Scenarios**:

1. **Given** a fixture file that is invalid under the schema, **When** the `images` job runs, **Then** it fails at validation, before any image build in the job, and lists every violation.
2. **Given** a fixture file that is valid, **When** the `images` job runs, **Then** the validation step passes and the builds proceed.
3. **Given** a fixture whose manager file is missing from the checkout, **When** the `images` job runs, **Then** the validation step fails and names the file.

---

### User Story 4 - The fixture image never reaches the registry (Priority: P2)

The pipeline succeeds on `main`. The `publish` job pushes the release base and the engine sidecar exactly as today. No fixture image, tag or layer reference appears among the published packages, and the fixture image is removed from the runner when the `images` job ends.

**Why this priority**: The fixture turns on every capability and is large. Publishing it, even by accident, would put an unsupported image in the registry and break the minimal-base goal.

**Independent Test**: Run the pipeline on `main` and list the registry's package versions and tags before and after. The set added is exactly what `publish` adds today. Inspect the workflow: nothing in `publish` or in any push step refers to the fixture.

**Acceptance Scenarios**:

1. **Given** a successful push pipeline, **When** the registry is listed, **Then** it contains no fixture image, tag or repository.
2. **Given** the `images` job ends (passed or failed), **When** the runner is inspected, **Then** the fixture container, its working files and its target image are gone.
3. **Given** a pull request pipeline, **When** the `images` job runs, **Then** nothing is pushed and no credential beyond the default job token is available.

---

### User Story 5 - A healthy pipeline proves the capabilities, the manager and the package on the fixture image (Priority: P1)

On a healthy change, the fixture image is started like the existing kinds and the checks that guard browsers, the virtual display and the viewer run against it. Three new checks run as well: the declared manager's tool executes under a non-default UID/GID, the declared system package is installed, and the `docker` client with its compose and buildx plugins runs under that identity.

**Why this priority**: Building the image proves the steps ran; the checks prove the result is usable by an operator under any host identity, which is what published images promise.

**Independent Test**: Run the `images` job on a clean checkout. The job output shows an `ok` line for each of: browsers (3 of 3), display, viewer, manager tool, system package, docker client, all labelled with the fixture image and the non-default identity.

**Acceptance Scenarios**:

1. **Given** a built fixture image, **When** the browsers, display and viewer checks run against it, **Then** each passes.
2. **Given** a built fixture image started under the non-default identity the `release-any` check uses, **When** the manager check runs, **Then** the manager's tool executes under that identity.
3. **Given** a built fixture image, **When** the package check runs, **Then** the declared system package is reported installed.
4. **Given** a built fixture image started under the non-default identity, **When** the docker check runs, **Then** `docker`, `docker compose` and `docker buildx` each report their version without a daemon.
5. **Given** the existing `release`, `release-any` and `dev` checks, **When** the `images` job runs, **Then** each still runs exactly where it runs today.

---

### Edge Cases

- **Android**: the fixture does not enable `android` in this slice (see Assumptions). The Android recipe stays covered by the local smoke script only. Turning it on later is a fixture-only change.
- **Cache and clean runs**: a run with a cold layer cache and a run with a warm cache produce the same pass or fail result; the fixture build does not depend on a cache entry that only an earlier run left.
- **Fixture and the repository's own files**: the fixture is a distinct file and never read as a file the orchestrator uses for itself or for any operator target.
- **Fixture manager file drifting from the fixture**: editing the manager file changes the fixture image identity and rebuilds it, as for any target. No stale image is reused across jobs because the runner is clean.
- **A transient network failure during the fixture build** (package repository, manager download): the job fails at the step that needed the network. The pipeline adds no automatic retry for it in this slice.
- **Disk or time pressure**: the fixture image is the largest image the job builds. The job still finishes within its time limit and its disk budget, or the limit is raised once with a recorded measurement.
- **Fixture check on a failed build**: when the build fails there is no fixture container to check, and the failing step is the only failure reported for the fixture.
- **Playwright version in the fixture drifts from the version the recipe pins**: a default-suite guard fails with a message naming both versions.
- **A pull request from a fork**: the job behaves as for any pull request and needs no secret.
- **Two jobs running at once on the same runner**: image names, container names and working directories of the fixture do not collide with the existing kinds.

## Requirements *(mandatory)*

### Functional Requirements

**Fixture file**

- **FR-001**: The repository MUST commit exactly one fixture target file, valid under target file schema version 1, at a location that the target image generation path accepts as a target checkout and that is not a file the orchestrator uses for itself.
- **FR-002**: The fixture MUST turn on `web` with an exact Playwright version, `desktop` and `docker`. It MUST NOT turn on `android` in this slice (see Assumptions; research R8).
- **FR-003**: The fixture MUST declare one toolchain manager with a small manager file (committed beside the fixture and named in the manager's `files`), one system package, and one setup step. The manager MUST install a small tool, make it available through the manager's `path`, and install it so that any non-root user can execute it.
- **FR-004**: The fixture's Playwright version MUST equal the `Dockerfile` `ARG PLAYWRIGHT_VERSION`, the version the capability recipes are pinned to (kept equal by `capability_recipes_test`). A guard in the default test suite MUST fail when they differ, naming both versions.

**Validation before any build**

- **FR-005**: The `images` job MUST validate the fixture file with the same validator an operator start uses, in a step that runs before any image build in the job. An invalid fixture MUST fail the job at that step, reporting every violation with its key, and MUST leave no image build started.

**Fixture build**

- **FR-006**: The `images` job MUST build one target image from the fixture on top of the release image it has just built in the same job, through the same generation path the wrapper uses for a real target. The build MUST run in its own named step.
- **FR-007**: A failure of the fixture build MUST fail the job at that step, and the job output MUST name the failing step (a capability, system package, manager or setup step) and show the end of the build output, as the operator-facing build failure does.
- **FR-008**: The fixture build MUST push nothing. The fixture image MUST be local to the runner, carry no registry reference, and be removed when the job ends, whether the job passed or failed.
- **FR-009**: The fixture build MUST NOT depend on a cache entry left by a previous run for its correctness.

**Runtime checks on the fixture image**

- **FR-010**: The `images` job MUST start a container from the fixture image the way the existing runtime checks start theirs (no network, no credentials, no mounted sockets, no published ports, the virtual display and viewer enabled) under the non-default UID/GID the `release-any` check already uses, and MUST wait for it to be ready before checking it.
- **FR-011**: The existing `browsers`, `display` and `viewer` checks MUST run against the fixture image. Their definitions MUST be unchanged, and they MUST continue to run wherever they run today. The checks are added, not moved.
- **FR-012**: A new check MUST execute the fixture manager's tool inside the fixture container, under the non-default identity, and MUST fail when the tool is missing from the session `PATH`, not executable by that identity, or does not run.
- **FR-013**: A new check MUST confirm that the fixture's declared system package is installed in the fixture image, and MUST fail when it is not.
- **FR-013a**: A new `docker` check MUST run the `docker` client and its `compose` and `buildx` plugins (version commands only) inside the fixture container, under the non-default identity, with no daemon and no network, and MUST fail when any of the three is missing, not executable by that identity, or does not run.
- **FR-014**: Every fixture check MUST report like the existing checks: one `ok` or `FAIL` line naming the step, the image kind and the identity, and a non-zero result on failure. The `docker` check prints one such line per component (`docker`, `compose`, `buildx`).
- **FR-015**: The fixture container and its working files MUST be removed by a cleanup step that always runs, and that is safe to run when the container was never started.

**Pipeline rules**

- **FR-016**: The change MUST keep the pipeline rules in force: only GitHub-owned actions, pinned by commit SHA; no secret beyond the default job token; `packages: write` only in the `publish` job; no `pull_request_target`.
- **FR-017**: The `publish` job MUST be unchanged in what it pushes. It MUST NOT reference the fixture, and the set of images, tags and repositories it publishes MUST be identical to today's. The `images` job MUST remain a prerequisite of `publish`.
- **FR-018**: The published base image MUST be unchanged by this slice. No build argument, label or layer of the release base, the dev image or the engine sidecar changes.

**Guards**

- **FR-019**: Default-suite guard tests MUST assert, hermetically and without Docker: the fixture file validates under the target file validator; it enables `web`, `desktop` and `docker`, and declares one manager with a manager file, one system package and one setup step; the workflow runs the fixture validation before the first image build; the fixture build and each fixture check have their own named step; the fixture steps are in the `images` job and not in `publish`; and the pipeline rules of FR-016 still hold.
- **FR-020**: The runtime check script's command-line tests MUST cover the new subcommands and the fixture kind for usage errors and for failure reporting.

**Scope**

- **FR-021**: The orchestrator application MUST NOT gain code, configuration or a store change from this slice, and MUST NOT read the fixture file.
- **FR-022**: Existing operator-facing behavior of `scripts/autonomous` and the target image generation path MUST be unchanged. The fixture is a consumer of that path.

### Key Entities

- **Fixture target file**: One committed target file that turns on every buildable capability and declares a manager, a system package and a setup step. A test input, never read by the orchestrator at run time.
- **Fixture manager file**: The small file the fixture's manager reads to decide what to install. Part of the fixture, part of the image identity.
- **Fixture target image**: The image CI builds from the fixture on top of the release image. Local to the runner, never pushed, removed at job end.
- **Fixture checks**: The runtime checks run against the fixture image: `browsers`, `display`, `viewer`, plus the manager-tool check, the system-package check and the `docker` client check.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A recipe change that breaks browser installation fails the `images` job at the fixture build in 100% of runs, and the output names the failing step.
- **SC-002**: A base change that removes something a recipe depends on fails the `images` job at the fixture build or a fixture runtime check in 100% of runs.
- **SC-003**: An invalid fixture file fails the job at validation in 100% of runs, with 0 image builds started by the job before it.
- **SC-004**: On a successful pipeline on `main`, 0 fixture images, tags or repositories exist in the registry, and the set of published images equals today's set.
- **SC-005**: On a healthy change, the job reports 6 passing fixture checks (3 browsers counted as one `browsers` check, display, viewer, manager tool, system package, docker client), each labelled with the fixture kind and the non-default identity.
- **SC-006**: After the `images` job ends, 0 fixture containers, fixture working directories and fixture images remain on the runner, whether the job passed or failed.
- **SC-007**: The `images` job still finishes within its time limit on a cold cache, and any increase of that limit is recorded with the measurement that justified it.
- **SC-008**: The default suite fails when any of these regresses: the fixture validates, the fixture enables the required capabilities and declares a manager, a package and a setup step, the validation precedes the first build, the fixture steps stay out of `publish`, and the pipeline rules hold.

## Assumptions

- Features 052–055 (target file validation, target image build, declared environment, capabilities in the target image) are in place, and this slice stacks on the branch that carries them. The fixture exercises their generation path and extends none of it.
- The fixture does not enable `android`. Planning settled this (research R8): the Android recipe stays out of the fixture and stays covered by the local smoke script. Enabling it later is a fixture change only, made once a measurement shows the runner can build it within the job's size and time limits.
- The `images` job builds the release image first and the fixture on top of it; the release tag the job already builds is the base. The fixture build needs the network the existing image builds already use. The runtime checks keep running with no network.
- The release base still carries the capability content it has today (the follow-on slice removes it). The recipes still install their content in the target layer, and the fixture build still passes on this base. The fixture checks are the proof that this stays true after the base is slimmed.
- The non-default identity is the one the `release-any` check uses, including the existing override (default `1003:1004`).
- A transient network failure fails the job and is rerun by hand. No retry is added here.
- The fixture's manager can be any small, deterministic installer that works offline once its inputs are fetched at build time; the manager is the fixture's own choice and carries no meaning to the orchestrator.
- Existing guard tests for the workflow, the bake definition and the runtime check script are extended, not replaced.
- Nothing about the retention workflow, the publish script or registry listing changes; they are named only because SC-004 checks their outcome.
