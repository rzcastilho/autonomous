# Contract: `[run.harness]` in `.autonomous.toml` and the run option

Validated by `scripts/target_file.py check` (host, collected with every other violation, exit 2,
closing line `nothing was started; fix .autonomous.toml and retry`) and by `RunDefaults.decode/1`
(in-container, boot). `run_defaults_parity_test` gains every case below (FR-004).

## Grammar

```toml
[run.harness]
default = "claude"          # optional; built-in default "claude"
plan = "claude"             # optional, any routable key
implement = "codex"
remediation = "claude"
auto_remediation = "claude"
describe = "claude"

[run.models]
implement = "gpt-5-codex"   # validated against run.harness.implement's description
```

Routable keys: `specify clarify plan tasks analyze implement converge describe remediation
auto_remediation`. `run-defaults --repo` JSON v1 gains `"harness": {"default": …, "<key>": …}`
only when the table is present (absent ⇒ JSON byte-identical to 065).

## Violations (path → reason)

| Case | Path | Reason text |
|---|---|---|
| unknown harness | `run.harness.<key>` / `run.harness.default` | `is not one of <names>` (names = catalog, sorted) |
| non-string value | same | `must be a string` |
| unknown key | `run.harness.<key>` | `unknown key (routable keys: specify, clarify, …, auto_remediation)` |
| `init` | `run.harness.init` | `is not routable: init runs before this file exists; use scripts/autonomous init --harness` |
| not a table | `run.harness` | `must be a table` |
| model not accepted | `run.models.<key>` | `is not accepted by harness <name> (<rule>)` where `<rule>` is `one of a, b` and/or `matching <pattern>` |
| auto-remediation model | `run.analyze.auto_remediation_model` | same, against `run.harness.auto_remediation` |

With only Claude in the catalog and no `[run.harness]`, `run.models.<key> = "haiku"` keeps today's
text `is not one of opus, sonnet` (the Claude rule renders as before).

## Run option (`run/1`, `run_spec/2`, `resume/2`, `continue_run/1`)

`harness: [default: "claude", implement: "claude"]` (keyword or string-keyed map). Same rules and
reason texts, wrapped as `{:error, {:run_harness_invalid, violations}}` before anything is created.
A `continue_run/1` refusal leaves the run parked and byte-identical (035).

## What never changes

- `target_image.py` never reads `[run]`: the image tag is unchanged by any `run.harness` edit (FR-001).
- `run.harness` adds no Compose overlay, mount or variable (066).
