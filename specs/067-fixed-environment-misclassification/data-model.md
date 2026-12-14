# Data model: 067

No store schema change (FR-012). Everything below is an in-memory term or a value inside an existing
`reason` field.

## Capability (pure, `Autonomous.Capability`)

One row per orchestrator-owned capability, in registry order `web, desktop, android, docker`.

| field | type | source |
|-------|------|--------|
| `name` | `:web \| :desktop \| :android \| :docker` | `scripts/capabilities.py` `REGISTRY` |
| `variables` | `[{String.t(), String.t()}]` | `Recipe.variables`, parity-tested (R1) |
| `path_suffix` | `[String.t()]` (split on `:`) | `Recipe.path_suffix`, parity-tested |
| `aliases` | `[String.t()]` (lowercase) | this module only; documented in contracts/declared-capability-escalation.md |

Functions:

- `all/0` → rows; `fetch/1`.
- `on/1` (`%DeclaredEnvironment.Capabilities{} | nil` → `[atom]`, registry order; `nil`/all-off → `[]`).
- `declared/0` — the only edge read: `DeclaredEnvironment.current/0` → `{:ok, d}` ⇒ `d.capabilities`,
  `{:error, _}` ⇒ `nil`.
- `match/2` (`name :: String.t()`, `caps`) → `{:ok, capability} | :none`, per the normalisation in R4,
  restricted to capabilities that are on.

## Capability note (pure, `Autonomous.CapabilityNote`)

`render(caps, opts) :: String.t()` — `""` when `Capability.on(caps) == []`; otherwise
`"\n\n" <> header <> bullets`, where `header` is `priv/prompts/capabilities.md` and each bullet is
built from the `Capability` row plus, for `web`, `caps.web` (the declared version). Registry values
(variables, `path_suffix`) are interpolated; the rest of a bullet is template prose
(contracts/session-prompt.md §3). Option `:engine_note?` (boolean): when true the docker bullet only
points to the container-engine note (which alone names `DOCKER_HOST`); when false it names `DOCKER_HOST`
itself.

## Missing-dependency signal (in-memory, phase action → runner)

```elixir
%{missing_dependencies: [String.t()]}                                   # 063, unchanged
%{missing_dependencies: names, declared_capabilities: [{String.t(), atom}]}  # 067, only when ≥1 match
```

`declared_capabilities` keeps the order of `names`; each pair is `{name_as_listed, capability}`. Never
present with an empty list.

## Escalation reason (saved in the existing `reason` / `terminal_reason` / checkpoint `reason`)

| case | term |
|------|------|
| no match / no declared env (063, byte-identical) | `{:needs_human, {:missing_dependencies, names}}` |
| ≥1 match (067) | `{:needs_human, {:missing_dependencies, names, [declared_capabilities: [{name, cap}]]}}` |

Built only by `NeedsHuman.missing_dependencies_reason/1` from the signal. Decided once at
classification (FR-009a); every renderer reads it; nothing recomputes it.

### State transitions

Unchanged from 063: either term ⇒ feature `:escalated`, never retried (`PhaseStep.retry_reason/1`
keys on `:missing_dependencies`), backlog run parks; `resume/2`/`continue_run/1` resume at the
checkpointed phase; the session deletes the section when every name is present.

## Validation rules

- Alias comparison: trim → downcase → strip one trailing `@<MAJOR.MINOR.PATCH…>` (scope `@` at index 0
  kept). For `web`, a stripped version must equal `caps.web`, else no match.
- Only capabilities that are on can match (an alias of an off capability → `:none`).
- Names list is already capped by `NeedsHuman.dependency_names/1` (20 × 100 chars); the annotation is a
  subset of it.
