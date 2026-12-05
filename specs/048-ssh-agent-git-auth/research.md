# Research: Host SSH Agent and gh Login for Publishing (048)

All Technical Context unknowns are resolved below. Code facts were read from the
tree at `4e2f0d5`.

## Current state (observed)

- `scripts/container-entrypoint.sh` step 4 installs, unconditionally,
  `git config --global url."https://github.com/".pushInsteadOf git@github.com:` and,
  when `GH_TOKEN` is set, `gh auth setup-git` (global credential helper). Without a
  token it warns "publishing (push + gh pr create) will fail".
- `GH_TOKEN` reaches the container through `env_file: .env` (`compose.yaml`), so it is
  in the entrypoint's environment, the VM's environment, and every session's
  inherited environment.
- Orchestrator network git: `Worktree.push/2` (`git fetch --prune`, `git push -u`)
  through the private `git/2` helper (`System.cmd("git", ["-C", repo | args])`).
  PR creation: `PullRequest.open/2` (`System.cmd("gh", build_args(spec), cd: repo)`).
  Neither passes an `env:`; both inherit the VM environment.
- Session launch: `PhaseRequest.session_metadata/1` builds the `"claude"` `env` map
  (shell timeouts + agent-root markers + collector). `ClaudeAgentSDK.Process.build_env_vars/1`
  merges overrides into a passthrough map; an override `nil` only deletes from that
  map. The subprocess runs with `clear_env?: false`
  (`session_env_inheritance_test.exs` asserts it) through `erlexec`, so **every
  variable in the VM's OS environment reaches the session, and the SDK has no way
  to unset an inherited one** (`false` would be stringified to `"false"`).
- `CredentialMask.pairs/1` reads `GH_TOKEN`/`GITHUB_TOKEN` (and agent credentials)
  from `System.get_env/1`.
- Preflight hook points: `Autonomous.verify_target/1` (behind `preflight_stacked/1`:
  `run/1`, `continue_run/1`, `resume/2`, `resume_run/1`) and `spec_run_opts/4`
  (`run_spec/2`), both after `TargetPack.verify/2`. Both return
  `{:error, {:preflight, problems}}`, rendered by `Report.format_reason/1` one problem
  at a time. `continue_run/1` runs these checks against the still-parked run
  (feature 035), so a refusal leaves it parked and byte-identical.
- Image: Debian base already installs `openssh-client`; `gh` pinned (`GH_VERSION=2.102.0`).
- Wrapper overlays are conditional `-f` files (`compose.claude-login.yaml` for
  `--with-login`, `compose.engine.yaml` for `--docker`), and the wrapper already
  refuses to mount a missing source because Docker would create it root-owned.

## R1 — How publishing credentials are kept out of session environments (FR-011a)

**Decision**: Capture-and-remove at VM boot. `config/runtime.exs` (top level, every
env including `:test`) reads `SSH_AUTH_SOCK`, `GH_CONFIG_DIR`, `GH_TOKEN`,
`GITHUB_TOKEN` once, stores them under `config :autonomous, :publish_env` (a map;
`nil` for absent), and calls `System.delete_env/1` for each. The orchestrator's own
git/gh invocations pass them back explicitly through `System.cmd(..., env: …)`,
built by the pure `PublishAuth.command_env/2`.

**Rationale**: `runtime.exs` is evaluated before any application starts (Mix
`app.start` and release config providers alike), so the `erlexec` port program —
started by the `:erlexec` application, and the parent of every session — never
sees the four variables. Absence is then structural: no session-site code path can
leak them, the existing `clear_env?: false` inheritance stays untouched for every
other variable (feature 041 FR-014), and the mechanism is identical on the host
(`mise exec -- iex -S mix`) and in the container. The entrypoint keeps them only
for its own start-time report.

**Alternatives considered**:
- *Override them with `nil` in the session `env` map* — rejected: `nil` only deletes
  from the SDK's passthrough map; the inherited OS value survives.
- *Wrapper executable (`env -u … claude`) via `ClaudeAgentSDK.Options.executable`* —
  rejected: works, but the values still sit in the VM env and any future
  session site that bypasses the wrapper leaks them; the guard would have to
  inspect a shell script.
- *Entrypoint unsets them and writes the token to a file* — rejected: container-only
  (host dev runs still leak), and puts a secret on disk.
- *`System.delete_env/1` in `Autonomous.Application.start/2`* — rejected: too late,
  `:erlexec` has already spawned its port program with the full environment.

## R2 — Forwarding the host SSH agent (FR-001, FR-002, FR-009, edge cases)

