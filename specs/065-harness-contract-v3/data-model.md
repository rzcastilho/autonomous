# Data model: Harness contract v3 (065)

No Mnesia schema change (store stays **v11**). New in-memory structs, one new term value in an
existing field, one new conversation file format.

## SessionRequest (`Autonomous.SessionRequest`, new, pure struct)

Replaces `%Jido.Harness.RunRequest{}` as the output of `PhaseRequest.build/3`,
`build_remediation/3`, `build_init/1` and the describe builder.

| field | type | rule |
|---|---|---|
| `prompt` | `String.t()` | non-empty |
| `cwd` | `Path.t()` | worktree (or init worktree) |
| `model` | `String.t()` | `Config.model_for/1`; when Q3 shows aliases are refused, resolved through `Config.model_id/1` (alias → full id, one table in `config/config.exs`; created by T024) |
| `env` | `%{String.t() => String.t()}` | `ShellTimeouts.for_deadline/1` ∪ `PATH`; never a publishing, declared-env or run-defaults variable |
| `deadline_ms` | `pos_integer()` | `Config.phase_timeout/0` or `Chunking.deadline_ms/2` |
| `phase` | atom | routed phase (`:init`, `:describe` included) |

No turn limit, tool list, permission mode, session id or settings field exists.

## SessionEvent (normalized, map)

`%{type: atom, session_id: String.t() | nil, payload: %{String.t() => term}}`. Types and payloads:
`contracts/harness-boundary.md`. New types relative to today: `:stderr`, `:permission`
(both ignored by `PhaseResult.reduce/1`'s gate logic; counted).

## Harness.Handle (opaque)

`%{session_id: String.t()}` — what `stop/1` needs. Held by `PhaseSession` for the deadline path.

## Permission decision

`:approve | :deny`, from `Harness.Permission.decide/1`. Recorded as a `permission` conversation
entry. Not persisted in Mnesia.

## Cost kind (existing field, new value)

`PhaseAttempt.cost_kind` and `CostEntry.kind`:

| value | written by | label (`Cost.label/1`) |
|---|---|---|
| `:actual` | provider reported `cost_usd` (pre- and post-065; value kept so old records need no mapping) | `reported` |
| `:tokens` | 065+: tokens × configured price | `from tokens` |
| `:estimate` | both | `estimate` |

A session that died at start (`{:session_died, :start_failed, _}`) reported nothing, so its
`{0.0, …}` figure is written as `:estimate` (label `estimate`), never `:actual`: `reported` is
used only for a figure the provider supplied.

Export writes the atom name. The chunk roll-up (`chunk_runner.ex:521-536`, today recorded
`:actual`) records the weakest kind among its chunks (`:estimate` < `:tokens` < `:actual`) so
a roll-up with an estimated chunk never reads as reported.

## Model price (`config :autonomous, :model_prices`)

`%{model_id => %{input: number, output: number, cache_read: number, cache_write: number}}`,
USD per million tokens. `model_id` is the **full** model id (for example `claude-opus-…`), never
the alias `opus`/`sonnet`: an alias resolves through `ANTHROPIC_DEFAULT_*_MODEL` and can change
the real model without changing the key. The lookup id is the one the session reports (recorded
by T015); **claude-agent-acp 0.70.0 reports none** (`session_ready` has no model), so the id from `Config.model_id/1` is always used. The aliases `opus`/`sonnet` are accepted as the request `model`. Read by
`Config.model_price/1 :: map | nil`. Missing model or missing class ⇒ `nil` ⇒ estimate fallback
(a partial price never produces a partial figure).

## Token counts

`%{input, output, cache_read, cache_write}` summed by `PhaseResult` from `:usage` events
(`PhaseResult.tokens/1`, new pure function). Persisted only in the conversation file (`usage`
and `end` entries).

## Conversation file format 3

`contracts/conversation-file-v3.md`. Reader accepts 1–3; writer writes 3.

## Retired setting

`implement_max_turns` / `run.limits.implement_max_turns`: refused on input (target file,
`RunDefaults`, app env at boot). Pre-065 `speckit_run_settings` rows carrying it load and render;
the value is never applied.

## Configuration (app env)

| key | value | owner |
|---|---|---|
| `:jido_harness, :acp_max_frame_bytes` | `16_777_216` | `config/config.exs` |
| `:jido_harness, :process_manager` | `cancel_grace_ms: 3_000, term_grace_ms: 3_000` | `config/config.exs` |
| `:jido_harness, :provider_config` | test only: fake `acp_path` + scenario env | `FakeAcp` |
| `:autonomous, :model_prices` | per model | `config/config.exs` |
| `:autonomous, :implement_max_turns` | removed; set ⇒ boot raises | — |
| `:jido_claude, :sdk_module` | removed | — |
