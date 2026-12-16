# Feature Specification: Session environment isolation

**Feature Branch**: `068-session-env-isolation`

**Created**: 2026-12-16

**Status**: Draft

**Input**: User description: "Session environment isolation: stop orchestrator-only variables leaking into agent sessions (GitHub issue #89)." Full description, evidence and acceptance list: GitHub issue #89.

## Context

Every agent session runs in the same container as the orchestrator and inherits that container's
environment untouched; the request adds only its own overlay (shell limits, prefixed `PATH`).
The container also carries variables that exist only to run the orchestrator itself. The dev image
entrypoint exports `MIX_ENV=dev` (`MIX_ENV=test` for `dev:test`) for its own VM, and the release
start script exports `RELEASE_NODE`, `RELEASE_COOKIE` and `RELEASE_DISTRIBUTION` into the release VM.
All of them reach every session.

Observed on 2026-12-14 (guitar-ritual, dev `console`), in the environment of a session's agent
process: `MIX_ENV=dev`, `MIX_ARCHIVES=<orchestrator Elixir install>/.mix/archives`. The target is an
Elixir project that declares `preferred_envs: [precommit: :test]`. An explicitly set `MIX_ENV`
overrides that preference, so `mix precommit` compiled and tested in `dev`. The build failed on a
warning, and the session parked the run twice with a bogus
`{:needs_human, {:missing_dependencies, […, "Elixir toolchain that compiles without warnings"]}}`.

Constitution Principle III (feature 063, fixed environment) says a session's environment is exactly
what `.autonomous.toml` declares, plus the image built from it. The orchestrator's own runtime
variables are not part of that declaration.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Target sessions run in the target's own build environment (Priority: P1)

An operator runs the pipeline against an Elixir target whose tooling selects its environment per
task (for example `preferred_envs`, or aliases that depend on the environment). Every session
(phase, implement chunk, remediation, auto-remediation, PR describe, init) runs the target's
commands without the orchestrator's environment selection. The target's own defaults decide, so
the build behaves exactly as it does on a developer's machine.

**Why this priority**: This is the confirmed defect. It produces wrong builds and bogus
`needs human` escalations that park a run and need an operator, on any target sensitive to the
leaked variables.

**Independent Test**: Start a dev `console` against a fixture Elixir target with
`preferred_envs: [precommit: :test]`. Run a session that executes `mix precommit` and reports the
environment it ran in. The session reports `test`, and its agent process environment has no
`MIX_ENV`.

**Acceptance Scenarios**:

1. **Given** a dev `console` whose VM runs with `MIX_ENV=dev`, **When** any session starts for a target that declares no `MIX_ENV`, **Then** the session's agent process has no `MIX_ENV` and no `MIX_ARCHIVES`.
2. **Given** a release `console`/`release` whose VM runs with `RELEASE_NODE`, `RELEASE_COOKIE` and `RELEASE_DISTRIBUTION` set, **When** any session starts, **Then** none of the `RELEASE_*` variables is in the session's agent process environment.
3. **Given** a target with `preferred_envs: [precommit: :test]`, **When** a session runs `mix precommit`, **Then** it compiles and tests in `test`.
4. **Given** the `dev:test` container (VM with `MIX_ENV=test`), **When** the suite starts sessions through the fake agent, **Then** those sessions don't inherit `MIX_ENV` either.

---

### User Story 2 - What the target declares still wins (Priority: P1)

A target that wants a specific value for one of these variables declares it in `.autonomous.toml`
(a manager `env` entry or a `[[volume]]` `env` entry). Its sessions receive exactly the declared
value.

**Why this priority**: Isolation must not take away a declared setting. Principle III makes the
target file the single source of the session environment, so a declared value has to arrive
unchanged. Variables the target already relies on (manager env such as `HEX_HOME` pointing at a
volume, capability variables, registry token variables) must keep reaching sessions.

