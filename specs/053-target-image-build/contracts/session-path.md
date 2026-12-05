# Contract: session `PATH` prefix (FR-011, amended)

## `Autonomous.SessionPath.prefixed/1` (pure)

```elixir
@spec prefixed(%{optional(String.t()) => String.t() | nil}) :: String.t() | nil
```

| Input | Result |
|---|---|
| `AUTONOMOUS_VOLUME_PATH` and `AUTONOMOUS_TARGET_PATH` both unset or empty | `nil` |
| otherwise | `volume dirs ++ target dirs ++ PATH dirs`, colon-joined, empty entries dropped, first occurrence of each dir kept |

Examples:

| VOLUME | TARGET | PATH | Result |
|---|---|---|---|
| — | — | `/app/erts/bin:/usr/bin` | `nil` |
| — | `/opt/m/shims` | `/app/erts/bin:/usr/bin` | `/opt/m/shims:/app/erts/bin:/usr/bin` |
| `/v/go/bin` | `/opt/m/shims` | `/v/go/bin:/opt/m/shims:/usr/bin` | `/v/go/bin:/opt/m/shims:/usr/bin` |

## `PhaseRequest` launch env

`session_metadata/1` reads the three variables from `System.get_env/1`. When
`prefixed/1` returns a string, it adds `"PATH" => string` to the `"claude"` `:env` map.
When it returns `nil`, the map is byte-identical to today's. This applies to every builder:
phase, implement chunk, remediation, auto-remediation and describe.

`settings` (the inline `--settings` JSON) is unchanged: `PATH` does not go there.

## Entrypoint

New first step `target_path_strip` (smoke hook `target-path`), ahead of
`account_identity`: when `AUTONOMOUS_TARGET_PATH` is non-empty, remove each of its
directories from `PATH` (first match only, order of the rest kept). Every later step and
`vm_exec` inherit the cleaned `PATH`, so entrypoint helpers (`python3`, `node`, `git`, `gh`,
`mise`) and the VM run on the base toolchain. `vm_exec` keeps the feature-041 volume
re-prepend. When `AUTONOMOUS_TARGET_PATH` is empty: no-op, environment byte-identical.
`docker exec` shells do not pass through the entrypoint and keep the image `PATH`.

Manager `env` is not stripped. In the dev shape, the orchestrator's own `mise exec` can
read a manager's `MISE_*` variables; this is a documented dev-shape limit
(`docs/container.md`).

## Tests

- `session_path_test.exs`: the table above, deduplication, empty segments.
- `session_env_inheritance_test.exs`: the existing assertions hold when neither variable is
  set. New: with `AUTONOMOUS_TARGET_PATH` set, every builder's launch env `PATH` starts with
  the target dirs, and `ClaudeAgentSDK.Process.__env_vars__/1` passes that `PATH` to the CLI.
