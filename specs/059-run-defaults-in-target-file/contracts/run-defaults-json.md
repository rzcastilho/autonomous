# Contract: `AUTONOMOUS_RUN_DEFAULTS` JSON v1

Producer: `target_file.py run-defaults`. Carrier: env var `AUTONOMOUS_RUN_DEFAULTS` (wrapper →
compose name passthrough → container). Consumer: `config/runtime.exs` (capture into
`:run_defaults_raw`, `System.delete_env/1`, outside the `:test` gate) → `RunDefaults.boot!/0`.

## Shape

```json
{"version":1,"run":{
  "plan_stack":["..."],
  "models":{"implement":"opus"},
  "analyze":{"auto_remediation":true,"auto_remediation_threshold":"high",
             "auto_remediation_attempt_limit":2,"auto_remediation_model":"opus",
             "auto_remediation_exhaustion_policy":"escalate"},
  "clarify":{"interactive":false,"answer_timeout_s":1800,"max_rounds":3},
  "limits":{"phase_timeout_min":50,"implement_chunk_timeout_per_task_min":4,
            "implement_max_turns":200}}}
```

- Only keys the file sets appear; empty sub-tables are omitted.
- Values are the operator's TOML values unchanged (strings not lower-cased; the decoder parses them).
- Keys sorted, compact separators, one line (stable for tests).

## Decoder (`Autonomous.RunDefaults.decode/1`)

| Input | Result |
|-------|--------|
| `nil` or `""` | `{:ok, nil}` — nothing applied, every source `default` |
| invalid JSON, `version` ≠ 1, `run` not an object | `{:error, [{"run", raw, :malformed}]}` |
| unknown key at any level | violation `{"run.<path>", value, :unknown_key}` |
| value failing its rule | violation `{"run.<path>", value, reason}` (reason from the option validator, e.g. `{:invalid_attempt_limit, 0}`) |
| all valid | `{:ok, %RunDefaults{}}` |

Every violation is collected (no early stop).

## Boot

`Application.start/2` → `RunDefaults.boot!/0` before any child. On error raises
`Autonomous.RunDefaults.InvalidError`, message =

```text
autonomous: the [run] snapshot from .autonomous.toml is invalid; nothing was started
  run.analyze.auto_remediation_attempt_limit: 0 is not an integer from 1 to 5
  ...
fix .autonomous.toml and restart the container
```

rendered by `Report.format_reason({:run_defaults_invalid, violations})`.

## Retired variable

`config/runtime.exs` (non-test): `AUTONOMOUS_PLAN_STACK` set to any value (empty included) raises

```text
AUTONOMOUS_PLAN_STACK is retired (059): declare run.plan_stack in the target's .autonomous.toml.
Remove it from the environment.
```

Not added to `Report.format_reason/1` (boot-time `raise`, same as 019/039 refusals).