**Independent Test**: Declare `MIX_ENV = "test"` in a manager `env` of a fixture target. Start a
session and read the agent process environment: `MIX_ENV=test`. Repeat with `HEX_HOME` declared on
a volume: the declared path arrives.

**Acceptance Scenarios**:

1. **Given** a target that declares `MIX_ENV` in a manager or volume `env`, **When** a session starts, **Then** the session has the declared value, not the orchestrator's and not unset.
2. **Given** a target that declares any other variable (manager env, volume env, capability, registry), **When** a session starts, **Then** that variable arrives exactly as before this feature.
3. **Given** a variable inherited from the container that is neither orchestrator-only nor declared (for example `HOME`, `LANG`, `PATH` with its declared prefixes), **When** a session starts, **Then** it is inherited exactly as before.

---

### User Story 3 - A regression is caught before release (Priority: P2)

A maintainer changes the entrypoint, the image or the session request builders. If an
orchestrator-only variable can reach a session again, the default test suite fails and names the
variable and the session kind.

**Why this priority**: The leak was invisible for months because the existing guard asserts that
sessions inherit the container environment. A guard prevents a recurrence, but it doesn't fix
running targets, so it ranks after the fix.

**Independent Test**: Start the test VM with `MIX_ENV`, `MIX_ARCHIVES` and a `RELEASE_*` variable
present at VM start. Run every session request builder through the fake agent and assert that none
of these variables arrives, unless the fixture target declares it.

**Acceptance Scenarios**:

1. **Given** the guard test, **When** an orchestrator-only variable reaches the environment received by any session kind, **Then** the test fails naming the variable and the session kind.
2. **Given** the guard test with a fixture that declares `MIX_ENV`, **When** sessions start, **Then** the test expects the declared value and passes.

---

### Edge Cases

- The orchestrator VM keeps its own `MIX_ENV`/`RELEASE_*`: the control plane, remote shell (`rpc`/`remote`) and node distribution work exactly as before. Only the session's launch environment changes.
- The init session (feature 061) runs in its own one-off `init-session` container with `MIX_ENV=dev`. It is covered the same way.
- Helper commands the orchestrator runs itself (git, `gh`, the `target_*` scripts) are not agent sessions. They are out of scope and keep their current environment.
- A variable that the target declares as an empty string arrives as an empty string. It is not treated as "remove".
- If the session transport cannot remove an inherited variable through the request overlay, the session must still start with the variable absent, and must not start with the variable set to an empty string. An empty `MIX_ENV` is not the same as an unset one.
- A session that starts its own sub-shells or tools (for example `mise exec`) must not get the variable back from the orchestrator's environment.
- Variables the release start script or the Erlang start script set for the VM itself, other than `RELEASE_*`, are in scope if they are orchestrator-only. Plan research produces the definitive list (FR-002).
- The dev image's toolchain defaults (`MIX_HOME=/opt/mix`, `HEX_HOME=/opt/hex`, `MISE_*`) still reach sessions when the target doesn't declare them. This is a known, accepted gap against Principle III, left for a later feature (Clarifications).

## Clarifications

### Session 2026-12-16

