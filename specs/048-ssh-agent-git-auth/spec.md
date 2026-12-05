# Feature Specification: Host SSH Agent and gh Login for Publishing

**Feature Branch**: `048-ssh-agent-git-auth`

**Created**: 2026-11-06

**Status**: Draft

**Input**: User description: "Change image to use SSH keys from local machine instead of gh_token"

## Clarifications

### Session 2026-11-06

- Q: SSH authenticates only git transport; pull requests are opened through the GitHub API. What happens to PR creation? → A: Reuse the host's GitHub CLI login (mounted read-only) for PR creation; a token in `.env` becomes an optional fallback, not a requirement.
- Q: How do host SSH keys reach the container, given agent sessions can read any file inside it? → A: Forward the host's running SSH agent. Private key material never enters the container.
- Q: Is SSH-agent forwarding plus host GitHub CLI login automatic or opt-in? → A: Automatic when detected on the host; a `--no-ssh-agent` start flag turns it off.
- Q: Do agent sessions get the forwarded SSH agent and GitHub CLI login, or only the orchestrator's own publish step? → A: Only the orchestrator. Session launch environments omit the agent-socket and CLI-config variables (a deliberate, named exception to feature 041's untouched inheritance); this is defence in depth, the container stays the boundary.
- Q: Does the `GH_TOKEN` fallback still reach agent sessions? → A: No. `GH_TOKEN` and `GITHUB_TOKEN` are removed from session launch environments too; only the orchestrator's push and PR steps use them.
- Q: What happens when publishing credentials are missing? → A: Container start only warns (it may be up for console/inspection). Every entry that starts feature work — run, continue, resume, single-spec run — refuses before any session starts when push or PR creation has no usable credential.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Push feature branches with my own SSH identity (Priority: P1)

An operator whose machine already pushes to GitHub over SSH starts the orchestrator
container. Without creating or pasting any personal access token, every feature branch the
orchestrator publishes is pushed over SSH using the keys held by the operator's local SSH
agent. The target repository's SSH remote is used as-is; nothing rewrites it to HTTPS.

**Why this priority**: Pushing is the step that fails today without a token. Removing the
need for a long-lived token stored in `.env` is the core of the request.

**Independent Test**: With a host SSH agent loaded with a key that can push to the target,
and no `GH_TOKEN` in `.env`, start the container and run a git push of a throwaway branch
from inside it. The push succeeds and no private key file exists inside the container.

**Acceptance Scenarios**:

1. **Given** a host SSH agent holding a key with push access and no token in `.env`, **When** the operator starts the container and a feature finishes, **Then** its branch is pushed over SSH and the run proceeds to PR creation.
2. **Given** the same setup, **When** anyone inside the container lists the files under the home directory or any mounted path, **Then** no private key file from the host is present.
3. **Given** a target whose `origin` is an SSH URL, **When** the container starts, **Then** git push uses that SSH URL (no HTTPS rewrite is installed).
4. **Given** the container has started, **When** the operator removes a key from the host agent or stops the agent, **Then** subsequent pushes from the container lose that access (the container holds no copy).

---

### User Story 2 - Open pull requests with my host GitHub CLI login (Priority: P1)

The operator is already logged in to the GitHub CLI on the host. The orchestrator opens each
feature's pull request with that login, read-only mounted, so no token needs to be copied
into `.env`.

**Why this priority**: Publishing is push plus PR. Without this story, User Story 1 still
leaves a token mandatory and the request is not met.

**Independent Test**: With the host logged in to the GitHub CLI and no token in `.env`,
start the container and query the CLI's auth status from inside it; it reports logged in.
Run a feature to completion and confirm the PR is created.

**Acceptance Scenarios**:

1. **Given** a host GitHub CLI login and no token in `.env`, **When** a feature is published, **Then** the PR is created with the host login.
2. **Given** a host GitHub CLI login, **When** anything inside the container tries to change that login (log in, log out, refresh), **Then** the host's login files are not modified.
3. **Given** both a host GitHub CLI login and a token in `.env`, **When** a PR is created, **Then** the token in `.env` wins (explicit configuration beats ambient login), matching how agent credentials already behave.

---

### User Story 3 - Clear start-time diagnosis of publishing credentials (Priority: P2)

At container start the operator sees, in one place, whether publishing will work: SSH agent
reachable or not, keys present or not, GitHub host identity verified, GitHub CLI login
present or not. A missing piece is a warning naming the remedy, not a silent failure later
when a feature finishes hours into a run.

**Why this priority**: Without it, a misconfigured start surfaces as `publish_failed` at the
end of the first feature, after real cost has been spent.

