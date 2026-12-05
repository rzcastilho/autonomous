# Feature Specification: CI/CD Pipeline — Checks, Build, and Image Releases

**Feature Branch**: `049-ci-cd-pipeline`

**Created**: 2026-11-09

**Status**: Draft

**Input**: User description: "Configure CI/CD in this repo with checks, build, and image releases."

## Context

Today every quality gate in this repository runs only on a contributor's machine:
the pinned-toolchain compile with warnings-as-errors, the formatter check, the
hermetic default test suite (including the design-contract and guard tests), and
the container image build through `scripts/autonomous build`. Nothing verifies a
pull request before merge, and container images exist only as locally tagged
builds (`autonomous-dev:local`, `autonomous-release:local`,
`autonomous-engine:local`). A broken merge is discovered by the next person who
builds, and there is no shared, versioned image an operator can pull.

This feature adds automated verification on every proposed change, an automated
proof that the container images still build, and a controlled release path that
publishes versioned images to a registry.

## Clarifications

### Session 2026-11-09

- Q: How are the `--web` and `--desktop` variants published? → A: One flavor only: the published release image always includes web (Playwright browsers) and desktop (virtual display + viewer) support; no slim flavor; the engine image is unaffected.
- Q: Beyond a successful build, should the pipeline verify web/desktop support works inside the built images? → A: Yes, on pull requests and releases: a headless runtime check boots the entrypoint, launches the browsers, starts the virtual display and probes the viewer port — no engine, no credentials.
- Q: What happens when an operator with a host UID/GID other than 1000 selects a published image? → A: Refuse. Published images support UID/GID 1000 only; the wrapper refuses before creating anything, names the mismatch, and points to a local build.
- Q: Should image build + runtime check run on every pull request or only when image inputs change? → A: Always, on every pull request and every push to `main`, as a required check; the layer cache absorbs unchanged layers. No path filtering.
- Q: Which wrapper commands may start from a published image? → A: `release` only. `shell`/`console` bind-mount the checkout and compile it with the checkout's pinned toolchain, which a published image cannot guarantee to match, so they are refused with a published selection and keep using local builds.
- Q: Is the dev image still published once no wrapper command consumes it? → A: No. Only the release and engine images are published. The dev image is still built and runtime-checked in CI (it is what `shell`/`console` use locally) but never pushed.
- Q: How long are published images retained? → A: Version tags (`X.Y.Z`) forever. A scheduled job prunes images whose only tag is a commit identifier and that are older than 30 days; images referenced by `edge` or `latest` are never pruned.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Every pull request is checked before merge (Priority: P1)

A contributor (human or the orchestrator itself) opens or updates a pull request.
Without anyone running anything locally, the repository automatically runs the
same quality gates the constitution requires — pinned-toolchain compile with
warnings treated as errors, formatting check, and the hermetic default test
suite — and reports a pass/fail status on the pull request. A failing check
blocks merge into the default branch.

**Why this priority**: This is the core value of CI. It turns the constitution's
Quality & Test Discipline from an honor system into an enforced gate and catches
breakage before it lands on `main`.

**Independent Test**: Open a pull request that introduces a compiler warning (or
an unformatted file, or a failing test); confirm the check fails and names the
failing gate. Fix it; confirm the check passes and merge becomes possible.

**Acceptance Scenarios**:

1. **Given** a pull request targeting the default branch, **When** it is opened or a new commit is pushed to it, **Then** the checks start automatically and report a status on the pull request.
2. **Given** a change that produces a compiler warning, **When** checks run, **Then** the compile gate fails and the result identifies the warning.
3. **Given** a change with an unformatted source file, **When** checks run, **Then** the format gate fails and names the file.
4. **Given** a change that breaks a test in the default suite, **When** checks run, **Then** the test gate fails and the failing test is visible in the result.
5. **Given** checks are running, **When** they execute, **Then** no opt-in suite that calls the real Claude CLI or costs money (`integration`, `census`) runs, and no credential for a paid model provider is required.
6. **Given** a newer commit is pushed to the same pull request while checks are still running, **When** the new run starts, **Then** the outdated run is cancelled.

