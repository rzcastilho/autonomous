# Data Model: Run defaults in the target file

## 1. `[run]` table (target file, host side)

Declared in `.autonomous.toml`; validated by `scripts/target_file.py check`. Full grammar and rules:
[contracts/target-file-run.md](contracts/target-file-run.md).

| Key | TOML type | Rule | Maps to (app env) |
|-----|-----------|------|-------------------|
| `run.plan_stack` | array of strings | each non-blank; `[]` = no stack | `:plan_stack` |
| `run.models.<phase>` | string | phase ∈ specify, clarify, plan, tasks, analyze, implement, converge, describe; value ∈ `opus`, `sonnet` | `:models[phase]` |
| `run.analyze.auto_remediation` | boolean | — | `:auto_remediation` |
| `run.analyze.auto_remediation_threshold` | string | `Severity.parse/1` accepts | `:auto_remediation_threshold` |
| `run.analyze.auto_remediation_attempt_limit` | integer | 1..5 | `:auto_remediation_attempt_limit` |
| `run.analyze.auto_remediation_model` | string | `opus`, `sonnet` | `:auto_remediation_model` |
| `run.analyze.auto_remediation_exhaustion_policy` | string | `escalate`, `proceed` (case-insensitive) | `:auto_remediation_exhaustion_policy` |
| `run.clarify.interactive` | boolean | — | `:interactive_clarify` |
| `run.clarify.answer_timeout_s` | integer | 60..86 400 | `:clarify_answer_timeout_s` |
| `run.clarify.max_rounds` | integer | 1..5 | `:clarify_max_rounds` |
| `run.limits.phase_timeout_min` | integer | ≥ 1 | `:phase_timeout` (× 60 000 ms) |
| `run.limits.implement_chunk_timeout_per_task_min` | integer | ≥ 1 | `:implement_chunk_timeout_per_task` (× 60 000 ms) |
| `run.limits.implement_max_turns` | integer | ≥ 1 | `:implement_max_turns` |

"Integer" never accepts a TOML boolean or float. Any other key under `[run]` (including `pr_base`,
`pr_remote`) is a violation `run.<key>: unknown key`. An empty `[run]` equals no table.

## 2. `Autonomous.RunDefaults` (new, pure decode + one boot side effect)

```text
%RunDefaults{
  plan_stack: [String.t()] | nil,
  models: %{atom() => String.t()},          # only phases the file sets
  analyze: %{optional(key) => value},       # only keys the file sets, already parsed
  clarify: %{optional(key) => value},
  limits: %{optional(key) => pos_integer()} # minutes / turns as declared
}
```

- `decode(nil | "")` → `{:ok, nil}` (no snapshot; nothing applied).
- `decode(json)` → `{:ok, t()}` | `{:error, [{dotted_key, value, reason}]}` — all violations.
- `keys/0` → every dotted key in the table above (used by the parity test and `SettingSource`).
- `set?(t | nil, dotted_key)` → boolean.
- `app_env(t)` → keyword list of `{app_env_key, value}` to write (minutes → ms here).
- `boot!/0` (side effect, called once by `Application.start/2`): decode `:run_defaults_raw`, raise
  `RunDefaults.InvalidError` on error, else `Application.put_env` each entry of `app_env/1` and put the
  struct under `:run_defaults`.

## 3. Setting source

```text
source :: :run_option | :recorded | :file | :default | :live_edit
```

- Stored form (run record): `"run_option" | "recorded" | "file" | "default"` (`live_edit` never stored;
  models are not recorded).
- Rendered labels: `run option`, `recorded`, `file`, `default`, `live edit`.
- `Autonomous.SettingSource` (new, pure):
  - `capture_sources(opts, snapshot, recorded_keys)` → `%{String.t() => String.t()}` for the nine
    recorded keys: in `recorded_keys` → `"recorded"`; in `opts` → `"run_option"`; set by the snapshot →
    `"file"`; else `"default"`.
  - `config_source(key, %{snapshot:, live_edited:})` → atom, for the Configuration page (R8).

## 4. Run record: `speckit_run_settings` v11

| Attribute | Before (v10) | After (v11) |
|-----------|--------------|-------------|
| `run_key` | unchanged | unchanged |
| `settings` | `RunContext.to_map/1` | unchanged |
| `captured_at` | unchanged | unchanged |
| `sources` | — | `%{String.t() => String.t()} \| nil` (appended) |

- Migration 11: transform, every v10 row → `sources: nil`.
- `nil` reads as `"recorded"` for every key (clarification 2).
- Written by `Writer.open_run/2` (capture sources) and replaced by `Writer.record_resume_sources/2`
  on resume/continue/resume_run (record-taken keys → `"recorded"`, fell-through keys → `"file"` or
  `"default"`). `settings` is never rewritten by this feature.
- Export (`Store.Export`) carries `sources`; schema version in exports becomes 11.

Full contract: [contracts/store-schema-v11.md](contracts/store-schema-v11.md).

## 5. Live-edit tracking

- App env `:models_live_edited` — `MapSet` of phase atoms, starts empty, grows in
  `LiveConfig.dispatch({:models, …})`. Read only by `SettingSource.config_source/2`.

## 6. State transitions

None. No lifecycle status, gate or `Pipeline` change. Boot gains one refusal path
(`RunDefaults.InvalidError`) and one more retired variable (`AUTONOMOUS_PLAN_STACK`).
