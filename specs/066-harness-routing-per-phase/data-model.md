# Data model: Harness routing per phase

## HarnessDescription (`Autonomous.HarnessDescription`, from `priv/harnesses/<name>.json`)

One per supported harness (FR-005). Field-level contract:
[contracts/harness-description.md](contracts/harness-description.md).

| Field | Type | Claude value |
|---|---|---|
| `name` | string, `[a-z][a-z0-9_]*`, equals the file stem | `claude` |
| `label` | string | `Claude Code` |
| `provider` | string, a `Jido.Harness.providers/0` atom name | `claude` |
| `integration.dir` | relative path | `.claude/skills` |
| `integration.install` | string (operator hint) | `specify init --here --ai claude` |
| `invocation` | template with `{command}` | `/speckit-{command}` |
| `models.accepted` | [string] | `["opus", "sonnet"]` |
| `models.pattern` | anchored regex or `null` | `null` |
| `models.defaults` | map key → model | `specify sonnet, clarify opus, plan opus, tasks sonnet, analyze opus, implement sonnet, converge sonnet, describe sonnet, auto_remediation opus, init opus` |
| `models.resolvable` | [string] aliases with a full-id env | `["opus", "sonnet", "haiku"]` |
| `models.resolve_env` | template with `{ALIAS}` or `null` | `ANTHROPIC_DEFAULT_{ALIAS}_MODEL` |
| `approval` | enum `permission_responder` | `permission_responder` |
| `headless_disallowed` | [string] canonical tool names | `["Agent", "Task", "ScheduleWakeup", "Monitor"]` |
| `credentials.env` | [string] | `["CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"]` |
| `credentials.login_files` | [path relative to `$HOME`] | `[".claude/.credentials.json"]` |
| `tools.meta_key` | string or `null` | `claudeCode` |
| `tools.native` | map native name → canonical | `{}` |
| `prompt_terms` | map placeholder → text | `tool:Read → "Read"`, `tool:Bash → "Bash"`, … (renders today's prompt bytes) |
| `checks` | subset of `workspace_trust`, `session_exit_stderr`, `stranded_background` | all three |

Validation (boot, strict): every field present with its type; `models.defaults` has every routable
key except `remediation`, plus `init`; every default satisfies the harness's own model rule;
`name` unique across directories; unknown field refused. A failure stops boot naming file and
field. The Python reader applies the same rules (`harness_catalog_parity_test`).

## Routable keys

`specify clarify plan tasks analyze implement converge describe remediation auto_remediation`
(pipeline phases + the three non-phase sessions). `init` is **not** routable from the file; it is
chosen by `scripts/autonomous init --harness`.

## HarnessRoute (pure, `Autonomous.HarnessRoute`)

- `resolve(key, ctx) :: name` — `ctx.harness_routes[key] || ctx.harness_default || HarnessCatalog.default_name()`.
  `default_name/0` returns `"claude"` and is the only place outside the description file that
  spells it in `lib/` (SC-003 name guard).
- `routed(ctx) :: [name]` — `[default | Map.values(routes)]`, deduplicated, sorted. Drives
  preflight directories (FR-007) and credential checks (FR-008). Not stored.
- `model(key, ctx, explicit) :: {:ok, model} | {:error, {:model_not_accepted, key, model, harness}}`
  — explicit model validated against the routed description, else that description's default; for
  `remediation` the default is the description's default for the target phase.

## RunContext (two fields added; 11 → 13 keys)

| Field | Type | Source precedence |
|---|---|---|
| `harness_default` | string or `nil` | run option `harness: [default: …]` > checkpoint > `run.harness.default` > `HarnessCatalog.default_name()` |
| `harness_routes` | `%{String.t() => String.t()}` or `nil` | per key, same precedence |

The same precedence applies on resume and continue (US5-5): unlike models, routes are
checkpointed, so a file edit does not move a resumed feature to another harness; a run option does.

Stored inside `speckit_run_settings.settings` (map) and `sources` (map; keys
`run.harness.default`, `run.harness.<key>`), so no table change. Absent keys in a pre-066 record
decode as `nil` → `claude` (FR-009's "older record").

## RunDefaults (`[run]` decoder, adds `harness`)

`%RunDefaults{harness: %{default: name | nil, routes: %{key => name}}}`; `keys/0` gains
`run.harness.default` and `run.harness.<key>` per routable key. Model validation of
`run.models.<key>` and `run.analyze.auto_remediation_model` happens **after** routes are known
(cross-key rule), in both validators.

## SessionRequest (one field added)

`harness :: String.t()` — the routed harness name. `Harness.v3_request/1` does not send it; it
selects the provider and the description. With `harness = "claude"` the v3 request is
byte-identical to 065 (`harness_request_test` golden).

## Phase attempt (store schema v12)

`speckit_phase_attempt` gains `:harness` (string or `nil`), appended last (migration 12).
`nil` reads as `HarnessCatalog.default_name()` (`claude`) through `PhaseAttempt.harness/1`. Written for every phase, implement
chunk, remediation, auto-remediation and describe attempt.

## State transitions

None added. Two new refusal reasons, both before anything runs:

| Reason | Raised by | Rendered |
|---|---|---|
| `{:harness_integration_missing, harness, dir, install_hint}` | `TargetPreflight.verify/2`, `Worktree.create/2` | `harness <label>: <dir> missing in the target; install it with: <hint>` |
| `{:harness_credentials_missing, harness, names}` | `HarnessReadiness.check/1` | `harness <label>: no usable credentials (set one of …, or log in: …)` |
| `{:run_harness_invalid, violations}` | run option validation | same per-key text as the file validator |