- Q: Strip the dev image's toolchain defaults (`MIX_HOME`, `HEX_HOME`, `MISE_*`) too, or only the variables named in issue #89? → A: Only the issue #89 variables (`MIX_ENV`, `MIX_ARCHIVES`, `RELEASE_*` and other orchestrator VM start variables found in research). Toolchain defaults are out of scope.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Every agent session (phase, implement chunk, remediation, auto-remediation, PR describe, init) MUST start without the orchestrator-only variables defined in FR-002, unless the target file declares them.
- **FR-002**: The set of orchestrator-only variables MUST be one fixed, documented list, kept in one place and shared by every session kind. It MUST contain at least `MIX_ENV`, `MIX_ARCHIVES` and every `RELEASE_*` variable (`RELEASE_NODE`, `RELEASE_COOKIE`, `RELEASE_DISTRIBUTION` and any other the release start script exports). The list MUST NOT contain the dev image's toolchain defaults (`MIX_HOME`, `HEX_HOME`, `MISE_*`, `PATH`): they keep reaching sessions as today. Stripping them is out of scope for this feature. The definitive list is in `data-model.md` (`OrchestratorEnv list`). Besides the names above, it adds `PHX_SERVER` and the Erlang start variables `ROOTDIR`, `BINDIR`, `EMU` and `PROGNAME` (research R2).
- **FR-003**: A variable that `.autonomous.toml` declares (manager `env`, `[[volume]]` `env`, capability, registry token variable) MUST reach the session with its declared value, even when its name is on the FR-002 list.
- **FR-004**: Every inherited variable that is not on the FR-002 list MUST still reach the session unchanged. The existing inheritance behaviour (`HOME`, declared `PATH` prefixes, volume variables) is preserved.
- **FR-005**: A removed variable MUST be absent from the session's agent process environment. It MUST NOT be present with an empty value.
- **FR-006**: The orchestrator's own VM environment MUST NOT change. The control plane, node distribution, `rpc`/`remote` and the release start path behave as before.
- **FR-007**: The variables the VM already deletes at boot (publishing credentials, declared environment, run defaults; features 048, 054, 059) MUST stay deleted. This feature doesn't change that mechanism.
- **FR-008**: The default test suite MUST contain a guard that fails when any FR-002 variable present at VM start reaches the environment received by any session kind, unless the fixture target declares it. The failure MUST name the variable and the session kind.
- **FR-009**: The operator documentation (container guide, enforcement notes, runbook) MUST state that sessions do not inherit the orchestrator's runtime variables, list them, and explain how a target declares one it needs.

### Key Entities

- **Orchestrator-only variable list**: the fixed set of variable names that exist only to run the orchestrator (FR-002). One definition, read by every session request builder and by the guard test.
- **Session launch environment**: what a session's agent process actually receives. It is the container environment minus the orchestrator-only variables, plus the request overlay (shell limits, prefixed `PATH`), plus the variables the target declares.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: In a dev `console` against an Elixir target with `preferred_envs: [precommit: :test]`, `mix precommit` in a session runs in `test` on the first attempt. Zero `missing_dependencies` escalations are caused by the orchestrator's environment.
- **SC-002**: Across all six session kinds, 0 of the FR-002 variables appear in the agent process environment when the target declares none of them. This is verified both by the guard test and by reading the environment of a live session in a dev and a release container.
- **SC-003**: When the target declares one of the FR-002 variables, 100% of sessions receive the declared value.
- **SC-004**: The orchestrator VM's environment and every non-session behaviour (control plane, `rpc`, `remote`, distribution) are unchanged: the existing suite passes with no change to its expectations, except for the inheritance guard this feature extends.
- **SC-005**: A reintroduced leak (for example, a new entrypoint export of `MIX_ENV`) fails the default test suite.

## Assumptions

- The orchestrator's environment selection (`MIX_ENV`) is never meant for targets. No current target relies on inheriting it, and the one observed case was harmed by it.
- `RELEASE_COOKIE` reaching sessions is a hygiene issue, not a new trust boundary. A session runs as the same user in the same container and could read the cookie file anyway (the container is the boundary, feature 039). Removing the cookie still narrows what a session sees by default.
- The release image is built `FROM base`, so the build stage's `MIX_ENV=prod` doesn't reach it. The fix doesn't depend on that.
- Plan research decides how removal is achieved: whether the session transport can unset an inherited variable through the request overlay, or whether the launch environment needs an explicit clear or a wrapper. This spec only requires the outcome (FR-005).
- No store change and no console change are expected. Run records, reports and PR bodies don't change.
- This is a constitution-relevant change (Principle III, session environment). Expect a PATCH or MINOR amendment that clarifies "a session's environment excludes the orchestrator's runtime variables".
