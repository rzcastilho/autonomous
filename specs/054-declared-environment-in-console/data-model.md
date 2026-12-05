# Data Model: Declared environment in the console

No Mnesia table, record or schema version changes (FR-018, store stays v10).
All entities below are in-memory values derived from one string delivered at start.

## Delivered data (`AUTONOMOUS_DECLARED_ENV`)

The JSON string the wrapper exports for one start; layout in
[contracts/declared-environment.md](contracts/declared-environment.md).

- Producer: `scripts/target_image.py ensure --declared-out <file>` (host), from
  the same `Plan` that computes the tag.
- Lifecycle: written per start → exported by the wrapper → passed through by
  `compose.target-image.yaml` → captured by `config/runtime.exs` into
  `:autonomous, :declared_environment` and deleted from the OS env → read by
  `DeclaredEnvironment.current/0`. Fixed for the life of the VM.
- Absent when the VM was not started by the wrapper (app env value `nil`).

## `Autonomous.DeclaredEnvironment` (struct)

| Field | Type | Rule |
|---|---|---|
| `tag` | `String.t()` | required, non-empty |
| `packages` | `[String.t()]` | from `apt`; delivered order, duplicates kept |
| `managers` | `[Manager.t()]` | delivered order, duplicates kept |
| `setup_count` | `non_neg_integer()` | required; `0` is a value, not absence |

`version` is checked during decoding (must be `1`) and not kept.

## `Autonomous.DeclaredEnvironment.Manager` (struct)

| Field | Type | Rule |
|---|---|---|
| `name` | `String.t()` | required |
| `files` | `[String.t()]` | default `[]`; repo-relative paths as declared |
| `path` | `[String.t()]` | default `[]`; exported `PATH` directories |
| `env` | `[{String.t(), String.t()}]` | default `[]`; declared order |

## Decode result

```text
DeclaredEnvironment.parse(raw :: String.t() | nil)
  :: {:ok, %DeclaredEnvironment{}} | {:error, reason :: String.t()}
```

| Input | Result |
|---|---|
| `nil` or `""` | `{:error, "AUTONOMOUS_DECLARED_ENV is not set"}` |
| not JSON / not an object | `{:error, "AUTONOMOUS_DECLARED_ENV is not valid JSON"}` / `"… unexpected shape"` |
| `version` ≠ 1 or missing | `{:error, "unsupported version <v>"}` / `"missing version"` |
| required key missing or wrongly typed | `{:error, "missing or malformed <key>"}` (e.g. `tag`, `managers[2].name`) |
| valid, with unknown keys | `{:ok, …}`, unknown keys dropped |

Never raises; never returns a partial struct. Exact reason wording is fixed in the
contract.

## Environment view state (`Autonomous.Web.DeclaredEnvironmentView`)

```text
state(decoded, mask_pairs) ::
    {:unavailable, reason :: String.t()}
  | {:rows, %{tag: String.t(),
              packages: [String.t()],
              managers: [%{name: String.t(), files: [String.t()], path: [String.t()],
                           env_labels: [String.t()],   # "NAME=masked value"
                           nothing_declared?: boolean()}],
              setup_count: non_neg_integer()}}
```

Rules:
- `{:error, reason}` → `{:unavailable, reason}`; no rows (FR-013).
- `env_labels`: `"#{name}=#{CredentialMask.mask(value, pairs)}"`; the name is never masked (FR-011).
- `nothing_declared?` is true when `files`, `path` and `env` are all empty (edge case: no empty labels).
- Order of packages, managers and each list is the delivered order (FR-011).
- Empty `packages` / `managers` render "no packages declared" / "no managers declared" (FR-014); `setup_count` always shown.

## State transitions

None at runtime. The value is set once at VM boot; a change to `.autonomous.toml`
reaches the page only through a new start (FR-005, US3).
