# Feature Specification: Private registries

**Feature Branch**: `060-private-registries` (stacked on `059-run-defaults-in-target-file`)

**Created**: 2026-11-25

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/003-target-settings/003-private-registries.md, stack the branch over the current one" — a target whose toolchains or dependencies come from a private package registry can be built and run, with the registry declared in the tracked file and its token kept out of every file, image and record.

## Clarifications

### Session 2026-11-25

- Q: How should a manager or setup command read a registry's token during the image build? → A: As the environment variable `AUTONOMOUS_REGISTRY_TOKEN_<NAME>`, present only while each manager/setup step runs (build secret exported to the step's environment), so the same command line works at build and session time.
- Q: Should a registry `url` that contains embedded credentials be refused at validation? → A: Yes. A `url` with a userinfo part (`user@` or `user:pass@`) is a violation naming the entry and `url`; query strings and fragments are allowed.
- Q: Which agent sessions receive the registry tokens? → A: Every agent session — all phases, implement chunks, auto-remediation, remediation and PR describe — with no per-phase filter.
- Q: Should a start be refused when a declared registry's token is shorter than 8 characters (the credential mask's minimum)? → A: Yes. The start is refused naming the variable and the 8-character minimum, in the same single refusal as unset variables.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Declare a registry without declaring its secret (Priority: P1)

An operator adds a `[[registry]]` entry to the target's `.autonomous.toml` with a `name`, an `ecosystem`, a `url` and, optionally, a `scope`. The entry says where the registry is and what kind it is; it never says how to authenticate. The token for a registry named `internal-npm` is read from the host variable `AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM`: the name upper-cased, each `-` replaced by `_`.

**Why this priority**: This is the declaration every other story depends on. Because the file is tracked and reviewed with the code, it must be safe to commit: a credential key in it is refused as unknown, so a secret cannot reach version control through the file.

**Independent Test**: Add a valid `[[registry]]` entry to a target file and check the file validates. Add `token = "x"` or `token_env = "X"` to the entry and check validation refuses it as an unknown key naming that key.

**Acceptance Scenarios**:

1. **Given** a file with a registry entry holding `name`, `ecosystem` and `url`, **When** the file is validated, **Then** it is accepted; an entry that also holds `scope` is accepted.
2. **Given** an entry with a `token`, `token_env` or any other key outside `name`, `ecosystem`, `url` and `scope`, **When** the file is validated, **Then** validation refuses it as an unknown key, naming the key.
3. **Given** two entries with the same `name`, or a `name` outside lowercase letters, digits and hyphens, **When** the file is validated, **Then** each is a violation naming its entry and key.
4. **Given** an entry whose `url` carries credentials (`https://user:pass@host/...` or `https://user@host/...`), **When** the file is validated, **Then** it is a violation naming the entry and `url`.
5. **Given** an entry missing `name`, `ecosystem` or `url`, or with a value of the wrong type, **When** the file is validated, **Then** each is a violation naming its key, reported with the file's other violations in the one block they share.
6. **Given** a registry named `internal-npm`, **When** the token variable is derived, **Then** it is `AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM`.

---

### User Story 2 - A missing token refuses the start before any build (Priority: P1)

An operator starts a target whose file declares a registry, but the host variable for that registry's token is unset. The start is refused before any build, naming the variable, and nothing is built or created.

**Why this priority**: A build that needs a token and does not have one fails minutes in, with an error from the package manager that does not name the cause. Refusing at the start names the exact variable to set, while it is still free to fix.

**Independent Test**: Declare registry `internal-npm`, leave `AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM` unset, start, and check the start is refused naming that variable, with no image built and no container, network or volume created.

**Acceptance Scenarios**:

1. **Given** a file that declares `internal-npm` and the variable unset, **When** the target starts, **Then** the start is refused, the message names `AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM`, and nothing is built or created.
2. **Given** several declared registries with several variables unset, **When** the target starts, **Then** one refusal names every unset variable.
3. **Given** a declared registry whose variable holds fewer than 8 characters, **When** the target starts, **Then** the start is refused in the same refusal, naming the variable and the 8-character minimum and never showing the value.
4. **Given** every declared registry's variable is set to a value of at least 8 characters, **When** the target starts, **Then** the start proceeds.
5. **Given** a file that declares no registry, **When** the target starts, **Then** no registry variable is read and the start is unchanged.