---

### User Story 2 - Container images are proven to build on every change (Priority: P2)

On every pull request and every push to the default branch — no path filtering,
since the release image compiles the application source — the pipeline builds
the dev, release and engine images and fails the pull request if any of them no longer
builds or fails its runtime check. Nothing is published from this step.

**Why this priority**: Image build breakage is currently invisible until someone
runs `scripts/autonomous build`. Proving the build on every change is the
prerequisite for trustworthy releases (P3), but is useful on its own.

**Independent Test**: Open a pull request that breaks the image definition (for
example, a nonexistent package in a build stage); confirm the image-build check
fails. Revert; confirm it passes and that nothing appears in the registry.

**Acceptance Scenarios**:

1. **Given** any pull request (including one that touches only documentation), **When** checks run, **Then** the dev, release and engine images are built and a failure in any one fails the pull request.
2. **Given** a pull request from any branch, **When** the image build runs, **Then** no image is pushed to any registry.
3. **Given** a repeated build with unchanged inputs, **When** checks run, **Then** the build reuses cached layers so it completes noticeably faster than a cold build.
4. **Given** the dev and release images have built, **When** the runtime check runs, **Then** each image's entrypoint boots, the bundled browsers launch headless, the virtual display starts, and the viewer port answers; any failure fails the pull request and names the failing step.
5. **Given** the runtime check runs, **When** it executes, **Then** it needs no container engine sidecar, no host login, no publishing credential and no model-provider credential.

---

### User Story 3 - Versioned images are released to a registry (Priority: P3)

A maintainer cuts a release. The pipeline builds the release images from that
exact commit, re-runs the quality gates, and publishes the images to the
organisation's container registry under an immutable version identifier traceable
to the source commit. An operator can then pull a specific version instead of
building locally.

**Why this priority**: Delivers shareable, reproducible artifacts. Depends on P1
(gates) and P2 (build) being in place.

**Independent Test**: Create a release from a commit; confirm images appear in the
registry tagged with the version and the commit identifier, and that pulling the
version tag yields an image whose recorded source revision matches the commit.

**Acceptance Scenarios**:

1. **Given** a release is triggered, **When** the pipeline runs, **Then** it publishes only if the quality gates and image builds succeed for that commit.
2. **Given** a successful release, **When** an operator inspects the published image, **Then** it carries the version, the source commit, the source repository, and the build date as metadata.
3. **Given** a version that has already been published, **When** someone attempts to publish the same version again, **Then** the pipeline refuses rather than overwrite it.
4. **Given** a merge to the default branch whose checks pass, **When** the pipeline runs, **Then** it publishes the release and engine images under a rolling `edge` tag and an immutable commit-identifier tag; no version tag and no `latest` tag are moved.
5. **Given** a maintainer pushes a version tag `vX.Y.Z`, **When** the pipeline runs, **Then** it publishes the release and engine images under the immutable `X.Y.Z` tag and the commit-identifier tag, and moves `latest` to it.
6. **Given** a successful release, **When** an operator lists the registry, **Then** the published set is exactly the release image and the engine sidecar image, both built from the same commit; no dev image is published.
7. **Given** a published release image, **When** an operator inspects it, **Then** it contains web support (the browsers a local `--web` build installs) and desktop support (the virtual display and viewer a local `--desktop` build installs).

---

### User Story 4 - Operators can run a published image (Priority: P4)

An operator who does not want to build locally points the existing operator
wrapper at a published image version and starts a release instance (`scripts/autonomous
release`) from it, with every existing behaviour (target mount, login, publishing
credentials, volumes, engine sidecar) unchanged.

**Why this priority**: Closes the loop from "an image exists in the registry" to
"an operator uses it". Lower priority because local builds keep working and
build-time customisations (Android, extra OS packages, agent root) only
exist in local builds.

**Independent Test**: On a machine with no local images, start an instance from a
published version with `release`; confirm the console comes up and a smoke check passes.

**Acceptance Scenarios**:

