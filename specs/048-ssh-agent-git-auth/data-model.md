# Data Model: Host SSH Agent and gh Login for Publishing (048)

No store change (schema stays v9). Everything below is in-memory or process
environment. Decisions are in [research.md](research.md).

## PublishEnv (captured once at VM boot)

Written by `config/runtime.exs` into `config :autonomous, :publish_env`; the four
variables are then deleted from the VM's OS environment (R1).

| Field | Source variable | Type | Notes |
|---|---|---|---|
| `ssh_auth_sock` | `SSH_AUTH_SOCK` | path \| nil | In the container: `/run/autonomous/ssh-agent.sock` when forwarded |
| `gh_config_dir` | `GH_CONFIG_DIR` | path \| nil | In the container: `/run/autonomous/gh` (read-only) when mounted; nil ⇒ gh default |
| `gh_token` | `GH_TOKEN` | string \| nil | Empty string normalised to nil |
| `github_token` | `GITHUB_TOKEN` | string \| nil | Same |

Invariant: after boot, `System.get_env/1` returns nil for all four names.

## PublishFacts (gathered at preflight, local only)

Produced by `PublishAuth.facts/1` (impure boundary); consumed by pure `assess/1` and
`push_mode/1`.

| Field | Type | Derivation |
|---|---|---|
| `agent` | `:absent \| :unreachable \| {:keys, non_neg_integer()}` | nil sock or missing socket ⇒ `:absent`; `ssh-add -l` exit 2 ⇒ `:unreachable`; exit 1 ⇒ `{:keys, 0}`; exit 0 ⇒ `{:keys, line_count}` |
| `token?` | boolean | `gh_token` or `github_token` non-nil |
| `login` | `:present \| :keyring_only \| :absent` | `gh auth token -h github.com` exit 0 ⇒ `:present`; non-zero with `hosts.yml` naming `github.com` ⇒ `:keyring_only`; else `:absent` |
| `remote_scheme` | `:ssh \| :https \| :other` | `git remote get-url <pr_remote>`: `git@…`/`ssh://…` ⇒ `:ssh`; `https://…` ⇒ `:https` |

## PushMode (pure decision)

`PublishAuth.push_mode(facts) :: :ssh | :https_token | :unavailable` — table in
research R5. `{:keys, n}` with `n ≥ 1` counts as a usable agent.

## PublishProblem (preflight refusal term)

`{:publish_credential_missing, :push | :pr, cause}`

| Credential | Cause | When |
|---|---|---|
| `:push` | `:no_agent` | agent `:absent`, no token, ssh remote |
| `:push` | `:agent_no_keys` | `{:keys, 0}`, no token, ssh remote |
| `:push` | `:agent_unreachable` | `:unreachable`, no token, ssh remote |
| `:push` | `:https_remote_no_token` | https remote, no token |
| `:pr` | `:no_login` | login `:absent`, no token |
| `:pr` | `:keyring_only` | login `:keyring_only`, no token |

`assess/1 :: :ok | {:error, [PublishProblem]}` — both credentials evaluated; all
problems returned. Appended to the existing `{:preflight, problems}` list.
Rendered by `Report.format_reason/1` (contract:
[contracts/orchestrator.md](contracts/orchestrator.md)).

## CommandEnv (pure, per orchestrator invocation)

`PublishAuth.command_env(publish_env, :git | :gh, mode)` → `{extra_args, env}`:

- `:git`, `:ssh` ⇒ args `[]`; env `SSH_AUTH_SOCK`, `GIT_SSH_COMMAND=ssh -o BatchMode=yes`, `GIT_TERMINAL_PROMPT=0`
- `:git`, `:https_token` ⇒ args `-c url.https://github.com/.pushInsteadOf=git@github.com: -c credential.helper= -c credential.https://github.com.helper=!gh auth git-credential`; env `GH_TOKEN` (from `gh_token` or `github_token`), `GIT_TERMINAL_PROMPT=0`
- `:gh` ⇒ env `GH_CONFIG_DIR` (when set), `GH_TOKEN` (when set), `GH_PROMPT_DISABLED=1`, `GH_NO_UPDATE_NOTIFIER=1`, `GH_SPINNER_DISABLED=1`

## Start-time credential report (entrypoint, not persisted)

One `publishing:` line with `ssh-agent=forwarded|absent|disabled|unusable`,
`keys=<n>`, `github-host-key=pinned`, `gh-login=present|keyring-only|absent`,
`GH_TOKEN=set|unset`; one warning line per missing piece (contract:
[contracts/entrypoint-step.md](contracts/entrypoint-step.md)).

## State transitions

None. Publishing credentials have no lifecycle in the store; a refused start
creates no run record, a refused continue leaves the parked run unchanged.
