# Quickstart / Validation: Host SSH Agent and gh Login (048)

Contracts: [wrapper-and-compose](contracts/wrapper-and-compose.md),
[entrypoint-step](contracts/entrypoint-step.md),
[orchestrator](contracts/orchestrator.md). Model: [data-model](data-model.md).

## Prerequisites

- Linux host, Docker Compose v2, image rebuilt: `scripts/autonomous build`.
- Host SSH agent with a key that can push to a throwaway GitHub repo
  (`ssh-add -l` lists it; `ssh -T git@github.com` greets you).
- Host gh logged in, file-based (`gh auth status` OK; `~/.config/gh/hosts.yml`
  contains `oauth_token`).
- A sandbox target repo whose `origin` is `git@github.com:<you>/<sandbox>.git`.
- `.env` with agent credentials and **no** `GH_TOKEN`.

## 1. Hermetic suite

```bash
mise exec -- mix test test/autonomous/publish_auth_test.exs \
  test/autonomous/publish_env_capture_test.exs \
  test/autonomous/session_env_inheritance_test.exs \
  test/autonomous/publish_auth_compose_guard_test.exs \
  test/autonomous/credential_mask_test.exs test/autonomous/report_test.exs
mise exec -- mix test
```

Expect: `assess/1` table cases, `push_mode/1` table, `command_env/3` argv/env,
renderer strings, boot capture removes all four names, launch env carries none,
overlays never name `engine`, gh mount `:ro`. Full suite green, no warnings.

## 2. Start-time report (US3)

```bash
scripts/autonomous shell --target ../sandbox          # all present
```
Expect one `publishing: ssh-agent=forwarded keys=1 github-host-key=pinned gh-login=present GH_TOKEN=unset` line and no publishing warning.

Repeat with: `SSH_AUTH_SOCK= scripts/autonomous shell …` (no agent), an empty agent
(`ssh-agent -s` fresh, no `ssh-add`), `GH_CONFIG_DIR=/nonexistent` and no token,
and `--no-ssh-agent`. Each prints the warning from the contract table; none refuses.

## 3. Smoke (FR-014)

```bash
scripts/container-smoke.sh publish-auth
```

Checks: socket forwarded and `ssh-add -l` works inside; no private key file
(`find / -xdev \( -name 'id_*' ! -name '*.pub' \) -o -name '*.pem'` empty, plus
`grep -rl 'PRIVATE KEY' $HOME /run/autonomous` empty); `ssh-keygen -lf
/etc/ssh/github_known_hosts` matches the three pinned fingerprints; a bogus
known-host entry makes `ssh -T git@github.com` fail without prompting;
`git config --global --get-regexp url` is empty; `touch /run/autonomous/gh/x` fails
(EROFS); host `hosts.yml` mtime unchanged; `engine` service (with `--docker`) has
no `/run/autonomous` mounts. Also re-run `scripts/container-smoke.sh secrets` and
`conversation` (the latter now proves `$GH_TOKEN` is empty inside a session).

## 4. End-to-end publish (US1, US2, SC-001, SC-005)

Inside the shell started in step 2:

```elixir
Autonomous.run_spec("Add a HELLO.md file with one line")
```

Expect: feature reaches `:done`, branch pushed over SSH, PR URL recorded, no token
anywhere. On the host: `stat -c %Y ~/.config/gh/hosts.yml` unchanged.

## 5. Session isolation (FR-011a)

In the sandbox run's transcript for any phase, ask the session (via a remediation
prompt) to run `env | grep -E 'SSH_AUTH_SOCK|GH_CONFIG_DIR|GH_TOKEN|GITHUB_TOKEN'`;
expect no output. `git push` from a session fails (no agent, no helper).

## 6. Refusal before work (FR-008a, SC-003)

Start with `--no-ssh-agent` and no `GH_TOKEN`, then:

```elixir
Autonomous.run()             # and run_spec/2, resume/2, continue_run/1 on a parked run
```

Expect `{:error, {:preflight, [{:publish_credential_missing, :push, :no_agent}, …]}}`,
rendered by `Report.format_reason/1` naming the remedy; no new run record, no
worktree, no cost entry; a parked run is still `:parked` and byte-identical.

## 7. Token fallback (US4, SC-004)

`.env` with `GH_TOKEN`, start with `--no-ssh-agent`, repeat step 4. Expect HTTPS
push with the token and PR created — same outcome as before 048. With agent +
token: push over SSH, PR with the token.

## 8. Agent revocation (US1 AS4)

After step 4, `ssh-add -D` on the host; a new `run_spec/2` is refused at preflight
(`:agent_no_keys`), proving the container holds no key copy.