**Independent Test**: Start the container four ways — everything present, no SSH agent, agent
with zero keys, no GitHub CLI login and no token — and check the start output names each
missing piece and its remedy.

**Acceptance Scenarios**:

1. **Given** no SSH agent on the host, **When** the container starts, **Then** a warning states pushes over SSH will fail and names how to start/load an agent; with a token in `.env`, it states pushes fall back to HTTPS with that token.
2. **Given** an agent reachable but holding no keys, **When** the container starts, **Then** a warning says so.
3. **Given** neither a host GitHub CLI login nor a token, **When** the container starts, **Then** a warning states PR creation will fail and names both remedies.
4. **Given** everything present, **When** the container starts, **Then** no publishing warning is printed.
5. **Given** a container started with a publishing credential missing, **When** the operator starts, continues or resumes a run, or starts a single-spec run, **Then** it is refused before any session starts, the refusal names what is missing and its remedy, and no run record, worktree or cost entry is created; a parked run stays parked, unchanged.

---

### User Story 4 - Existing token setups keep working (Priority: P3)

An operator who already relies on `GH_TOKEN` in `.env` and has no SSH agent upgrades and
restarts. Publishing keeps working exactly as before.

**Why this priority**: Avoid breaking current operators (CI-like or headless hosts with no
agent), but it is a fallback, not the goal.

**Independent Test**: With `GH_TOKEN` set, no host SSH agent and no host CLI login, run a
feature to completion; push and PR both succeed as before this feature.

**Acceptance Scenarios**:

1. **Given** a token in `.env` and no SSH agent, **When** a feature is published, **Then** push goes over HTTPS with the token and the PR is created with the token, as before.
2. **Given** a token in `.env` and an SSH agent, **When** a feature is published, **Then** push goes over SSH and the PR uses the token.

---

### Edge Cases

- Host SSH agent socket exists but the container user cannot open it (ownership/permission mismatch between host user and container user): start fails loud with a message naming the mismatch, not a later push hang.
- Host is macOS/Docker Desktop, where the agent socket path differs from the host's own variable: the start path uses the platform's forwarded socket, or warns naming that it was not found.
- Container restarted after the host agent was restarted (socket path changed): the new start picks up the current socket; a stale path from the previous start is never reused.
- Target `origin` is HTTPS, not SSH: no rewrite is applied; with a token present it works as today, without one the start warning (User Story 3) covers it.
- GitHub host identity: the GitHub host key is verified against a known, pinned set; an unknown or changed host key refuses the connection rather than trusting on first use.
- Host GitHub CLI stores its token in an OS keyring rather than in its config files: the mounted login looks logged out inside the container; the start warning names this case and the token fallback.
- Non-interactive sessions: an SSH prompt (passphrase, host-key confirmation) must never block a session waiting for input; it fails immediately with a readable error.
- A target's build or tests fetch a private dependency over SSH inside a session: it fails, because sessions do not get the agent (FR-011a); the operator supplies such dependencies another way (declared volumes, vendored, or a token-based URL).
- Credential masking: the host GitHub CLI token value, when it is readable inside the container, is masked in recorded conversations the same way `GH_TOKEN` is today.
- Sibling services (console, release, engine sidecar from feature 046): the agent socket and CLI login reach exactly the services that run sessions or publish, never the engine sidecar.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The container MUST authenticate git pushes over SSH through the host's running SSH agent, forwarded into the container, automatically whenever a host agent is reachable at start — no flag required.
- **FR-001a**: Every container start command (`shell`, `console`, `release`) MUST accept `--no-ssh-agent`, which forwards neither the SSH agent nor the host GitHub CLI login; publishing then behaves exactly as before this feature (FR-010).
- **FR-002**: Host private key files MUST NOT be copied, mounted or otherwise placed inside the container or any image layer.
- **FR-003**: The start path MUST NOT install any rule rewriting SSH remotes to HTTPS when SSH publishing is available; it MAY install it only for the token fallback (FR-010).
- **FR-004**: The image MUST trust GitHub's published SSH host keys from a pinned set and MUST refuse a connection whose host key does not match; trust-on-first-use is not allowed.
- **FR-005**: SSH from inside the container MUST never prompt interactively; any condition needing input fails immediately with a readable message.
- **FR-006**: The host's GitHub CLI login MUST be made available read-only to the services that create pull requests, and nothing inside the container MAY modify the host's copy.
- **FR-007**: PR creation MUST use a token from `.env` when one is set, and otherwise the host GitHub CLI login.
- **FR-008**: The start path MUST report, once per start, the state of each publishing credential (SSH agent reachable, key count, GitHub CLI login present, token present) and MUST warn, naming the remedy, for each missing piece that would make push or PR creation fail.
- **FR-008a**: Container start MUST NOT refuse for a missing publishing credential (warning only, FR-008). Every entry that starts feature work — run, continue, resume, single-spec run — MUST refuse before any session starts when push has no usable credential (no forwarded agent with at least one key and no token) or PR creation has none (no host CLI login and no token). The check is local only (no network call); the refusal names each missing piece and its remedy, renders through the existing reason renderer, and leaves the store, worktrees and any parked run byte-identical.
- **FR-009**: When the forwarded agent socket is present but unusable by the container user, the start MUST fail with a message naming the cause.
- **FR-010**: When no SSH agent is reachable and a token is set, publishing MUST behave exactly as before this feature (HTTPS push with token, PR with token).
- **FR-011**: The agent socket and the CLI login MUST reach only services that run agent sessions or publish; the container engine sidecar MUST NOT receive them.
- **FR-011a**: Push and PR creation run by the orchestrator itself MUST use the forwarded agent and host CLI login. Every agent session (phase, implement chunk, remediation, describe) MUST be launched with these publishing credentials removed from its environment: the SSH-agent socket variable, the GitHub CLI config-location variable, `GH_TOKEN` and `GITHUB_TOKEN`. This applies whether or not `--no-ssh-agent` is set. Every other inherited variable stays as feature 041 defines it. A suite guard MUST fail if a session launch environment carries any of them.
- **FR-012**: Any GitHub CLI token value readable inside the container MUST be masked in recorded conversations like `GH_TOKEN` is today.
- **FR-013**: Container documentation, runbook, quickstart and the `.env` example MUST describe the SSH-agent + host-login setup as the primary path and the token as an optional fallback.
- **FR-014**: The container smoke checks MUST gain a check covering: agent forwarded, no private key on disk, pinned host key, no HTTPS rewrite, CLI login read-only.