1. **Given** an operator selects a published version (a version, `edge`, `latest`, or a commit identifier) for `release`, **When** the instance starts, **Then** the wrapper pulls the matching published release image (and the engine image when the engine sidecar is requested) and starts from them without a local build.
2. **Given** no published image is selected, **When** the operator uses the wrapper, **Then** behaviour is byte-identical to today (local build images).
3. **Given** the selected version does not exist or the registry denies access, **When** the operator starts an instance, **Then** the wrapper refuses before creating any container or volume, with a message naming the image reference and the cause (not found vs. not authorised).
4. **Given** the operator selects a published image and also passes a build-time-only customisation (extra OS packages, agent root), **When** the wrapper starts, **Then** it refuses and states the customisation needs a local build.
5. **Given** an instance started from a published image, **When** the operator runs `stop`, `port`, or `viewer`, **Then** those commands work exactly as for a locally built instance.
6. **Given** an operator starts from a published image with `--viewer`, **When** the instance starts, **Then** the desktop viewer is served without any local build.
> **Superseded by feature 050** (`specs/050-published-runtime-uid/`): published images now run under any non-root host UID/GID; only a root host, or a pre-050 reference off 1000:1000, is refused (exit 80).

7. **Given** an operator whose host UID or GID is not 1000, **When** they select a published image, **Then** the wrapper refuses before creating any container, network or volume, names their UID/GID and the image's 1000:1000, and tells them to build locally.

---

### Edge Cases

- A pull request from a fork: checks run, but no registry or secret access is granted to it.
- The pinned toolchain version changes in the version pin file: the pipeline uses the new pin without a separate edit.
- Dependency cache is stale or corrupt: the pipeline falls back to a clean fetch rather than failing.
- Dependencies pinned to Git SHAs (not on the package registry) are unreachable: the check fails loudly naming the dependency, never silently skips.
- A test is flaky: the pipeline does not auto-retry the suite to hide it; the failure stays visible.
- A release is triggered on a commit whose checks failed: nothing is published.
- Registry is unreachable or rejects the push mid-release: the release run fails and reports which images were and were not published; no partial set is reported as success.
- A build argument that customises images locally (Android, extra OS packages, agent root, UID/GID): released images use the documented defaults plus web, desktop and engine-client support, and the release notes say so.
- An operator selected a commit-identifier reference that retention has since pruned: the wrapper refuses as "not found" (FR-025), and the docs say SHA references live 30 days unless promoted to a version.
- Web and desktop support make the dev and release images much larger (the dev image is built in CI, not published): the warm-cache time limits (SC-003, SC-005) still apply, and image size is reported on every release.
- The default test suite reads machine-global state (home directory, Mnesia directory, host login): it must stay hermetic in the pipeline exactly as the constitution requires; a test that only passes on a developer machine is a defect surfaced, not a pipeline exception.

## Requirements *(mandatory)*

### Functional Requirements

**Checks (P1)**

- **FR-001**: The pipeline MUST run automatically on every pull request targeting the default branch and on every push to the default branch.
- **FR-002**: The pipeline MUST use exactly the toolchain versions pinned in the repository's version pin file; it MUST NOT introduce a second, independently maintained version pin.
- **FR-003**: The pipeline MUST compile the project with warnings treated as errors and fail on any warning.
- **FR-004**: The pipeline MUST verify source formatting and fail on any unformatted file.
- **FR-005**: The pipeline MUST run the hermetic default test suite (which includes the design-contract and guard tests) and fail on any test failure.
- **FR-006**: The pipeline MUST NOT run opt-in suites that hit the real Claude CLI or incur model cost (`integration`, `census`), and MUST NOT require any model-provider credential.
- **FR-007**: Each gate MUST report as a separately identifiable result so a contributor can see which gate failed without reading the whole log.
- **FR-008**: A newer run for the same pull request MUST cancel an in-progress older run.
- **FR-009**: The checks MUST be configurable as required status checks so a failing gate blocks merge into the default branch.
- **FR-010**: The pipeline MUST cache dependencies and build output keyed on the toolchain pin and the dependency lock file, and MUST fall back to a clean build when the cache misses or is unusable.

