# Enforcement & containment

There is one containment behaviour (feature 039, constitution 7.0.0
Principle III, Container-Bounded Execution). Every orchestrator-driven session
gets the same full tool set; the **container is the boundary**. Two pieces
remain on the orchestrator side:

1. **Container isolation** — the supported runtime and the outer boundary
   (see below and `docs/container.md`).
2. **Per-phase session permissions** — one full set, passed on every
   `RunRequest`.

There is no third piece: the target-repo pack (marker, contract, supplied
settings) is gone. Preflight checks the Spec Kit scaffold, the constitution,
the push target and the publishing credentials (048); store capacity is checked
before a run starts (see `docs/runbook.md`, *Store capacity and pruning*).

The `strict`/`permissive` containment profiles, the `scope_guard.py`
PreToolUse hook, its in-tree deny list and its closed `sudo` grammar, and the
`AUTONOMOUS_ORCHESTRATED` / `AUTONOMOUS_CONTAINMENT_PROFILE` session markers
were removed in 039. A `containment_profile` run option, app-env key or
`AUTONOMOUS_CONTAINMENT_PROFILE` env var is refused naming the key
(`{:error, {:preflight, [{:retired_option, :containment_profile}]}}` at run
start; boot aborts for app env / env).

## Per-phase session permissions (065: permission responder)

Sessions run over ACP (`Autonomous.Harness`, `docs/harness-contract.md`). The harness request
carries no `permission_mode`, no `allowed_tools`/`disallowed_tools` and no inline `--settings`:
the provider has no equivalent for them. What replaces them, identical for every phase,
remediation, describe and init session:

- **Permission responder.** The orchestrator answers every ACP permission request itself
  (`Harness.Permission.decide/1`, `scope: :once`): approve everything except `Agent`, `Task`,
  `ScheduleWakeup` and `Monitor`, which are denied. These are headless exclusions, not
  containment: a subagent or background watcher lets the model end its turn "waiting", which ends a
  headless session (the incomplete-session gate then fails the phase), and `ScheduleWakeup` is
  meaningless in a one-shot session. Observed limit: a subagent spawn raises no permission
  request on `claude-agent-acp` 0.70.0, so the headless prompt rule stays the control there.
  An approval not answered within `approval_timeout_ms` (30 s) is denied by the harness.
- **Launch env.** The request `env` (overlay on the VM environment) carries the shell timeouts
  (`ShellTimeouts.for_deadline/1`, feature 032) and the prefixed `PATH`. Precedence against a
  target's `.claude/settings.json` `env` is not observed; the session deadline stays the hard bound.
- **No turn limit.** `implement_max_turns` is retired; a chunk is bounded by its wall-clock deadline.

The container is still the only containment. The orchestrator adds no hook or `permissions.deny` to
a target, so the operator's own **interactive** Claude Code session in a target repo is never
restricted by it.

## Container isolation (feature 031)

The orchestrator and the `claude` CLI run inside the image from `/Dockerfile`,
started by `scripts/autonomous`. Read-write mounts: the target repo and the
whole state root `~/.autonomous` (every target's worktrees, transcripts and
instance stores), both at their host paths; in the dev shape also the
orchestrator checkout (`/workspace`) and its build volumes; with
`--with-login`, the host `~/.claude` (`~/.claude.json` is mounted read-only and
copied into the container). The process runs as the
host user, never root; the image carries no `sudo`, so
system writes fail at the OS layer. This bounds blast radius to the mounted
paths. Volumes declared as `[[volume]]` in the target's `.autonomous.toml` (features 041/058, constitution
12.0.0 limit (7)) are container-engine storage with no host path and sit inside the same boundary:
mounted only into agent services, never the engine sidecar, at validated non-protected paths. Feature
058 also narrows the 052 rule that read-only commands never read the target file: `volumes` and
`reset-cache` read only its `[[volume]]` table. The retired host `volumes.toml` is never read as a
declaration; its presence only refuses a start. See
`docs/container.md` for operation.

