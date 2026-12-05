# Data model: Private registries

No store schema change (stays v11). Nothing here is persisted except the declared-environment JSON
file on the host (`declared.json`, mode 0600), which carries no secret.

## Registry declaration (`[[registry]]` in `.autonomous.toml`)

| Key | Required | Type / rule |
|---|---|---|
| `name` | yes | string, `^[a-z0-9][a-z0-9-]*$`, ≤ 63 chars, unique across entries |
| `ecosystem` | yes | string, same grammar as `name` (label only; no list of known values) |
| `url` | yes | string, absolute `http://` or `https://` URL with a host and **no userinfo** (`user@`, `user:pass@`); query and fragment allowed |
| `scope` | no | non-empty single-line string, uninterpreted |

Any other key (`token`, `token_env`, …) is `unknown key`. `registry` that is not an array of tables
is one violation. Violation keys: `registry[n].<key>` (1-based), reported in the file's one block.
Full reason strings: [contracts/target-file-registry.md](contracts/target-file-registry.md).

Not part of the image plan hash. Never written to the store.

## Token variable

Derived, never declared: `AUTONOMOUS_REGISTRY_TOKEN_` + `upper(name)` with `-` → `_`.

| Implementation | Function |
|---|---|
| Python | `target_file.registry_variable(name)` (imported by `target_image.py`) |
| Elixir | `Autonomous.RegistryTokens.variable/1` |

## Registry token

| State | Where | Rule |
|---|---|---|
| host | wrapper process env | must be set, non-empty, ≥ 8 chars per declared registry, else exit 85 |
| build | BuildKit secret `id=<name>` → `/run/secrets/<name>` → exported in the step's process | only manager `install`/`run` and `setup` steps |
| image | — | absent from every layer (post-build scan) |
| build output | `build.log`, failure tail | replaced by `[masked:<VAR>]` |
| agent services | `dev`, `console`, `release` env (overlay passthrough) | never `engine` |
| VM / sessions | OS env, inherited by every session | not captured or deleted by `runtime.exs` |
| records | conversation file, `/live`, store transcript, attempt reasons, console | `[masked:<VAR>]` |

## Registry refusal (wrapper, exit 85)

One block on stderr, one line per problem in declaration order:

- `AUTONOMOUS_REGISTRY_TOKEN_<NAME> is not set (registry <name>)` — unset or empty;
- `AUTONOMOUS_REGISTRY_TOKEN_<NAME> is shorter than 8 characters (registry <name>)` — value never shown.

## Declared environment JSON v1 (additive)

Optional key `registries`: list of `{"name", "ecosystem", "url"}` in file order; emitted only when ≥ 1
registry. Elixir: `%DeclaredEnvironment{registries: [%DeclaredEnvironment.Registry{name, ecosystem,
url}]}`, default `[]`. Contract: [contracts/declared-environment.md](contracts/declared-environment.md).

## Elixir modules

| Module | Kind | Responsibility |
|---|---|---|
| `Autonomous.RegistryTokens` (new) | pure | `prefix/0`, `variable/1`, `pairs/1` (env map → `{name, value}` pairs ≥ 8 chars) |
| `Autonomous.CredentialMask` | edit | `pairs/0` appends `RegistryTokens.pairs(System.get_env())`; `mask/2` handles tuples |
| `Autonomous.Store.Writer` | edit | one private helper masks every record before `Mnesia.write` (attempts, transcripts, escalations, terminal reasons, clarify rounds, checkpoints, park reasons) |
| `Autonomous.DeclaredEnvironment` | edit | `Registry` struct, `registries` decode |
| `Autonomous.Web.DeclaredEnvironmentView` | edit | `registries` rows |
| `Autonomous.Web.ConfigLive` | edit | `registries` entry in the declared-environment group |