### Key Entities

- **Forwarded SSH agent**: The host's running key agent, reachable from inside the container for signing only. Attributes: reachable or not, number of loaded identities.
- **Host GitHub CLI login**: The operator's existing GitHub CLI authentication, visible read-only inside the container. Attributes: present or not, logged-in account.
- **Token fallback**: The optional `GH_TOKEN` in `.env`. Takes precedence for PR creation; used for push only when no SSH agent is available.
- **Publishing credential report**: The one start-time summary of the three items above with remedies for whatever is missing.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: An operator with a working host SSH agent and host GitHub CLI login publishes a feature end to end (push + PR) with zero tokens in `.env`.
- **SC-002**: A search of the container filesystem after start finds zero host private key files.
- **SC-003**: Each of the three misconfiguration cases in User Story 3 (no agent, agent with no keys, no CLI login and no token) is reported at container start in 100% of starts, and a run started under any of them is refused with zero sessions launched and zero cost recorded.
- **SC-004**: An operator relying only on `GH_TOKEN` (no agent, no CLI login) sees no change in publishing outcome compared with the previous release.
- **SC-005**: The host GitHub CLI login files have an unchanged modification time after a full run that created pull requests.

## Assumptions

- The operator's host already pushes to GitHub over SSH and keeps keys in a running SSH agent; loading keys into the agent is the operator's job, not the orchestrator's.
- The host GitHub CLI login stores its token in its config directory (file-based). Keyring-only logins are detected and reported, not supported directly; the token fallback covers them.
- GitHub (github.com) is the only forge in scope. Other SSH hosts (GitHub Enterprise, GitLab) are out of scope for host-key pinning in this feature.
- Linux hosts are the primary platform. macOS with Docker Desktop is supported through its forwarded agent socket when present; other setups get the start warning.
- Agent sessions do not receive the agent socket or CLI config location in their environment (FR-011a), but a session that deliberately searches the container filesystem can still find the mounted socket and login files. This residual is accepted: the container is the boundary (constitution Principle III), and the exposure is strictly smaller than before, when the token sat in every session environment, because no key material is readable and SSH access ends when the host agent drops the key.
- The host GitHub CLI token, if file-based, stays readable on disk by a session that looks for it; masking (FR-012) covers it if it is echoed. The `GH_TOKEN` value, no longer in session environments, is still masked for the same reason.
- The existing smoke step that has a real session echo `$GH_TOKEN` to prove masking (feature 040 quickstart) changes meaning: the session now sees no value. That step is updated to prove absence instead.
- No orchestrator store schema change; no change to `Pipeline`, `Release` or publish-failure classification (`{:publish_failed, kind, detail}` stays).
