# Contract: declared environment data (v1)

## Variable

`AUTONOMOUS_DECLARED_ENV` — one JSON object, UTF-8, no trailing newline required.
Set in the `dev`, `console` and `release` containers of every `shell|console|release`
start (through `compose.target-image.yaml`). Never set by any other wrapper command.

## Layout, version 1

```json
{
  "version": 1,
  "tag": "autonomous-target-ledgerlite:0123456789abcdef",
  "apt": ["git", "curl"],
  "managers": [
    {
      "name": "mise",
      "files": ["mise.toml"],
      "path": ["/opt/autonomous/home/.local/share/mise/shims"],
      "env": [["MISE_DATA_DIR", "/opt/autonomous/home/.local/share/mise"]]
    }
  ],
  "setup_count": 2
}
```

| Key | Type | Source in `.autonomous.toml` |
|---|---|---|
| `version` | integer `1` | — |
| `tag` | non-empty string | the tag `ensure` prints on stdout for this start |
| `apt` | array of strings | `[image] apt`, file order; `[]` when absent |
| `managers` | array of objects | `[[image.manager]]`, file order; `[]` when absent |
| `managers[].name` | string | `name` |
| `managers[].files` | array of strings | `files`, file order; `[]` when absent |
| `managers[].path` | array of strings | `path`, file order; `[]` when absent |
| `managers[].env` | array of `[name, value]` string pairs | `env` table, file order; `[]` when absent |
| `setup_count` | integer ≥ 0 | `len([image] setup)`; `0` when absent |

The producer MUST NOT emit `install`, `run` or `setup` command text (FR-003), and
always emits every key above. A future layout bumps `version`; consumers treat an
unknown version as unavailable.

## Producer

`scripts/target_image.py ensure --repo R --segment S --base B --state-root T [--declared-out F]`

- With `--declared-out`: writes the object above to `F` (atomic rename, mode 0600,
  parent created 0700) from the same `Plan` that yields the tag, on the reuse path
  and after a successful build, before printing the tag. Exit codes unchanged.
- On any non-zero exit: `F` is not written, and an existing `F` is removed.
- Without `--declared-out`: byte-identical behaviour to 053.

## Boot capture (`config/runtime.exs`)

At top level, outside the `:test` gate, alongside the 048 `publish_env` capture:

- read `AUTONOMOUS_DECLARED_ENV`, then `System.delete_env/1` it;
- `config :autonomous, :declared_environment, value` with `nil` for unset or `""`.

After boot no OS-env read of the variable returns a value, so no session started
by `erlexec` inherits it, and no session launch env names it.

## Decoder (`Autonomous.DeclaredEnvironment`)

```elixir
@spec parse(String.t() | nil) :: {:ok, t()} | {:error, String.t()}
@spec current() :: {:ok, t()} | {:error, String.t()}   # parse(Application.get_env(:autonomous, :declared_environment))
```

Reasons (exact strings; rendered verbatim on the page):

| Condition | Reason |
|---|---|
| `nil` or `""` | `AUTONOMOUS_DECLARED_ENV is not set` |
| not decodable | `AUTONOMOUS_DECLARED_ENV is not valid JSON` |
| decodes to a non-object | `unexpected shape` |
| no `version` | `missing version` |
| `version` ≠ `1` | `unsupported version <v>` (`(non-scalar)` for non-scalars, as `AppliedVolumes`) |
| required key absent or wrong type | `missing or malformed <path>` — `tag`, `apt`, `managers`, `setup_count`, `managers[<n>]`, `managers[<n>].name`, `managers[<n>].files`, `managers[<n>].path`, `managers[<n>].env` (n is 1-based) |

`tag` must be a non-empty string; `setup_count` a non-negative integer; list
elements strings; `env` elements two-string arrays. Unknown keys are ignored.
Never raises.