**Starting outside the container.** `ContainerGuard.check!/0` refuses a boot
outside the image whenever `require_container` is true, so a host start only
happens where that guard was deliberately disabled (host development, tests).
In that case every run start (`run/1`, `run_spec/2`, resume, continue) logs the
multi-line `RuntimeNotice.container_warning/1` text — the run is starting
outside the container, sessions have full tool access and no in-tree deny
list, `scripts/autonomous` is the supported runtime — and **proceeds**. The
console Trigger start-confirm shows the same warning.

### Fixed environment (feature 063; agent root retired)

Agent root (feature 037: passwordless `sudo`, `AUTONOMOUS_AGENT_ROOT`, the install prompt note) is
removed. Constitution 16.0.0 (Principle III) forbids any privilege escalation in an
orchestrator-built image and any way for a session to install packages or toolchains: the environment
is what `.autonomous.toml` declares, built into the image. `--agent-root` is refused (exit 2). The
prompt note `priv/prompts/fixed_environment.md` tells `implement`, `converge` and remediation sessions
so, and to report a missing dependency as `## NEEDS HUMAN` in the feature's `spec.md`
(Principle V): the feature is escalated with the names, never retried, and the orchestrator never
edits or clears the section. The container remains the boundary. A bug fix (070) has no
`spec.md`: its `assess`, `fix` and `test` sessions get `priv/prompts/fixed_environment_bugfix.md`
and report in the attempt's `needs-human.md`.

Feature 067 narrows what "the environment" means: system packages, toolchains and declared
capabilities. The project's own dependencies are not part of it — sessions install them into the
worktree from the committed manifest and lockfile, and a new one is allowed only when recorded
there. When the image declares capabilities, the same three session kinds also get a capability
note saying where each one lives. A missing-dependency escalation that names a declared capability
carries an annotation; it is informational only and changes nothing about the escalation.

### Container engine sidecar (feature 046)

Constitution 7.3.0 amends Principle III: an **opt-in** container-engine sidecar MAY hold
elevated privileges, but (1) the agent container MUST NOT gain any privilege, capability,
device or socket mount for it, (2) the host engine's control socket MUST NEVER be mounted,
and (3) the engine sessions control MUST run unprivileged (rootless).

**Trade-off.** `compose.engine.yaml` marks the `engine` service `privileged: true` so the
rootless engine can set up user namespaces. That privilege belongs to the sidecar, not to
sessions. A session can ask the engine for a `--privileged` container or a `-v /:/host`
mount, but both resolve inside the rootless engine's own filesystem and uid mapping, so
neither reaches host disks or host root. Rootless is therefore load-bearing: a later
"simplify to rootful dind" would silently give sessions host-root reach, which is why it
is written into the constitution.

**Guard.** `container_engine_guard_test.exs` fails if any compose file or script mentions
`docker.sock`, or if `dev`, `console` or `release` gain `privileged`, `cap_add`, `devices`
or `security_opt` in `compose.engine.yaml`. Port `2375` is never published.

**Advertisement.** The entrypoint step `container_engine` exports
`AUTONOMOUS_CONTAINER_ENGINE=1` only after probing the engine; `ContainerEngine` then adds
a prompt note on `:implement`/`:converge` and runs boundary cleanup. Not advertised: zero
docker calls, zero log lines. See `docs/container.md`, `specs/046-docker-sidecar/`.

### Open gaps

- **No egress restriction (FR-029).** The container has unrestricted outbound
  network, and sessions may use `WebFetch`/`WebSearch` and network-reaching
  Bash. An egress allowlist (Anthropic API host plus whatever a feature needs)
  is not implemented; add one at the Docker/host firewall level if the run
  needs it.
- **No in-tree deny list.** Nothing inside the container stops a session from
  writing anywhere the container user can write, `git push`ing, or running
  package-manager downloads. Those effects are bounded by the mounts and the
  container.

## Publishing credentials (feature 048)

Principle III boundary: the SSH agent socket and the read-only gh login are mounted into agent
services (`dev|console|release`) only, never the engine sidecar, and never as key material. The
orchestrator captures `SSH_AUTH_SOCK`, `GH_CONFIG_DIR`, `GH_TOKEN`, `GITHUB_TOKEN` in
`config/runtime.exs` and deletes them from the VM environment, passing them back only to its own
`git`/`gh` calls (`PublishAuth.command_env/2`); session launch envs carry no publishing credential
(`session_env_inheritance_test`). Residual exposure: a session shell cannot read the variables, but
the OS-level agent socket path is reachable if a session discovers it from the mount.
See `docs/container.md`.

