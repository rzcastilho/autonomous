# Feature Specification: Published Images for Any Host Identity

**Feature Branch**: `050-published-runtime-uid`

**Created**: 2026-11-09

**Status**: Draft

**Input**: User description: "Published images must run under any host UID/GID, chosen at runtime, so operators never build locally. Today (spec 049) `scripts/autonomous release --published <ref>` refuses with exit 80 unless the host is 1000:1000. Goal: one published image (release + engine) works for any uid:gid (example: host 1003:1003) with no local build; the wrapper drops the host-identity refusal for published selections and passes the host identity at runtime; bind-mounted target repository and state stay owned by the operator. Verify in CI that the release image runs under a non-1000 identity. Local builds and all non-published behaviour stay byte-identical."

## Context

Spec 049 (FR-025b, User Story 4 scenario 7, SC-008) publishes images built for
identity 1000:1000 and makes the wrapper refuse any operator whose host identity
differs. That keeps published images simple but excludes every operator whose
account is not 1000:1000 (for example a second user on a shared host, or a
machine whose first account has a different number). Those operators must build
locally, which is exactly what published images exist to avoid. This feature
removes the restriction: the identity is chosen when the instance starts, not
when the image is built.

## Clarifications

### Session 2026-11-09

- Q: How are instance-owned named volumes (operator-declared volumes, engine storage) handled when reused under a different identity than the one that created them? → A: No special handling. The feature relies on in-image write paths being usable by any identity; ownership of previously created named volumes is not inspected or corrected, and a resulting failure surfaces at runtime.
- Q: How does the wrapper treat references published before this feature (built for 1000:1000 only, e.g. `0.1.0`)? → A: Published images gain a new arbitrary-identity label. A reference without it is still accepted on a 1000:1000 host (spec 049 behaviour, including its uid/gid label check) and refused on any other identity with a clear message asking for a newer reference or a local build.
- Q: What size and build-time budget applies? → A: At most +5% on both the published release image size and the warm image-check duration versus spec 049's measured baseline (release image 2998 MiB; warm image check 9m35s), measured and reported on the pull request.

### Amendment 2026-11-09 (raised during planning)

- Q: The container-engine sidecar's rootless daemon must run as the operator's UID, and the setuid `newuidmap` it depends on refuses a UID with no account entry (preload tricks are ignored by setuid binaries; a writable account or subordinate-ID file would let a session remap host root through the engine). How does the published engine handle an arbitrary identity? → A: Only the already-privileged engine sidecar, and only for a published selection, starts as root for a short prelude that registers the operator's UID/GID as the rootless user and its subordinate ranges, then drops to that identity before the rootless daemon starts. The agent container never runs as root. Local builds keep today's engine start path.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Start a published release as any host user (Priority: P1)

An operator whose host identity is not 1000:1000 (for example 1003:1003) runs
`scripts/autonomous release --target <repo> --published <ref>`. The wrapper pulls
the published image and starts the instance without a local build, and the
instance works exactly as it does for a 1000:1000 operator: the console answers,
sessions run, and files the instance writes into the target repository and the
state root belong to the operator.

**Why this priority**: This is the whole point of the feature. Without it
operators with other identities keep building locally.

**Independent Test**: On a host whose identity is not 1000:1000 and with no local
images, start a release instance from a published reference, open the console,
and check that a file created by the instance in the target repository is owned
by the operator's own UID/GID.

**Acceptance Scenarios**:

1. **Given** a host identity of 1003:1003 and a published reference, **When** the operator starts a release instance, **Then** the wrapper does not refuse for identity, pulls the image, starts the instance and the console answers.
2. **Given** that running instance, **When** it creates files in the target repository and in the state root, **Then** those files are owned by 1003:1003 on the host and the operator can edit and delete them without elevated privileges.
3. **Given** a host identity of 1000:1000, **When** the operator starts a published release, **Then** behaviour is unchanged from today, except that with `--docker` the engine sidecar starts through the root prelude of FR-007 (its daemon still runs as 1000:1000).
4. **Given** the same published image, **When** two operators with different identities each start an instance, **Then** both work from the one image with no per-operator build.

---

### User Story 2 - Everything the release instance does works under the chosen identity (Priority: P1)

Under a non-1000 identity the instance supports the same operator-facing
capabilities as under 1000:1000: the browser engines, the virtual display and the
desktop viewer, git worktrees and commits in the target repository, publishing
credentials (host SSH agent and read-only host `gh` login), workspace trust
seeding, and user-defined volumes. An identity with no account entry inside the
image must not break any of them.

**Why this priority**: An instance that starts but cannot create a worktree,
launch a browser or publish is not usable. Starting is necessary, working is the
requirement.

**Independent Test**: Run the existing release runtime check (entrypoint, browsers,
display, viewer) with a non-1000 identity, and run a worktree create, commit and
remove inside the instance against a fixture repository.

**Acceptance Scenarios**:

