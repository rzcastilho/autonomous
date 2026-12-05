# Contract: Configuration page "declared environment" group

`ConfigLive` assigns `declared_environment` once in `mount/3`:
`DeclaredEnvironmentView.state(DeclaredEnvironment.current(), CredentialMask.pairs())`.
It is never refreshed by `refresh/1`, PubSub or async work (FR-005). The group is
rendered right before the declared-volumes group. Read-only: no input, no event (FR-015).

## Markup (stable hooks for tests)

Wrapper, both states:

```heex
<fieldset class="form-panel" data-declared-env={"available" | "unavailable"}>
  <legend class="sr-only">Declared environment</legend>
  <div class="config-toggle-title config-section-title">declared environment</div>
  …
</fieldset>
```

### `{:unavailable, reason}`

```heex
<p class="config-toggle-sub" data-declared-env-unavailable>
  declared environment unavailable: <span class="config-instance-id">{reason}</span>
</p>
```

No other child; no partial rows (FR-013).

### `{:rows, rows}`

- Sub line (prose, sans): `as built at start — edits to .autonomous.toml since then are
  not shown` (`.autonomous.toml` in a `config-instance-id` span).
- `dl.record-block-fields`:
  - `image` → `dd.config-instance-id[data-declared-env-tag]` = tag
  - `system packages` → `dd[data-declared-env-packages]`: one `div.config-instance-id`
    per package, or `no packages declared`
  - `setup steps` → `dd.config-instance-id[data-declared-env-setup]` = count (`0` shown)
- Managers: `table.backlog-table` with columns `manager | files | path dirs | variables`,
  one `tr[data-declared-env-manager={name}]` per manager in delivered order; each list
  cell one `div` per value (mono). A manager with `nothing_declared?` renders one cell
  spanning the three list columns: `no files, path or variables declared`.
  No managers: `p[data-declared-env-managers-none]` = `no managers declared`, no table.

## Design rules

- Existing classes only: `form-panel`, `record-block-fields`, `backlog-table`,
  `config-instance-id`, `config-toggle-sub`. No new CSS rule, token or literal, no
  inline style, no `inspect/1` (FR-017). `design_contract_test` passes unchanged.
- Machine values mono (`config-instance-id`), prose sans.
- Nothing truncated; long values wrap under existing rules.

## Isolation

Every other group, and every other console page, renders byte-identically with
the data absent or present (FR-016). A decode failure cannot raise during
`mount/3` (the decoder never raises).
