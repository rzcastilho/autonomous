# Contract: store schema v11 — `speckit_run_settings.sources`

## Change

`speckit_run_settings` attributes: `[:run_key, :settings, :captured_at]` →
`[:run_key, :settings, :captured_at, :sources]`. `Migrations.current_version/0` → 11.

## Migration 11

- Kind: plain transform (append), pinned attribute list (like 9 and 10).
- Every v10 row → `sources: nil`. No row dropped or rewritten otherwise.
- A node already at v11 is untouched; a node ahead of v11 is refused (`:schema_version_ahead`, unchanged).

## Value

```text
sources :: nil | %{String.t() => "run_option" | "file" | "default" | "recorded"}
```

Keys: `plan_stack`, `auto_remediation`, `auto_remediation_threshold`,
`auto_remediation_attempt_limit`, `auto_remediation_model`, `auto_remediation_exhaustion_policy`,
`interactive_clarify`, `clarify_answer_timeout_s`, `clarify_max_rounds`. `pr_base`/`pr_remote`
have no entry.

## Writers

| Call | When | Writes |
|------|------|--------|
| `Writer.open_run/2` (existing, + `sources`) | fresh `run/1`, `run_spec/2` | capture sources from `SettingSource.capture_sources/3` with `recorded_keys = []` |
| `Writer.record_resume_sources/2` (new) | `resume/2`, `continue_run/1`, `resume_run/1` on an existing `run_key` | replaces `sources` only: keys `RunContext.merge/2` took from the record → `"recorded"`; fell-back keys → `"file"`/`"default"`; explicit options leave the stored entry as is |

`settings` is never rewritten by either call.

## Readers

- `RunSettingsView.rows/2` (Run Detail): one row per recorded key with value and label;
  `sources == nil` or key missing → `recorded`.
- `Store.Export` includes `sources`; import of a v10 export maps it to `nil`.