**Image build (P2)**

- **FR-011**: The pipeline MUST build the dev, release and engine images on every pull request and every default-branch push, with no path filtering, and fail if any image fails to build. The image build and runtime check MUST be eligible as required status checks alongside FR-009's gates.
- **FR-012**: Image builds on pull requests MUST NOT push to any registry.
- **FR-013**: Image builds MUST reuse a layer cache across runs.
- **FR-013a**: After the dev and release images build, the pipeline MUST run a headless runtime check against each: entrypoint boots to a ready state, every bundled browser launches headless and loads a page, the virtual display starts, and the viewer port answers. The check MUST report each step as a separate result.
- **FR-013b**: The runtime check MUST run on pull requests and before every publish; a release MUST NOT publish an image whose runtime check failed.
- **FR-013c**: The runtime check MUST NOT require a container engine sidecar, host login, publishing credential or model-provider credential, and MUST NOT reach any network service beyond the runner itself.

**Release (P3)**

- **FR-014**: A release MUST publish images only after the quality gates and image builds pass for the exact commit being released.
- **FR-015**: Every successful push to the default branch MUST publish the release and engine images (never the dev image) under a rolling `edge` tag and an immutable commit-identifier tag. Every version tag `vX.Y.Z` MUST publish them under the immutable `X.Y.Z` tag and the commit-identifier tag and move `latest`. All published images MUST carry standard metadata: version (or `edge`), source commit, source repository, build timestamp.
- **FR-016**: The pipeline MUST refuse to overwrite an already-published immutable tag (version or commit identifier); only `edge` and `latest` may move.
- **FR-016a**: A version tag MUST match the project version recorded in the build file; a mismatch fails the release before anything is published.
- **FR-016b**: A scheduled retention job MUST delete published images whose only tag is a commit identifier and that are older than 30 days. It MUST NEVER delete an image tagged with a version, `edge`, or `latest`. Each run MUST report what it deleted and kept; a deletion failure MUST fail the run without deleting anything further. Pruning is deletion, not overwrite, so it does not conflict with FR-016.
- **FR-017**: Published images MUST go to the organisation's container registry with access restricted to the organisation unless a maintainer explicitly changes visibility.
- **FR-018**: Release credentials MUST be scoped to the release job only, MUST NOT be available to pull requests (including forks), and MUST NOT be baked into any image layer.
- **FR-019**: A partially failed release MUST report failure and list which images were published and which were not.
- **FR-020**: The published release image MUST be built with web and desktop support and the container-engine client enabled (equivalent to a local `build --web --desktop --docker`) and otherwise the documented default build options. There is exactly one published flavor; no slim variant is published. The release documentation MUST state that the remaining local-only customisations (Android support, extra OS packages, agent root, UID/GID) are not present in published images.
- **FR-020a**: The image-build check (FR-011) MUST build the dev and release images with the same web, desktop and engine-client options used for release, so a pull request that breaks either variant fails before merge.

**Running a published image (P4)**

- **FR-022**: The operator wrapper MUST accept an explicit selection of a published image reference (version, `edge`, `latest`, or commit identifier) for `release` only, and start from the pulled release image (plus the engine image when requested) without a local build.
- **FR-022a**: The wrapper MUST refuse a published selection on `shell` and `console`, before creating anything, with a distinct exit status and a message explaining that those commands compile the local checkout with its own pinned toolchain and need a local dev build. No dev image is published (FR-015).
- **FR-023**: Without that selection, the wrapper MUST behave byte-identically to today.
- **FR-024**: When the engine sidecar is requested with a published selection, the wrapper MUST use the published engine image of the same reference.
- **FR-025**: The wrapper MUST validate the selection before creating any container, network or volume, and MUST refuse (with a distinct exit status) on unknown reference, registry denial, or a build-time-only option combined with a published selection.
- **FR-025a**: `--viewer` combined with a published selection MUST work without a local build, since the published release image includes desktop support. `--android` combined with a published selection MUST be refused as build-time-only.
> **Superseded by feature 050** (`specs/050-published-runtime-uid/`): published images now run under any non-root host UID/GID; only a root host, or a pre-050 reference off 1000:1000, is refused (exit 80).

