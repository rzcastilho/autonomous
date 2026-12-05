# Contract: source labels on the console

Labels (mono, real identifiers, Principle VII): `run option`, `recorded`, `file`, `default`,
`live edit`. Markup carries `data-source="<run_option|recorded|file|default|live_edit>"`.

## Configuration page (`ConfigLive`)

New read-only group `run defaults`, fixed at mount (snapshot is per VM):

| Row | Value | Source |
|-----|-------|--------|
| `run.plan_stack` | `Config.plan_stack/0` | `file` / `default` |
| `run.analyze.*` (5) | matching `Config` accessor | `file` / `default` |
| `run.clarify.*` (3) | matching `Config` accessor | `file` / `default` |
| `run.limits.*` (3) | accessor shown in minutes / turns | `file` / `default` |

The existing models fieldset gains a source chip per phase: `live edit` / `file` / `default`,
re-rendered after a successful live apply. No `run option` or `recorded` here (a run started now
uses neither). Group note: `values from <target>/.autonomous.toml at container start; edits apply
after restart`.

## Run Detail (`RunDetailLive`)

`run settings` block: `RunSettingsView.rows(settings, sources)` adds a source per FR-001 recorded
key; `pr_base`/`pr_remote` rows unchanged (no source). Pre-v11 record (`sources: nil`) → `recorded`.

## Guards

`design_contract_test` stays green: no new color/spacing literal; source is text, not a status color.