**Decision**: The wrapper resolves the agent socket on **every** start (never cached):
1. `--no-ssh-agent` ⇒ no forwarding.
2. Docker Desktop (`docker info --format '{{.OperatingSystem}}'` contains
   `Docker Desktop`) ⇒ source `/run/host-services/ssh-auth.sock` (the platform's
   forwarded socket; the host's own `$SSH_AUTH_SOCK` path is not mountable there).
3. Otherwise `$SSH_AUTH_SOCK` when it names an existing socket (`[ -S ]`).
4. Otherwise none, with a wrapper note (the entrypoint report repeats it).

A found socket is exported as `AUTONOMOUS_SSH_AGENT_SOCK` and the overlay
`compose.ssh-agent.yaml` bind-mounts it at the fixed in-container path
`/run/autonomous/ssh-agent.sock` and sets `SSH_AUTH_SOCK` to it, for `dev`,
`console` and `release` only. No key file, no `~/.ssh` mount (FR-002).

The entrypoint probes `ssh-add -l` (exit 0 = keys, 1 = no identities, 2 = cannot
connect). Socket present but exit 2 ⇒ `die` naming the cause with the socket's
owner uid/mode versus the container uid (FR-009). Exit 1 ⇒ warning (no keys).

**Rationale**: Agent forwarding means signing happens on the host; removing a key or
stopping the agent revokes access instantly (US1 AS4). The container runs as the
host uid (`AUTONOMOUS_UID`), so on Linux the socket is normally usable; a mismatch
fails loud at start (Principle II) instead of hanging a push hours later. Resolving
per start covers "agent restarted, socket path changed".

**Alternatives considered**: mounting `~/.ssh` read-only (rejected by the
clarification — key material readable by sessions); `ssh -A` style proxying via a
socat relay (unneeded, a bind mount works for a unix socket).

## R3 — Pinned GitHub host keys, no prompts (FR-004, FR-005)

**Decision**: Commit `scripts/ssh/github_known_hosts` (and `scripts/ssh/50-autonomous.conf`; copied in the `base` stage like `scripts/android-emulator`) holding GitHub's three
published host keys (ed25519, ecdsa-sha2-nistp256, rsa) for `github.com`, copied
into the image at `/etc/ssh/github_known_hosts` (named explicitly through
`GlobalKnownHostsFile`). Add `/etc/ssh/ssh_config.d/50-autonomous.conf`:

```
Host github.com
    StrictHostKeyChecking yes
    GlobalKnownHostsFile /etc/ssh/github_known_hosts
    UserKnownHostsFile /dev/null
    UpdateHostKeys no
Host *
    BatchMode yes
```

Debian's `/etc/ssh/ssh_config` `Include`s `ssh_config.d/*.conf`, so the policy
applies to every ssh invocation in the container (orchestrator and sessions).
`BatchMode yes` turns any passphrase or host-key question into an immediate
failure (FR-005). The orchestrator additionally sets
`GIT_SSH_COMMAND="ssh -o BatchMode=yes"` and `GIT_TERMINAL_PROMPT=0` on its own
push/fetch so a host-run orchestrator never prompts either.

The pinned keys MUST be re-verified at implementation time against
`https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints`
(expected fingerprints as known at planning time — ed25519
`SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU`, ecdsa
`SHA256:p2QAMXNIC1TJYWeIOttrVc98/R1BUFWu3/LiyKgUfQM`, rsa
`SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s`), and the smoke check
compares `ssh-keygen -lf` output to that list. They are never fetched at build
time (`ssh-keyscan` at build would be trust-on-first-use).

**Rationale**: Pinning in the repo makes a key change a reviewed commit; a mismatch
refuses the connection (FR-004). GitHub Enterprise/other hosts are out of scope.

## R4 — Host GitHub CLI login, read-only (FR-006, FR-007, keyring edge case)

**Decision**: The wrapper resolves the host gh config dir as
`${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}`; when it exists and holds
`hosts.yml`, it is exported as `AUTONOMOUS_GH_CONFIG_DIR` and
`compose.gh-login.yaml` mounts it **read-only** at `/run/autonomous/gh` with
`GH_CONFIG_DIR=/run/autonomous/gh`, for `dev`/`console`/`release` only. A missing
dir adds no overlay (Docker would otherwise create a root-owned host dir).

Presence and token are probed locally with `gh auth token --hostname github.com`
(reads config/keyring only, no network). Exit non-zero while `hosts.yml` lists
`github.com` ⇒ the login is keyring-only; the report says so and names the
`GH_TOKEN` fallback.

PR creation runs `gh` with `GH_CONFIG_DIR`, plus `GH_TOKEN` when one was captured
(gh itself gives `GH_TOKEN` precedence over stored logins — FR-007), plus
`GH_PROMPT_DISABLED=1`, `GH_NO_UPDATE_NOTIFIER=1` and `GH_SPINNER_DISABLED=1` so it
never tries to write `state.yml` or prompt. The read-only mount makes FR-006 and
SC-005 structural: `gh auth login/logout/refresh` inside the container fails with
EROFS.

**Risk**: a container `gh` newer than the host's may want to migrate the config
format; on a read-only dir that fails. Mitigation: the smoke check runs
`gh auth status`/`gh auth token` against a real host login; the image pins
`GH_VERSION`, and the runbook names the fallback (`GH_TOKEN`).

**Alternatives considered**: copying `hosts.yml` into a private dir like feature 034
does for `~/.claude.json` — rejected: gh never rewrites its config concurrently
like the agent CLI does, so the tearing problem 034 solved does not exist, and a
copy puts the token on a second path.

## R5 — Per-invocation git configuration instead of global rules (FR-003, FR-010)

**Decision**: The entrypoint no longer writes any global git config. The pure
`PublishAuth.push_mode/1` chooses, from captured facts:

| SSH agent with ≥1 key | token | origin scheme | push mode |
|---|---|---|---|
| yes | any | ssh | `:ssh` — no rewrite, `SSH_AUTH_SOCK` passed |
| no | yes | ssh | `:https_token` — `-c url.https://github.com/.pushInsteadOf=git@github.com:` |
| any | yes | https | `:https_token` |
| otherwise | | | `:unavailable` |

`:https_token` adds `-c credential.helper= -c "credential.https://github.com.helper=!gh auth git-credential"`
and `GH_TOKEN` to the command env — byte-for-byte the effective behaviour of
today's `gh auth setup-git` + global rewrite (SC-004), but scoped to the
orchestrator's own `git` processes. `Worktree.git/2` gains an `env`/`-c` pass-through
used by `fetch`, `push` and `remote_head` only.

**Rationale**: Global rules apply to sessions too; per-invocation flags make the
mode an explicit, testable decision and satisfy FR-003 ("no rewrite when SSH is
available") by construction.

## R6 — Credential preflight on feature-starting entries (FR-008a)

**Decision**: New `Autonomous.PublishAuth` (boundary) with `facts/1` (impure, local
only: socket stat, `ssh-add -l` exit code, `gh auth token` exit code, captured token
presence, `git remote get-url <pr_remote>`) and pure `assess/1 → :ok |
{:error, [problem]}`, problem = `{:publish_credential_missing, :push | :pr, cause}`
with `cause ∈ :no_agent | :agent_no_keys | :agent_unreachable | :https_remote_no_token
| :no_login | :keyring_only`. Called right after `TargetPack.verify/2` in
`verify_target(false)` and `spec_run_opts/4`; problems are appended to the same
`{:preflight, problems}` list. `Report.format_reason/1` gains a clause naming the
missing piece and its remedy. Test-mode seams skip it exactly as they skip
`TargetPack.verify/2`.

**Rationale**: Same hook, same rendering, same "nothing written before refusal"
guarantee that feature 035 already proved for continue; zero sessions, zero cost
(SC-003). No network call keeps preflight fast and deterministic; a key GitHub
rejects still surfaces as `{:publish_failed, :push, …}` — classification unchanged.

## R7 — Masking (FR-012)

**Decision**: `CredentialMask.pairs/1` default source becomes a lookup that consults
the captured `:publish_env` for `GH_TOKEN`/`GITHUB_TOKEN` (no longer in
`System.get_env/1`) and adds one pair named `GH_CONFIG_DIR` for the host login
token (value from `gh auth token`, read once at recorder start, cached in
`PublishAuth`). Names stay real identifiers (Principle VII).

## R8 — Start-time report (FR-008, US3)

**Decision**: Entrypoint step `publish_credentials` (smoke hook `publish-auth`)
replaces step 4. It prints one block, e.g.

```
autonomous: publishing: ssh-agent=forwarded keys=2 github-host-key=pinned gh-login=present GH_TOKEN=unset
```

and one `warning:` line per missing piece naming the remedy (`ssh-add`, start an
agent / `--no-ssh-agent` + `GH_TOKEN`, `gh auth login` on the host, keyring-only ⇒
`GH_TOKEN`). It never refuses, except the FR-009 unusable-socket case. With
`--no-ssh-agent` it reports `ssh-agent=disabled` and behaves like today's token path.

## R9 — Engine sidecar isolation (FR-011)

**Decision**: Both overlays list only `dev`, `console`, `release`. A suite guard
(`publish_auth_compose_guard_test.exs`, sibling of `container_engine_guard_test`)
parses the overlay YAML text and fails if `engine` appears, if any `~/.ssh` or key
path is mounted, or if the gh mount lacks `:ro`.

## R10 — Constitution impact

**Decision**: PATCH 7.3.0 → 7.3.1 to Principle III adding one bullet: the host SSH
agent socket and host gh login MAY be mounted into the agent services (never the
engine sidecar, never key material); session launch environments carry no
publishing credential. No principle is relaxed; documented in Sync Impact Report.
