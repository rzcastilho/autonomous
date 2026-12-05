# Contract: Entrypoint step `publish_credentials` (048)

Replaces step 4 ("Git / gh credentials") of `scripts/container-entrypoint.sh`.
Smoke hook: `scripts/container-smoke.sh publish-auth`.

## Removed

- `git config --global url."https://github.com/".pushInsteadOf git@github.com:`
- `gh auth setup-git`
- Any write to `~/.gitconfig`.

## Probes (local only, no network)

| Probe | Command | Result |
|---|---|---|
| agent | `SSH_AUTH_SOCK` unset ⇒ `absent`; set but not `-S` ⇒ `absent`; `ssh-add -l` exit 0/1/2 | `forwarded keys=n` / `forwarded keys=0` / `unusable` |
| host key | `ssh-keygen -lf /etc/ssh/github_known_hosts` | `pinned` (always, image-provided) |
| gh login | `gh auth token --hostname github.com` | `present` / `keyring-only` (hosts.yml names github.com) / `absent` |
| token | `GH_TOKEN` or `GITHUB_TOKEN` non-empty | `set` / `unset` |

## Output

Exactly one line, always:

```
autonomous: publishing: ssh-agent=<forwarded|absent|disabled|unusable> keys=<n|-> github-host-key=pinned gh-login=<present|keyring-only|absent> GH_TOKEN=<set|unset>
```

`disabled` when started with `--no-ssh-agent` (the wrapper passes
`AUTONOMOUS_SSH_AGENT=0`). Then zero or more warnings:

| Condition | Warning (`autonomous: warning: …`) |
|---|---|
| agent absent/disabled, no token | `pushes will fail: no SSH agent forwarded; start one and ssh-add a key, or set GH_TOKEN in .env` |
| agent absent/disabled, token set | `no SSH agent; pushes fall back to HTTPS with GH_TOKEN` (informational) |
| agent keys=0, no token | `SSH agent has no keys; run ssh-add on the host, or set GH_TOKEN in .env` |
| gh-login absent, no token | `PR creation will fail: no gh login; run gh auth login on the host, or set GH_TOKEN in .env` |
| gh-login keyring-only, no token | `host gh login is in the OS keyring and not readable here; set GH_TOKEN in .env` |

All present ⇒ no warning (US3 AS4).

## Refusal

Only one: `SSH_AUTH_SOCK` names an existing socket and `ssh-add -l` exits 2 ⇒
`die` (exit 1):

```
autonomous: SSH agent socket /run/autonomous/ssh-agent.sock is not usable by uid <u> (socket owner <o>, mode <m>); fix the host socket permissions or start with --no-ssh-agent
```

## Variables

The entrypoint leaves `SSH_AUTH_SOCK`, `GH_CONFIG_DIR`, `GH_TOKEN`, `GITHUB_TOKEN`
in place for the VM; `config/runtime.exs` captures and removes them (see
[orchestrator.md](orchestrator.md)).
