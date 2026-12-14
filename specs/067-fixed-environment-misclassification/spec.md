# Feature Specification: Fixed-environment guidance stops misclassifying project dependencies and declared capabilities

**Feature Branch**: `067-fixed-environment-misclassification`

**Created**: 2026-12-13

**Status**: Draft

**Input**: User description: "Feature 067: fixed-environment prompt must not misclassify project-local dependencies or capability tools as missing. Incident (2026-12-13, guitar-ritual, run r000012, feature 041): the implement chunk 8 session escalated `{:needs_human, {:missing_dependencies, [\"playwright\"]}}` although the target image declares `[image.capabilities] web = { playwright = \"1.65.2\" }` and the browsers were installed at `$PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright`. The session looked only at the tool's default location and treated the absent `e2e/node_modules` of a fresh worktree as a missing dependency instead of installing it from the lockfile. Earlier runs ran the same suite fine before feature 063 added the fixed-environment guidance, whose wording the model over-applied. Goal: allow project-local dependency installs, point sessions at where each declared capability lives, and decide whether the orchestrator catches a `## NEEDS HUMAN` naming a declared capability. Keep 063's behaviour for genuinely missing system dependencies."

## Background

Feature 063 made a session's environment fixed: exactly what the target's `.autonomous.toml` declares and
the image built from it. A session that finds a dependency missing writes `## NEEDS HUMAN` into this
feature's `spec.md`, and the orchestrator escalates the feature and parks a backlog run. That rule is
right for system packages and toolchains. It is wrong for two things the guidance today does not
distinguish:

1. **The project's own dependencies.** A fresh feature worktree never carries installed project packages
   (`node_modules`, `deps`, a virtualenv, vendored gems). Installing them from the project's own manifest
   and lockfile into the worktree is ordinary build work, not an environment change. Before 063 sessions
   did it routinely.
2. **Declared capabilities.** A capability (web, desktop, android, docker) is part of the image, but its
   tools live where the image puts them, not where each tool looks by default. The web capability's
   browsers, for example, live under the location the image advertises in `PLAYWRIGHT_BROWSERS_PATH`, and
   automatic browser download is switched off on purpose. A session that checks only the default
   location concludes, wrongly, that the browsers are missing.

The 2026-12-13 incident hit both at once: one wrong escalation parked a whole backlog run and an operator
had to resume it with hand-written guidance.

## Clarifications

### Session 2026-12-13

- Q: How should the orchestrator respond when a `## NEEDS HUMAN` names only dependencies that are declared capabilities? → A: Escalate exactly as 063 does, with a declared-capability annotation; no retry, Principle V unchanged.
- Q: When is the declared-capability annotation decided — at escalation (saved with it) or at display time? → A: At escalation time, saved in the escalation reason; display only reads it.
- Q: May a session add a new project package its task needs, or only install what is committed? → A: Allowed when recorded in the committed manifest and lockfile of the feature branch.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Project dependencies are installed, not escalated (Priority: P1)

An operator runs a backlog on a target whose tests need the project's own packages (for example an `e2e/`
package with a lockfile). A fresh worktree has none of them installed. The session installs them from the
project's manifest and lockfile into the worktree and runs the tests. It does not write `## NEEDS HUMAN`
because those packages are absent.

**Why this priority**: This is the most frequent trigger. Every fresh worktree starts without project
packages, so any feature that runs a package-based test suite is exposed. A wrong escalation stops the
whole backlog run.

**Independent Test**: Give an implement session a worktree whose project package directory is absent but
whose manifest and lockfile are committed, and whose task runs the package's tests. Check that the session
guidance it receives permits the lockfile install, and that a session following it ends without a
`## NEEDS HUMAN` section.

**Acceptance Scenarios**:

1. **Given** a session prompt for `:implement`, `:converge` or either remediation builder, **When** it is
   built, **Then** the fixed-environment guidance states that installing the project's own declared
   dependencies into the worktree from its manifest/lockfile is allowed and is not a missing dependency.
2. **Given** a task that needs a project package the project does not yet declare, **When** the session
   adds it, **Then** it records it in the project's manifest and lockfile in the feature branch, and does
   not write `## NEEDS HUMAN` for it.
3. **Given** the same guidance, **When** a session reads it, **Then** it still forbids system package
   installs, privileged installs, installer scripts and global toolchain installs, as 063 does today.
4. **Given** a project package the lockfile pins but whose install fails because a *system* library or
   toolchain is absent, **When** the session stops, **Then** it names the system dependency (not the
   project package) in `## NEEDS HUMAN`, and 063's escalation applies unchanged.

---

### User Story 2 - Sessions look where the image puts declared capabilities (Priority: P1)

