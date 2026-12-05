# Contract: Wrapper flag and compose overlays (048)

## `scripts/autonomous`

```
scripts/autonomous shell|console|release --target <repo> [...existing flags] [--no-ssh-agent]
```

- `--no-ssh-agent` is accepted by `shell`, `console`, `release` only; any other
  command ⇒ `unknown option` (exit 2, usage), like `--docker`.
- Without it, on every start the wrapper resolves:

| Item | Resolution (first match) | Exported | Overlay |
|---|---|---|---|
| SSH agent socket | Docker Desktop ⇒ `/run/host-services/ssh-auth.sock`; else `$SSH_AUTH_SOCK` when `[ -S ]` | `AUTONOMOUS_SSH_AGENT_SOCK` | `compose.ssh-agent.yaml` |
| gh config dir | `${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}` when it holds `hosts.yml` | `AUTONOMOUS_GH_CONFIG_DIR` | `compose.gh-login.yaml` |

- Not found ⇒ no overlay, one `note:` line on stderr; never an error (FR-008a: start
  only warns). Nothing is cached between starts.
- With `--no-ssh-agent` neither overlay is added and neither variable is exported.

## `compose.ssh-agent.yaml`

```yaml
services:
  dev:     { volumes: &agent ["${AUTONOMOUS_SSH_AGENT_SOCK}:/run/autonomous/ssh-agent.sock"], environment: &agentenv { SSH_AUTH_SOCK: /run/autonomous/ssh-agent.sock } }
  console: { volumes: *agent, environment: *agentenv }
  release: { volumes: *agent, environment: *agentenv }
```

(Shape only; the file may use the existing anchor style.)

## `compose.gh-login.yaml`

Same three services; volume `"${AUTONOMOUS_GH_CONFIG_DIR}:/run/autonomous/gh:ro"`,
environment `GH_CONFIG_DIR: /run/autonomous/gh`.

## Invariants (guarded by `publish_auth_compose_guard_test.exs`)

1. Neither overlay names the `engine` service (FR-011).
2. The gh mount ends in `:ro` (FR-006).
3. No overlay mounts `~/.ssh`, `id_*`, or any path other than the two above (FR-002).
4. `compose.yaml`'s `x-instance` environment does not set `SSH_AUTH_SOCK` or
   `GH_CONFIG_DIR`.