1. **Given** a release instance under 1003:1003, **When** the runtime check runs, **Then** the HTTP endpoint answers and chromium, firefox and webkit each launch headless.
2. **Given** that instance with the viewer enabled, **When** the check runs, **Then** the virtual display is up and the viewer page answers.
3. **Given** that instance, **When** it creates a git worktree on a feature branch, commits and removes it in the target repository, **Then** every step succeeds and no git "unsafe repository" or "unknown user" error appears.
4. **Given** the host SSH agent socket and `gh` login are provided, **When** the instance fetches and pushes, **Then** it authenticates as it does under 1000:1000.
5. **Given** the identity has no entry in the image's account database, **When** any tool inside the instance asks who the current user is, **Then** it gets a usable answer (name and home directory) rather than a failure.

---

### User Story 3 - CI proves the published image works under a different identity (Priority: P2)

The image check that already runs on every pull request starts the release image
under an identity other than 1000:1000 and runs the same runtime checks, so a
change that re-introduces a hard dependency on one identity fails before merge.

**Why this priority**: Without a standing check the guarantee decays silently the
next time someone adds a path the instance writes to.

**Independent Test**: Break the property deliberately (make a write path owned by
a single user) and confirm the image check fails naming the step; restore it and
confirm it passes.

**Acceptance Scenarios**:

1. **Given** a pull request, **When** the image check runs, **Then** it runs the release runtime check under 1000:1000 and under one non-1000 identity, and reports each separately.
2. **Given** a change that makes a required write path unusable for other identities, **When** the check runs, **Then** it fails and names the failing step and identity.
3. **Given** the check runs, **Then** it still uses no network, mounts no credentials and publishes nothing, as today.

---

### User Story 4 - Clear behaviour at the edges of the new rule (Priority: P3)

Identities that cannot work (for example root, UID 0) are refused clearly, and
build-time-only options remain refused with published selections. The documentation
and the wrapper's exit-status table reflect that the identity refusal is gone.

**Why this priority**: Safety and honesty of the surface, after the main value.

**Independent Test**: Start with host identity 0:0 and with `--apt` plus
`--published`; confirm both refuse before creating anything with a clear message.

**Acceptance Scenarios**:

1. **Given** a host identity of root (0:0), **When** the operator selects a published image, **Then** the wrapper refuses before creating anything, names the identity, and explains that the instance does not run as root.
2. **Given** a published selection combined with Android, extra OS packages or agent root, **When** the wrapper starts, **Then** it still refuses as build-time-only (unchanged from spec 049).
3. **Given** the operator reads the container and runbook documentation, **Then** they find that published images work for any non-root identity and that only Android, extra OS packages and agent root remain local-only.

---

### Edge Cases

- Host identity where UID and GID differ (for example 1003:100): the instance runs with exactly that pair.
- A named volume created under one identity and reused under another: not inspected or corrected (see Clarifications); a failure surfaces at runtime, and the documentation names `reset-cache` / `stop --purge` as the remedy.
- A reference published before this feature (built for 1000:1000 only, e.g. `0.1.0`): still starts on a 1000:1000 host; on any other identity the wrapper refuses with a clear message instead of starting a broken instance (FR-009).
- Home directory contents are per-instance and disposable: nothing under the home directory may need to survive a restart except what is already persisted through mounted state.
- The container engine sidecar under a non-1000 identity (published `--docker` selection): the sidecar starts through the root prelude of FR-007, registers the operator's UID/GID, drops to it before the rootless daemon starts, and the agent container reaches it as before. Local builds keep today's engine start path.
- Local builds (`scripts/autonomous build`) keep honouring the operator's own identity and the existing build options, with unchanged commands and output.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: A published release image MUST start and work for any non-root host UID/GID chosen when the instance starts, without a local build.
- **FR-002**: The wrapper MUST NOT refuse a published selection because the host identity differs from 1000:1000; it MUST pass the host UID and GID to the instance when it starts.
- **FR-003**: Files the instance creates or modifies in the bind-mounted target repository and state root MUST be owned by the operator's UID/GID on the host.
- **FR-004**: Every location the instance writes to (home directory, toolchain, build, dependency and cache paths, runtime state) MUST be usable by an arbitrary non-root identity.
- **FR-005**: The instance MUST work when the running identity has no entry in the image's account database: user name and home directory lookups MUST succeed for git, SSH, the shell, the language runtime and the toolchain activation step.
- **FR-006**: Browser engines, virtual display, desktop viewer, git worktree create/commit/remove, publishing credentials (SSH agent and read-only `gh` login), workspace trust seeding and user-defined volumes MUST work under a non-1000 identity exactly as under 1000:1000.
- **FR-007**: The published engine image and the container-engine sidecar MUST keep working with a published selection under any non-root identity. For a published selection only, the engine sidecar MAY start as root for a prelude that registers the operator's UID/GID and then drops to it; the rootless daemon MUST run as the operator's UID, and the prelude MUST refuse UID 0 or GID 0 (Amendment 2026-11-09).
- **FR-008**: The wrapper MUST refuse a root host identity (UID 0 or GID 0) for a published selection, before creating any container, network or volume, with a distinct message naming the identity.
- **FR-009**: For a published reference whose image lacks the arbitrary-identity declaration (FR-010; images published before this feature), the wrapper MUST keep spec 049's behaviour on a 1000:1000 host (accept, with its uid/gid label check) and MUST refuse on any other identity, before creating anything, naming the reference, the host identity and the remedy (select a newer reference or build locally).
- **FR-010**: Published images MUST declare in their metadata that they support an arbitrary non-root identity; the wrapper's check in FR-009 reads that declaration.
- **FR-011**: A published selection combined with Android, extra OS packages or agent root MUST still be refused as build-time-only.
- **FR-012**: Without a published selection, every wrapper command's container-runtime arguments and output MUST be byte-identical to today, and local builds MUST keep honouring the operator's identity and existing build options.
- **FR-013**: The image check that runs on every pull request MUST run the release runtime check (HTTP endpoint, browsers, display, viewer) under 1000:1000 and under at least one non-1000 identity, report each separately, use no network, mount no credentials and publish nothing.
- **FR-014**: The check in FR-013 MUST also exercise worktree create/commit/remove under the non-1000 identity.
- **FR-015**: This feature MUST NOT add ownership handling for named volumes beyond two existing or first-use rules: the per-start chown of declared-volume mount roots that feature 041 already performs, and the engine prelude's chown of the engine storage root only when that root is empty (first use). Cross-identity reuse of a non-empty named volume is unsupported, and the documentation MUST name `reset-cache` and `stop --purge` as the remedy when it fails.
- **FR-016**: The change MUST NOT grant the instance more privilege than today: still non-root, no added capabilities, no host socket mounted.
- **FR-017**: This feature amends spec 049: FR-025b, User Story 4 scenario 7, SC-008's host-identity condition, and the "UID/GID 1000 only" assumption and exit-status 80 semantics are superseded; `contracts/wrapper-published.md` and the container, runbook and project documentation MUST be updated to match, and any constitution wording that assumes a single image identity MUST be amended with a version bump.
- **FR-018**: The documentation MUST state that published images work for any non-root identity and that only Android, extra OS packages and agent root remain local-only.