An operator declares a capability in `.autonomous.toml` (say `web` with a pinned browser-automation
version). Every session that can escalate for a missing dependency is told which capabilities this image
was built with and where each one lives (the variables and paths the image advertises), so it checks
there before it concludes something is missing.

**Why this priority**: The incident's second wrong turn. Telling the session where declared tooling lives
removes the guess that produced the false "browsers missing".

**Independent Test**: Build a session prompt with a declared environment whose capabilities include `web`
and `android`. Check that the prompt names each declared capability and its advertised locations, and
names none that is not declared. Build one with no capabilities declared. Check that it carries no
capability note.

**Acceptance Scenarios**:

1. **Given** a declared environment with `web` on, **When** an `:implement` prompt is built, **Then** it
   says the web capability is present, names the browser location variable and that automatic browser
   download is off, and says the project's browser-automation package must match the declared version.
2. **Given** a declared environment with `docker` on and the container engine advertised, **When** a prompt
   is built, **Then** it says a container engine is available and how sessions reach it, consistent with
   the existing container-engine note (no duplicate, contradictory wording).
3. **Given** a declared environment with `android` on, **When** a prompt is built, **Then** it names the
   Android SDK location variables.
4. **Given** no declared environment (a host run) or one whose data is unavailable or malformed, **When** a
   prompt is built, **Then** it carries no capability note and is otherwise identical to the same prompt
   with the note feature removed. The orchestrator does not infer capabilities from the target checkout.
5. **Given** a capability that is **not** declared, **When** a session needs it, **Then** the guidance tells
   it to name it in `## NEEDS HUMAN` with the `.autonomous.toml` key that would add it, as 063 does for any
   missing dependency.

---

### User Story 3 - A `## NEEDS HUMAN` naming a declared capability is caught (Priority: P2)

A session ignores the guidance and still names, as missing, a dependency the image declares as a
capability (for example `playwright` while `web` is on). The orchestrator notices the contradiction
instead of parking the run on it as if it were real.

**Why this priority**: Prompt wording reduces the error; it cannot rule it out. This is the backstop. It is
P2 because Stories 1–2 remove the known cause.

**Independent Test**: Feed the missing-dependency classification a `## NEEDS HUMAN` block naming
`playwright` with a declared environment where `web` is on, and check the outcome matches the behaviour
chosen below. Repeat with `web` off and check 063's escalation is unchanged.

**Acceptance Scenarios**:

1. **Given** a session ends with `## NEEDS HUMAN` naming only dependencies that match declared
   capabilities, **When** the orchestrator classifies it, **Then** it escalates exactly as 063 does (never
   retried, a backlog run parks, the orchestrator does not edit or clear the section), and the escalation
   carries a **declared-capability annotation** naming each such dependency and the capability it matches,
   so the operator sees the contradiction at a glance in the rendered reason and on the Escalations view.
   Principle V is unchanged.
2. **Given** a `## NEEDS HUMAN` naming some dependencies that match declared capabilities and some that do
   not, **When** the orchestrator classifies it, **Then** it escalates as 063 does and the annotation names
   only the matching ones.
3. **Given** a `## NEEDS HUMAN` that names no declared capability (or no declared environment exists), **When**
   the orchestrator classifies it, **Then** 063's escalation applies byte-for-byte: escalate, never retried,
   park a backlog run, render `needs human — missing dependencies: …`, no annotation.

### Edge Cases

- A dependency name that matches a capability only loosely (`chromium`, `@playwright/test`, `browsers`,
  `adb`, `docker compose`): which names count as "the capability" is a fixed, documented alias list per
  capability, not a fuzzy match.
- The declared browser-automation version and the version the project's lockfile pins differ. That is a
  real mismatch: the session names it (the project must pin the declared version, or `.autonomous.toml`
  must change), and it is not a contradiction for Story 3.
- The project install needs network access to a private registry: covered by feature 060 (registry tokens
  are in the session environment). A failure there is not a missing system dependency; the session reports
  it in its own output and the phase fails or escalates by today's rules.
- A resumed session finds an earlier `## NEEDS HUMAN` naming a declared capability: the 063 resume rule
  ("check each; if every one is now present, delete the section and continue") must find it present using
  the advertised location.
- An image built before this feature (no capability data in the declared environment): no capability note,
  behaviour as in Story 2 scenario 4.
- The operator adds a capability to `.autonomous.toml` and restarts after an escalation: the saved
  escalation keeps the annotation (or its absence) it had when the session stopped.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The fixed-environment guidance MUST state that installing the project's own declared
  dependencies into the feature worktree, from the project's manifest and lockfile, is allowed and MUST
  NOT be reported as a missing dependency. This includes adding a new project package the task needs,
  provided the manifest and lockfile change is recorded in the feature branch's commits; installing a
  project package without recording it there is not allowed.