---

### User Story 3 - Build a target image that installs from a private registry (Priority: P1)

An operator's manager `run` command (or a setup command) installs a package from the private registry during the target image build. The build succeeds using the token, and the token is written to no image layer and appears in no build output, including the output shown when a build fails.

**Why this priority**: This is the reason for the feature. A private-registry target cannot get its toolchains or dependencies today. It must work without the token ever being baked into an image that is kept on disk or shown on a terminal.

**Independent Test**: With a registry declared and its variable set, build a target image whose manager `run` command installs a package from that registry. Check the build succeeds, the token appears in no layer of the image, and, for a build forced to fail, the token appears nowhere in the failure output.

**Acceptance Scenarios**:

1. **Given** a declared registry with its variable set and a manager `run` command that installs a package from it, **When** the image builds, **Then** the build succeeds.
2. **Given** a successful build, **When** every layer of the resulting image is inspected, **Then** the token appears in none of them.
3. **Given** a build that fails while a token is available, **When** the failure is shown, **Then** the build output and the log written for the build contain no token.
4. **Given** manager and setup commands during the build, **When** they need a registry's token, **Then** the token is available to them as the variable `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` for the duration of that step only, delivered as a build secret addressed by the registry's name.
5. **Given** a declared registry, **When** the orchestrator is asked to configure the package manager, **Then** it does not: the manager, setup and session commands use the token themselves (scope boundary).

---

### User Story 4 - Sessions can install dependencies from the registry (Priority: P2)

An agent session installs a project's dependencies from the same private registry. The tokens are delivered to agent sessions under the same variable names, and the existing credential mask covers them wherever a session's activity is recorded.

**Why this priority**: Without the tokens a session cannot run its own install, so a private-registry target could be built but not worked on. It ranks below the build because the build comes first in time.

**Independent Test**: Run a session in a container started with a declared registry's variable set, have it print its environment, and check the variable is present for the session and that the recorded conversation shows the token masked.

**Acceptance Scenarios**:

1. **Given** a declared registry with its variable set, **When** any agent session starts (any phase, implement chunk, remediation or PR describe), **Then** the session's environment holds the token under the same variable name.
2. **Given** a session that prints its environment, **When** its conversation is recorded, **Then** the recorded conversation shows the token masked and never in clear.
3. **Given** a token delivered to a session, **When** the conversation file, the transcripts, the store and the console are inspected, **Then** the token appears in none of them in clear.
4. **Given** a target with no declared registry, **When** a session starts, **Then** its environment is byte-identical to today's.

---

### User Story 5 - Tokens stay out of everything else (Priority: P2)

The token never reaches the engine sidecar, and no operator surface shows more than a registry's name, ecosystem and URL.

**Why this priority**: The sidecar runs privileged and starts containers on behalf of the target's own build and tests, so a secret there is reachable by whatever those containers run. The Configuration page is read over shoulders and in screenshots.

**Independent Test**: Start with `docker = true` and a declared registry; inspect the sidecar's environment and check it holds no token. Open the Configuration page and check it lists each registry by name, ecosystem and URL only.

**Acceptance Scenarios**:

1. **Given** the engine sidecar is running, **When** its environment is inspected, **Then** it contains no registry token.
2. **Given** declared registries, **When** the Configuration page renders, **Then** it lists each by name, ecosystem and URL, and shows no token, no variable value and no scope-less credential hint.
3. **Given** a change to `[[registry]]` only, **When** the target starts, **Then** the target image hash is unchanged and the image is reused.

---

### Edge Cases