- **FR-025b**: Published images MUST be built for UID/GID 1000:1000 and record that in their metadata. The wrapper MUST refuse a published selection when the host UID or GID differs, before creating any container, network or volume, with a distinct exit status and a message naming both identities and the local-build remedy.
- **FR-026**: Registry login for pulling MUST reuse the operator's existing host credentials; the wrapper MUST NOT store registry credentials in the repository, the instance env file, or any image.

**Documentation**

- **FR-021**: The runbook and container documentation MUST describe what the pipeline checks, how to cut a release, where images are published, the tag scheme, and how to run an instance from a published image.

### Key Entities

- **Check run**: One execution of the quality gates for a commit; has per-gate results (compile, format, test, image build, image runtime check) and a final status.
- **Release**: A maintainer-initiated event bound to one source commit and one version identifier; produces a set of published images or a failure report.
- **Image reference**: The operator's selection of a published image set (version, `edge`, `latest`, or commit identifier) used by the wrapper in place of a local build.
- **Published image**: A registry entry identified by name + version tag + commit tag, carrying source metadata; immutable once published under a version or commit tag; `edge` and `latest` are the only moving tags. Lifecycle: version-tagged images are kept forever; images tagged only by commit identifier are pruned 30 days after publish.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 100% of pull requests to the default branch receive an automatic pass/fail status without any contributor running commands locally.
- **SC-002**: A pull request introducing a compiler warning, an unformatted file, or a failing default-suite test is blocked from merge in 100% of cases.
- **SC-003**: With a warm cache, the full quality-gate run for a pull request — including image build and runtime check — completes in under 15 minutes.
- **SC-004**: Zero runs of the opt-in, cost-incurring suites happen in the pipeline; pipeline model spend is zero.
- **SC-005**: A maintainer can go from "decide to release" to "images pullable from the registry" with a single action, in under 30 minutes.
- **SC-006**: Every published image is traceable to its exact source commit from the registry metadata alone.
- **SC-007**: No pull request run (including from forks) can publish an image or read release credentials.
> **Superseded by feature 050** (`specs/050-published-runtime-uid/`): published images now run under any non-root host UID/GID; only a root host, or a pre-050 reference off 1000:1000, is refused (exit 80).

- **SC-008**: On a machine with no local images and host UID/GID 1000:1000, an operator can start a release instance from a published version with one command, and the existing smoke checks pass against it.
- **SC-009**: No image tagged with a version, `edge` or `latest` is ever removed by retention; no commit-identifier-only image older than 30 days remains after a retention run.

## Assumptions

- The repository is hosted on GitHub under the `rzcastilho` account, so the pipeline runs on the repository's hosted automation service and images go to the organisation's container registry on the same platform.
- Hosted runners are standard Linux x86_64; multi-architecture (arm64) images are out of scope for this feature.
- The full container smoke checks (`scripts/container-smoke.sh`) stay manual; they need a container engine, host login and publishing credentials. The pipeline runs only the credential-free headless runtime check (FR-013a).
- No static-analysis or type-checking tool beyond the compiler and formatter is added in this feature (none is configured in the repo today).
- Version numbers follow semantic versioning; version tags are `vX.Y.Z` and must agree with the project version in the build file.
- Published images use UID/GID 1000:1000; an operator whose host identity differs is refused (FR-025b) and keeps using local builds. _Superseded by feature 050 (`specs/050-published-runtime-uid/`): any non-root identity is supported._
- The published release image always includes `--web`, `--desktop` and `--docker` (engine client) support, so `--viewer` and `--docker` work from a published image. The other optional local variants (`--android`, `--apt`, `--agent-root`) are not published.
- Branch protection (making the checks required) is a repository setting a maintainer applies once; this feature documents it but changing org/repo settings is a manual step.
- The application source is private; published images stay private to the organisation.
- No constitution principle is amended; CI enforces the existing Quality & Test Discipline section.