- **FR-002**: The guidance MUST keep 063's prohibitions (system packages, privileged installs, installer
  scripts, global toolchain installs) and define "the environment" as system packages, toolchains and
  declared capabilities.
- **FR-003**: When a project install fails because a system package or toolchain is absent, the guidance
  MUST tell the session to name that system dependency, not the project package.
- **FR-004**: Every session that receives the fixed-environment guidance today (`:implement`,
  `:converge`, both remediation builders) MUST also receive a capability note when the declared
  environment lists at least one capability on, and MUST NOT receive one otherwise.
- **FR-005**: The capability note MUST be derived only from the declared environment the orchestrator
  already holds for the running image (feature 054/055 data). It MUST NOT read or infer from the target
  checkout or worktree. This keeps 052's one-file rule and 066's prompt-text rules.
- **FR-006**: For each declared capability the note MUST name where the image puts it: the advertised
  variables and paths from the committed capability recipes (single source; no second copy of those values
  that can drift), plus, for `web`, that automatic browser download is off and that the project's
  browser-automation package must match the declared version.
- **FR-007**: The capability note and the existing container-engine note MUST NOT contradict each other or
  repeat the same instruction in two wordings.
- **FR-008**: The guidance MUST tell a resumed session to check a previously listed dependency at the
  advertised location before keeping it in `## NEEDS HUMAN`.
- **FR-009**: A `## NEEDS HUMAN` naming one or more dependencies that match a declared capability MUST
  escalate exactly as 063 does and MUST carry a declared-capability annotation (each matching name and its
  capability), shown in the rendered reason and on the Escalations view. Matching MUST use a fixed,
  documented alias list per capability. The orchestrator MUST NOT retry the session or edit the section.
- **FR-009a**: The annotation MUST be decided once, when the escalation is classified, from the declared
  environment the session ran under, and saved as part of the escalation reason (no new store field). Every
  surface (rendered reason, Escalations view, run report) MUST read the saved annotation and MUST NOT
  recompute it from the current declared environment.
- **FR-010**: A `## NEEDS HUMAN` naming no declared capability MUST keep 063's behaviour byte-for-byte:
  escalate, never retried, park a backlog run, same rendered reason, no annotation.
- **FR-011**: A run with no declared environment, or with no capability on, MUST produce prompts and
  outcomes identical to today's (apart from the FR-001–FR-003 wording change, which applies everywhere).
- **FR-012**: No store schema change.
- **FR-013**: The constitution MUST be amended to record the refined rule (Principle III's definition of
  the fixed environment, Principle VII for the annotation if needed). Principle V's escalation rule is not
  changed. The version bump follows the constitution's own policy.
- **FR-014**: The operator runbook MUST describe how to tell a contradicting escalation from a real one
  and how to resume it.

### Key Entities

- **Declared capability**: a capability the running image was built with (web with its pinned version,
  desktop, android, docker), as the declared environment reports it.
- **Capability location**: the variables and paths a capability recipe advertises in the image (for
  example the browser location for web, the SDK locations for android).
- **Capability alias list**: per capability, the fixed set of dependency names that mean "this
  capability" when a session names them as missing.
- **Project dependency**: a package the target project declares in its own committed manifest and
  lockfile, installed into the worktree.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Replaying the 2026-12-13 incident (fresh worktree, project e2e package not installed, web
  capability declared) with the new guidance, the session runs the browser suite and does not escalate.
- **SC-002**: Every escalation that names a declared capability carries the declared-capability
  annotation; none without one does.
- **SC-003**: For every combination of declared capabilities (none, each alone, all four), the built
  prompts name exactly the declared ones, checked by an automated test.
- **SC-004**: A run with no capability declared and no project-dependency case behaves exactly as before
  this feature in every existing escalation test (no regression in 063's suite).
- **SC-005**: An operator can tell from the escalation view alone, in under a minute, whether an
  escalation names a declared capability.

## Assumptions

- The declared environment (feature 054/055) is the orchestrator's only source of capability facts; when
  it is absent (host runs, pre-055 images) the capability note is simply omitted.
- Capability locations come from the committed recipe registry; the orchestrator gets them through a
  read the plan decides (generated data, parity test or the declared-environment JSON). Duplicating the
  values by hand without a parity guard is out of scope.
- Feature 066's harness-neutral prompt rules apply: the new text uses the harness description's tool words
  where it names tools.
- Lockfile-driven installs reach their registries today (public, or private via feature 060).
- Out of scope: auto-editing `.autonomous.toml`, adding capabilities, changing capability recipes, and
  any change to clarify's `## NEEDS HUMAN` gate.