- A token variable is set but empty: it counts as unset, and the start is refused naming it.
- The variable name derivation cannot collide: names allow only lowercase letters, digits and hyphens, so replacing `-` with `_` is one-to-one.
- A registry is declared but no manager or setup command uses it: the start still requires its variable, because the file declares the registry and sessions receive the token.
- A token shorter than the credential mask's minimum length (8 characters) is not masked by value; the start refuses it, naming the variable and the minimum, in the same refusal as unset variables (FR-006).
- The token value contains characters that are special to a shell: it is delivered as a secret, not interpolated into a command line or an image instruction.
- A token is set for a registry the file does not declare: it is ignored; it is neither delivered to a build or session nor masked as a registry token.
- The file's registry declaration changes while the container runs: sessions keep the declaration and tokens captured at start; the change applies after a restart, as for the rest of the file.
- A manager `run` command echoes the token itself: the build output must not show it (the masking of build output covers the failure case, not only the success case).
- A build that is reused (same hash) never needed the token; the start still requires the variable, so a later rebuild is not the first time the gap is found.
- Commands that never read the file (`build`, `stop`, `port`, `viewer`, `remote`, `rpc`, `test`, and the `volumes` and `reset-cache` reads of the `[[volume]]` table only) read no registry variable.
- Publishing credentials (the SSH agent, the host `gh` login, `GH_TOKEN`) remain withheld from sessions. Apart from the agent CLI's own authentication (`CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`), registry tokens are the only credential class sessions receive.
- A session writes a token into a file of its worktree (for example a project `.npmrc` holding the value instead of a reference to the variable), and the file is committed and pushed with the feature branch. This slice does not detect it: the image layer check covers the target image only. The runbook tells operators to reference the variable, never its value, and names this path as a known limit; a pre-push scan of the feature branch is out of scope.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The target file MUST accept `[[registry]]` entries with the keys `name`, `ecosystem`, `url` and an optional `scope`. `name`, `ecosystem` and `url` are required.
- **FR-002**: `name` MUST consist of lowercase letters, digits and hyphens, and MUST be unique across the file's registry entries.
- **FR-002a**: `url` MUST NOT carry a userinfo part (`user@` or `user:pass@`); such a `url` MUST be a violation naming the entry and `url`. A query string or fragment is allowed.
- **FR-003**: A registry entry MUST NOT declare a credential. A key such as `token` or `token_env`, or any other key outside FR-001, MUST be a violation naming the key as unknown.
- **FR-004**: Validation MUST report every registry violation together with the file's other violations, each naming its entry and key, in the same single block and with the same closing line, and MUST create nothing.
- **FR-005**: The token for a registry named `<name>` MUST come from the host variable `AUTONOMOUS_REGISTRY_TOKEN_<NAME>`, with the name upper-cased and `-` replaced by `_`.
- **FR-006**: When a declared registry's variable is unset (or empty), or holds a value shorter than 8 characters (the credential mask's minimum), the start MUST be refused before any build, naming the variable (and, for a short value, the 8-character minimum, never the value). One refusal MUST name every such variable. No image, container, network or volume MUST be created.
- **FR-007**: During the target image build, each declared registry's token MUST be available to manager and setup commands as the environment variable `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` (the same name sessions receive), set only for the duration of each manager or setup step from a build secret addressed by the registry's name. No other build step sees it.
- **FR-008**: A token MUST be written to no image layer and to no build output, including the output shown when a build fails and the log kept for the build.
- **FR-009**: Changing only `[[registry]]` MUST NOT change the target image hash; the image is reused.
- **FR-010**: Tokens MUST NOT reach the engine sidecar.
- **FR-011**: Tokens MUST be delivered to every agent session (every phase, implement chunk, auto-remediation, remediation and PR describe session; no per-phase filter) under the same variable names, and no other service of the stack except the orchestrator process that launches sessions MUST receive them.
- **FR-012**: The existing credential mask MUST cover the registry tokens, so a token appears masked in conversation files, transcripts, the store and the console. In the store this covers every record that can hold session-derived text (attempts, transcripts, escalations, terminal reasons, clarify rounds), not only phase attempts.
- **FR-013**: The Configuration page MUST list declared registries by name, ecosystem and URL only. It MUST show no token and no token value.
- **FR-014**: The orchestrator MUST NOT write registry configuration files for any ecosystem and MUST NOT configure a package manager. Manager, setup and session commands use the token themselves.
- **FR-015**: A target file with no `[[registry]]` entry MUST behave byte-identically to today for validation, start, build and sessions.
- **FR-016**: Refusals from this feature MUST be rendered like every other refusal reason, naming the variable or key and what to do.
- **FR-017**: The registry token variables MUST NOT appear in the declared-environment data handed to the orchestrator or in any other data the orchestrator receives about the file, beyond the registry's name, ecosystem and URL.