### Key Entities

- **Host identity**: The operator's numeric user and group IDs at the moment the instance starts; chosen per start, never baked into the published image.
- **Identity support declaration**: Metadata on a published image saying it supports an arbitrary non-root identity; read by the wrapper before starting.
- **Per-instance home**: The instance's home directory, disposable and usable by any identity; anything durable lives in mounted state.
- **Identity check report**: The CI output for each identity (1000:1000 and the non-1000 one) with a pass or fail per runtime step.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: On a host whose identity is not 1000:1000 and with no local images, an operator starts a release instance from a published version with one command and the console answers, with zero local builds.
- **SC-002**: 100% of files the instance creates in the target repository and state root during a standard run are owned by the operator's UID/GID.
- **SC-003**: The release runtime check (endpoint, three browsers, display, viewer) passes under a non-1000 identity with the same results as under 1000:1000.
- **SC-004**: A worktree create, commit and remove cycle succeeds under a non-1000 identity with no identity-related error.
- **SC-005**: A change that makes any required write path unusable for non-1000 identities fails the pull-request image check, naming the step and identity, in 100% of tried cases.
- **SC-006**: A root host identity, a pre-feature reference on a non-1000:1000 host, and a published selection with a build-time-only option are each refused before any container, network or volume is created, with a message naming the cause.
- **SC-007**: With no published selection, wrapper arguments for every command remain byte-identical to the pre-feature baseline in the existing hermetic tests.
- **SC-008**: The published release image grows by at most 5% (baseline 2998 MiB, so ≤ 3148 MiB) and the warm pull-request image check takes at most 5% longer (baseline 9m35s, so ≤ 10m04s); both values are measured and reported on the pull request.

## Assumptions

- The host operator is not root; the instance never runs as root (unchanged principle).
- A single arbitrary-identity image replaces the 1000:1000 image: published tags keep their names, and a new publication supersedes the old content under `edge` and `latest`.
- Operators run Docker in a mode where the container's numeric identity equals the host's on bind mounts (standard Linux Docker). Rootless Docker, user-namespace remapping and Docker Desktop identity mapping are out of scope and keep their current behaviour.
- A root-started entrypoint that switches identity at runtime is out of scope for the agent container. Planning found it unavoidable for the container-engine sidecar (the setuid `newuidmap` needs an account entry for the running UID); that case is adopted only for the engine sidecar of a published selection, by the Amendment 2026-11-09 and FR-007.
- Android support, extra OS packages and agent root stay local-only, as in spec 049.
- Local builds keep the identity-per-build behaviour; this feature changes only the published path and the shared image properties it needs.
- References published before this feature (spec 049, including `0.1.0`) are not republished or retagged; FR-009 keeps them usable on 1000:1000 hosts and refuses them clearly elsewhere.
- Existing smoke checks and the hermetic wrapper tests are the verification vehicles; no new external tooling is introduced.
