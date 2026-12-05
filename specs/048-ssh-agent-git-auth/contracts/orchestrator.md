# Contract: Orchestrator publishing credentials (048)

## Boot capture (`config/runtime.exs`, every env)

```elixir
publish_env = Map.new(~w(SSH_AUTH_SOCK GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN), fn name ->
  value = System.get_env(name); System.delete_env(name)
  {name, if(value in [nil, ""], do: nil, else: value)}
end)
config :autonomous, :publish_env, publish_env
```

Runs outside the `config_env() != :test` block, before any application starts.

## `Autonomous.PublishAuth`

| Function | Purity | Contract |
|---|---|---|
| `publish_env/0` | reads app env | `%{String.t() => String.t() \| nil}` |
| `facts(opts)` | impure, local | `%{agent:, token?:, login:, remote_scheme:}` (see data-model); `opts[:repo]`, `opts[:remote]` |
| `assess(facts)` | pure | `:ok \| {:error, [{:publish_credential_missing, :push \| :pr, cause}]}` |
| `push_mode(facts)` | pure | `:ssh \| :https_token \| :unavailable` |
| `command_env(publish_env, :git \| :gh, mode)` | pure | `{[String.t()], [{String.t(), String.t()}]}` |
| `preflight(repo, remote)` | impure | `facts/1 \|> assess/1` |
| `mask_pairs/0` | impure, cached | `[{name, value}]` for `GH_TOKEN`, `GITHUB_TOKEN`, `GH_CONFIG_DIR` (host login token) |

## Preflight

Called in `Autonomous.verify_target(false)` and `spec_run_opts/4` after
`TargetPack.verify/2`:

```
{:error, {:preflight, pack_problems ++ publish_problems}}
```

Covers `run/1`, `continue_run/1`, `resume/2`, `resume_run/1`, `run_spec/2` and the
console Trigger/Continue/Resume paths (they call the same facade). Refusal happens
before any store write, worktree, cost entry or session (FR-008a). Seam-injected
(test-mode) calls skip it, as they skip `TargetPack.verify/2`.

## `Report.format_reason/1`

| Term | Text |
|---|---|
| `{:publish_credential_missing, :push, :no_agent}` | `push has no credential: no SSH agent forwarded (start an agent and ssh-add a key on the host, or set GH_TOKEN in .env)` |
| `{…, :push, :agent_no_keys}` | `push has no credential: the SSH agent holds no keys (ssh-add on the host, or set GH_TOKEN in .env)` |
| `{…, :push, :agent_unreachable}` | `push has no credential: the SSH agent socket is not reachable (restart the container, or set GH_TOKEN in .env)` |
| `{…, :push, :https_remote_no_token}` | `push has no credential: the pr_remote URL is HTTPS and GH_TOKEN is unset (set GH_TOKEN in .env, or switch the remote to SSH)` |
| `{…, :pr, :no_login}` | `PR creation has no credential: no gh login (gh auth login on the host, or set GH_TOKEN in .env)` |
| `{…, :pr, :keyring_only}` | `PR creation has no credential: the host gh login is in the OS keyring (set GH_TOKEN in .env)` |

The term stays a 3-tuple; the renderer names the config key `pr_remote`
(Principle VII: real identifiers) rather than embedding the URL.

## Orchestrator git/gh invocations

- `Worktree.push/2` (`fetch`, `remote_head`, `push`) computes `push_mode` from
  `facts` and runs `git` with `command_env(:git, mode)` args prepended after `-C repo`
  and env passed to `System.cmd/3`.
- `PullRequest.open/2` runs `gh` with `command_env(:gh, _)` env.
- Publish failure classification is unchanged: `{:publish_failed, kind, detail}`.

## Session launch environment (FR-011a)

- No request builder (`PhaseRequest.build/3`, `build_remediation/3`, describe,
  chunk) sets any of the four names.
- The VM OS environment holds none of them after boot, so
  `ClaudeAgentSDK.Process.__env_vars__/1` output and the inherited environment
  never carry them.
- `session_env_inheritance_test.exs` keeps asserting `clear_env? == false` and gains
  an assertion that none of the four names appear in the launch env; a new
  `publish_env_capture_test.exs` asserts the boot capture removes them from
  `System.get_env/0` while keeping the values in `:publish_env`.

## Masking

`CredentialMask.pairs/0` default = agent credentials from `System.get_env/1` ++
`PublishAuth.mask_pairs/0`. Names: `GH_TOKEN`, `GITHUB_TOKEN`, `GH_CONFIG_DIR`.