## Target image build (feature 053)

Principle III (constitution 10.0.0): manager `files` named by `.autonomous.toml` are build inputs,
copied verbatim and never interpreted by the orchestrator; target-declared commands run only inside
an image build, as root, with no host path, no credential and no privilege beyond the build.
Guarantees (hermetic tests in `target_image_py_test`): the `docker build` argv has no `--secret`,
`--ssh`, `--build-arg`, `--build-context`, `--network` or mount; the Dockerfile has no `# syntax=`,
`ARG` or `--mount`; the context holds the Dockerfile, the step table and the declared manager files
only, and is deleted on success, failure, SIGINT and SIGTERM; a build never removes an image.
Sessions see the manager `path` first through `SessionPath` in `PhaseRequest.session_metadata/1`
(launch env `PATH` only; `--settings` is unchanged); when neither prefix variable is set the env is
byte-identical to before. See `docs/container.md`.

## Capabilities in the target image (feature 055)

Principle III (constitution 11.0.0): `docker` and `android` capabilities are allowed from
`.autonomous.toml`, under the same boundary as 053. Recipes are committed scripts under
`scripts/capabilities/` (never read from a target), run only inside an image build, as root, with no
secret, mount or host path; the Dockerfile still has no `ARG`, `# syntax=` or `--mount`. `docker = true` adds
no privilege to agent services: the single privileged service stays the engine sidecar, started once
from the file (the `--docker` flag is retired, feature 064), and the host `docker.sock` is never mounted.
`android = true` adds only the `/dev/kvm` group and overlay. `--viewer` is refused
without `desktop = true`. Tests: `capability_recipes_test`, `container_capabilities_cli_test`,
`target_image_py_test`, `target_file_py_test`. See `docs/container.md`.

## Private registries (feature 060)

Principle III limits (5) and (8) (constitution 13.0.0): a target-declared registry token is the only
credential class a session receives besides the agent CLI's own authentication. It is delivered by name
through the Compose overlay (never in the file, never to the engine sidecar), reaches builds only as a
build secret, is masked in build output, conversations, the store (`Store.Writer`) and the console, and a
layer scan fails the build (exit 84) when a token persists in an image. The 053 "no `--secret`" guarantee
holds when no `[[registry]]` is declared. See `docs/container.md`, `docs/runbook.md`.

## Init session boundary (feature 061)

`scripts/autonomous init` runs one agent session (two at most) under the same boundary as any phase:
the permission responder (everything approved except the headless exclusions), the container as the only
containment, shell timeouts from the session deadline. What differs is what it gets and what it may leave behind (constitution 14.0.0, Principle
III): no publishing credential (the session container has the agent CLI's login and nothing for push or
`gh`), a dedicated worktree, and exactly one write, `.autonomous.toml`. The orchestrator infers nothing from
the target (`init_no_inference_guard_test`): it reads no repository file, so only the agent reads the
repository. The host verifies instead of trusting: check 1 rejects any other changed, untracked, ignored or
git-control path (including `config`, `info/attributes`, hooks), check 2 runs the normal validator, check 3
builds the image. Only then does the host commit that single path. Since feature 062 (constitution 15.0.0)
`init` then pushes that branch and opens the pull request, but only from a separate container run that starts
no session: the publishing credential never reaches the agent (`session_env_inheritance_test`). It never
force-pushes, creates no run record and never edits the operator's checkout, branch or base. See `docs/runbook.md`, `docs/container.md`.

## Target repo: no pack

**There is no target pack.** The orchestrator writes no file into a target or
its worktrees and reads one configuration file from the target (feature 052,
constitution 9.0.0): `.autonomous.toml`, from the operator's `--target` checkout
only, never from a feature worktree. A start without it is refused (exit 83)
and the orchestrator writes no configuration into a target except through an
operator-invoked `init` that proposes the file as a pull request. That file
configures the start, not sessions. Everything a session needs
travels on its own request (`PhaseRequest`):