### Key Entities

- **Registry declaration**: A `[[registry]]` entry of the target file: `name`, `ecosystem`, `url`, optional `scope`. Carries no credential.
- **Registry token**: The secret for one declared registry, read from `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` on the host. Lives only in the host environment, in build secrets during the image build, and in agent session environments.
- **Token variable**: The host variable name derived from a registry's `name` (upper-cased, `-` replaced by `_`). The only link between a declaration and its secret.
- **Build secret**: A token made available to build commands for the duration of the build, addressed by the registry's name, never stored in a layer.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A target that installs toolchains and dependencies from a private registry builds and runs with the registry declared in the tracked file and no secret in any tracked file.
- **SC-002**: A declared registry whose token variable is unset is refused at start in 100% of tested cases, naming every unset variable, with nothing built or created.
- **SC-003**: After a successful build with a token available, the token appears in 0 layers of the image, and after a failed build it appears in 0 lines of the shown output and the kept log.
- **SC-004**: A session that prints its environment shows the token masked in 100% of recorded conversations; the token appears in clear in 0 conversation files, transcripts, store records and console views.
- **SC-005**: The engine sidecar's environment holds 0 registry tokens in every start that declares a registry.
- **SC-006**: An edit confined to `[[registry]]` produces no image rebuild.
- **SC-007**: A start of a target with no `[[registry]]` entry is byte-identical to a start before this change.

## Assumptions

- The file, its validation, its start refusal, the target image build and the declared-environment view already exist (specs 052–054); this slice adds one table to what they handle.
- `ecosystem` is a label for the operator and the agent (for example `npm`, `maven`, `pip`) with the same grammar as `name`; the orchestrator attaches no behavior to it and keeps no list of known ecosystems.
- `url` is an absolute `http` or `https` URL without a userinfo part (FR-002a); `scope` is a non-empty string whose meaning depends on the ecosystem and is not interpreted by the orchestrator.
- The token is a single-line value; an empty value counts as unset.
- A token shorter than the credential mask's minimum length (8 characters) cannot be masked by exact match; the start refuses it (FR-006) rather than deliver a secret that would appear in clear in a record.
- Delivery of tokens to sessions follows the recommendation of the source (decision O3 of the macro specification), which differs from publishing credentials: sessions need the token to install dependencies, while publishing credentials never reach a session. Apart from the agent CLI's own authentication, registry tokens are the only credential class a session receives; this slice does not change what sessions receive otherwise.
- "Registry" in this feature means a **package registry** (npm, Maven, PyPI, …). It is distinct from the **image registry** of spec 049 (`AUTONOMOUS_REGISTRY`, `docker pull` with the operator's own `docker login`), whose credentials the wrapper still never reads or passes. Docs and comments name the two explicitly.
- Build output masking covers the failure output shown to the operator and the log kept for the build; it does not depend on the manager's command being well behaved.
- The `[[registry]]` table never enters the image hash, as `[run]` and `[[volume]]` do not.
- Only the operator's checkout is read for the file, as for the rest of it (spec 052); a session's edit of the file in a worktree has no effect on the running container.
- There is no store change: tokens are never recorded, and the registry declaration lives in the file, not in the run record.
- The constitution amendment ships in this slice, before any code that depends on it: constitution 12.0.1 Principle III limit (5) says declared build commands run "with no credential", which FR-007 and FR-011 contradict. Constitution 13.0.0 (MAJOR) amends limit (5) to allow a declared registry's token as a per-step build secret verified absent from every layer, and adds limit (8) defining `[[registry]]`. Docs for the new variables ship in this slice too.