| What | Where it comes from |
|---|---|
| permissions | the permission responder (`Harness.Permission`): approve all but `Agent Task ScheduleWakeup Monitor` |
| `BASH_DEFAULT_TIMEOUT_MS` / `BASH_MAX_TIMEOUT_MS` | `ShellTimeouts.for_deadline/1`, per session, in the request `env` (032, 065) |
| `.claude/skills/` | the target's Spec Kit skills, committed |

A settings file therefore cannot customize an orchestrator session: there is no
per-target permission setting.

Leftovers from earlier releases (a committed `.claude/autonomous-pack.json`
marker, untracked `.claude/settings.local.json` copies in worktrees, the
`info/exclude` block) are ignored and never cleaned up.

**Residual risk.** Whatever a target commits under `.claude/` travels into the
worktree and is not inspected. A target still carrying the pre-039
`scope_guard.py` hook registration or a `permissions.deny` list is no longer
refused; if the CLI honors them under `bypassPermissions`, sessions in that
target are restricted by them. Remove them from the target by hand.

### What `TargetPreflight.verify/2` checks

`verify/2` runs on **every** run, resume, continue and `run_spec/2` (there is
no `:profile` option). It requires:

1. `.claude/skills/` present — else `{:missing, ".claude/skills"}`;
2. a real constitution — present, the template marker gone, non-empty
   (`{:missing, …}`, `{:default_constitution, …}`, `{:empty_constitution, …}`);
3. the constitution committed — else `{:uncommitted, …}`;
4. with `check_remote:` (every real preflight), a push remote — else
   `{:no_remote, name}`.

Nothing else under `.claude/` is read. The facade appends the
publishing-credential problems (048) to the same list.

### Setting up a target repo

```
# 1. Bootstrap Spec Kit (creates .specify/ and .claude/skills/)
specify init . --integration claude

# 2. Write a real constitution with checkable MUSTs, then commit and push
#    (a template left by an earlier release, AUTONOMOUS_TEMPLATE-marked, is refused)
git add .specify .claude/skills && git commit -m "spec kit" && git push -u origin main

# 3. Add the target file (a start without it exits 83): an agent proposes it as a PR
scripts/autonomous init --target /path/to/target/repo

# 4. Preflight (fails while the template constitution marker is present, or if
#    the constitution is uncommitted / skills missing)
Autonomous.TargetPreflight.verify("/path/to/target/repo")  # => :ok
```

There is no install step: `TargetPack.install/2` (the module is now `TargetPreflight`) and the `priv/target_pack/`
templates are gone. For sessions you drive yourself in the target checkout,
configure Claude Code the usual way; the orchestrator neither needs nor reads it.

## Upgrading Spec Kit in a target

Spec Kit ships weekly and its files live under `.specify/` and `.claude/`. To
upgrade without losing the constitution:

1. **Back up the constitution** — `cp .specify/memory/constitution.md /tmp`.
   **Never** run `specify init --force` (it overwrites the constitution, §4.3).
2. Run `specify self upgrade` (or re-init **without** `--force`).
3. **Re-diff `.claude/`**: confirm `.claude/skills/` is intact and that Spec Kit
   did not add a `permissions.deny` or hook to a tracked `settings.json`
   (preflight does not check this; see *Residual risk*). Commit the result.
4. Re-run `TargetPreflight.verify/1` and diff `constitution.md` against the backup.
5. `specify self check` to confirm the CLI version, and record the tag in
   `config.exs` (`:speckit_version`).

## Session environment isolation (068)

A session's launch environment is the container environment minus the orchestrator-only list
(`MIX_ENV`, `MIX_ARCHIVES`, `PHX_SERVER`, `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME` and every `RELEASE_*` variable), unless the target declares the name (manager or volume `env`). Enforced in
`PhaseRequest.session_env/1` through `SessionEnv.overlay/2` for every session kind; guarded by
`session_env_isolation_test`. Out of scope (follow-up): `AUTONOMOUS_*` variables and toolchain
defaults. See `docs/container.md`.
