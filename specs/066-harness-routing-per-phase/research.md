# Research: Harness routing per phase

Each item: **Decision**, **Rationale**, **Alternatives considered**. Inventory of what is fixed to
Claude Code today comes first, because the spec's "replaces" list must be checked against the code.

## R0. Inventory: what is fixed to Claude Code (2026-12-01, `main` @ 18e0247)

| Concern | Where | Today |
|---|---|---|
| Provider choice | `lib/autonomous/harness.ex:25` | `@provider :claude` |
| Model names (1) | `lib/autonomous/config.ex:99` | `@valid_models ~w(opus sonnet)` |
| Model names (2) | `lib/autonomous/config.ex:303` | `model_id/1` guard `~w(opus sonnet haiku)`, env `ANTHROPIC_DEFAULT_<ALIAS>_MODEL` |
| Model names (3) | `lib/autonomous/live_config.ex:27` | `@valid_models ~w(opus sonnet)` |
| Model names (4) | `lib/autonomous/web/live/config_live.ex:244` | `["opus", "sonnet"]` select |
| Model names (5) | `scripts/target_file.py:303` | `RUN_MODELS = ("opus", "sonnet")` |
| Default models | `config/config.exs:121-130`, `config.ex:16-30` | per-phase Claude aliases; `@default_init_model "opus"` |
| Scaffold dir | `worktree.ex:30`, `target_preflight.ex:37` | `.claude/skills` |
| Skill invocation | `phase_request.ex:33-39`, `priv/prompts/analyze_remediation.md` | `/speckit-<cmd>`, `/speckit.*` |
| Tool names in prompts | `priv/prompts/{analyze_remediation,attachments,attachments_specify,describe,headless_rule}.md` | `Read`, `Bash`, `Write`, `Edit`, `Grep`, `Glob` |
| Headless exclusions | `harness/permission.ex:20` | `Agent Task ScheduleWakeup Monitor` |
| Tool name source | `harness/events.ex:34-53` | `_meta.claudeCode.toolName`, else ACP `kind` mapped to Claude names |
| Masked credentials | `credential_mask.ex:14` | `CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN` (+ `GH_TOKEN GITHUB_TOKEN`) |
| Wording checks | `workspace_trust.ex`, `session_exit.ex`, `phase_result.ex` (`stranded_background/1`) | parse Claude CLI stderr / Bash output wording |

Seven model-name sites, not five; the plan covers all seven.

## R1. Where a harness description lives

**Decision**: one JSON file per harness, `priv/harnesses/<name>.json`, read by both the Elixir
catalog (`Autonomous.HarnessCatalog`) and `scripts/target_file.py`. Shape in
[contracts/harness-description.md](contracts/harness-description.md). The test environment adds a
second directory (`test/support/harnesses/`, holding `stub.json`) through
`config :autonomous, :harness_dirs` on the Elixir side and the `AUTONOMOUS_HARNESS_DIRS` variable
on the Python side; neither is set outside tests, so 066 accepts `claude` alone.

**Rationale**: FR-004 needs Python (host, before any container) and Elixir (in-container decoder)
to apply the same model rules. One data file removes a second copy rather than guarding it. Elixir
1.20 ships `JSON`; Python has `json`: no dependency added. FR-005's "one description" is literal.

**Alternatives considered**: an Elixir module per harness plus a Python mirror held by a parity
test (two copies of every rule; 067–069 would each edit both); TOML (no TOML reader in the Elixir
tree).

## R2. Catalog loading and the "no other module branches on a name" rule (FR-005, SC-003)

**Decision**: `Autonomous.HarnessCatalog` reads every `*.json` in the configured directories once
at boot (strict decode; a malformed file stops boot naming file and field), stores the result in
`:persistent_term`, and exposes `names/0`, `fetch/1`, `fetch!/1`. All per-harness behaviour reads a
field of the `Autonomous.HarnessDescription` struct. A guard test
(`harness_name_guard_test`) greps `lib/` and `scripts/*.py` for the literal names
`"claude"`/`:claude`/`"codex"`/`"gemini"`/`"antigravity"` and allows them only in
`harness_catalog.ex` (the `run.harness.default` built-in default) and `target_file.py`'s one
default constant.

**Rationale**: a struct field read is not a branch; the guard makes SC-003 mechanical.

**Alternatives considered**: compile-time load with `@external_resource` (test stub could not be
added without recompiling under a different env; the runtime dir list is simpler).

## R3. Provider atom

**Decision**: the description's `provider` string is matched against
`Jido.Harness.providers/0` (atoms) by `Atom.to_string/1`; no `String.to_atom/1` on file content
(banned repo-wide). A description whose provider the pinned harness does not know is a boot error.
The stub harness (`test/support/harnesses/stub.json`, name `stub`) names an existing `jido_harness`
provider that no planned feature uses and that accepts a `model` (`opencode`; `amp` refuses the `model` session option); `FakeAcp.configure/…` points that provider's
`provider_config` at the fake ACP agent, as it already does for `:claude`. No provider is
registered or defined by this repo.

**Rationale**: keeps `Harness` the only module naming `Jido.Harness`; `harness.ex` loses
`@provider` and takes it from `SessionRequest.harness`.

## R4. Model resolution and defaults (FR-003, clarification Q3)

**Decision**: the explicit model of a key comes from today's sources (run option, live edit,
`run.models.<key>`, `run.analyze.auto_remediation_model`, remediation override). When none is set,
the model is `description.models.defaults[key]` of the **routed** harness. The Claude defaults move
from `config/config.exs` `:models` into `priv/harnesses/claude.json`; `:models` app env keeps only
explicit values (file and live edits already land there through `RunDefaults.app_env/1` and
`LiveConfig`). `remediation` has no default entry: it takes the routed harness's default for the
target phase, which reproduces today's `remediation_model(target_phase, nil)` for Claude.
`auto_remediation`'s Claude default equals today's effective model (`analyze`'s, `opus`).

Validation: a value is accepted when it is in `models.accepted` or matches `models.pattern`
(anchored regex; Python `re.fullmatch`, Elixir `Regex.match?` with `\A…\z`; patterns are limited
to the common subset, checked by the parity test). Claude: `accepted = ["opus", "sonnet"]`,
`pattern = null` (today's rules, byte-identical error text "is not one of opus, sonnet").

`Config.model_id/1` becomes `HarnessCatalog.model_id(harness, alias)` using the description's
`models.resolve_env` template (`ANTHROPIC_DEFAULT_{ALIAS}_MODEL` for Claude) and `models.resolvable`
(`opus sonnet haiku`), so cost pricing stays per harness.

**Rationale**: a default of one harness can never reach another (FR-003) because no default lives
outside a description.

**Alternatives considered**: keep `config :autonomous, :models` as Claude defaults and ignore it
for other harnesses (two default sources, and a phase moved to Claude silently picks up a stale
value).

## R5. Route resolution and recording (FR-006)

**Decision**: routes are two `RunContext` fields, `harness_default` (string) and `harness_routes`
(map key → name), captured like the eleven existing fields (12th and 13th keys), and recorded in
`speckit_run_settings.settings` with per-key sources `run.harness.default` / `run.harness.<key>`
in `sources` (no table change: both are maps). Precedence run option > recorded checkpoint > file
> built-in default (`HarnessCatalog.default_name/0`, `claude`), through `RunContext.merge_detailed/2`
and `SettingSource`, as every other `RunContext` key. Models differ: they are not checkpointed and
follow live edit then file on resume; a route is checkpointed, so a resumed feature keeps its
harness unless a run option overrides it (US5-5). Pure `HarnessRoute.resolve(key, ctx) :: name` is the only reader.

Run option: `run/1`, `run_spec/2`, `resume/2`, `continue_run/1` accept
`harness: [default: "claude", implement: "codex"]`; unknown keys or names refused with the same
reason terms as the file.

**Rationale**: reuses 059's precedence machinery; adds no table.

## R6. Store schema v12 (FR-009)

**Decision**: append `:harness` to `speckit_phase_attempt` (migration 12, plain append, `nil` for
old rows). Readers map `nil` to `HarnessCatalog.default_name/0` (`claude`) in one place (`PhaseAttempt.harness/1`). Remediation
and auto-remediation sessions are phase-attempt rows already (`attempt_id` links them), so no other
table changes. Export gains the field.

**Alternatives considered**: backfill `"claude"` in the migration (writes every row; `nil`
already means "before 066" and costs nothing).

## R7. Dialect: invocation, tool words, approval (US4)

**Decision**:

- Invocation: `description.invocation` is a template (`"/speckit-{command}"` for Claude);
  `PhaseRequest`'s skill map keeps command names only (`specify`, `plan`, …).
- Tool words in prompts: prompt files use placeholders `{{tool:Read}}`, `{{tool:Bash}}`, … and
  `{{invoke:analyze}}`; `PromptText.render/2` substitutes from `description.prompt_terms`. Claude's
  terms render the current text exactly (golden test over every prompt file, FR-012).
- Approval: `description.approval` names the means. Only `permission_responder` exists in 066
  (065's responder); the headless exclusions move to `description.headless_disallowed`.
- Tool vocabulary for the console: the canonical vocabulary is today's (Claude) names, which
  `Harness.Events` already produces from ACP `kind`. `description.tools.meta_key` (`claudeCode`)
  and `description.tools.native` (native → canonical; empty for Claude) feed `Events.tool_name/2`.
  The console modules (`ToolSummary`, `ConversationClass`) are unchanged.

**Rationale**: keeps the 065 request byte-identical for Claude while removing every literal.

**Alternatives considered**: rewrite prompts in neutral words (changes Claude's prompt bytes,
breaks FR-012/SC-001).

## R8. Wording-dependent checks (US4-3, US4-4)

**Decision**: `description.checks` lists which of `workspace_trust`, `session_exit_stderr`,
`stranded_background` apply. A check absent from the list is skipped (returns its neutral value),
never run against another harness's output. Branch drift, incomplete session (call ids), artifact
substance and missing dependencies (`## NEEDS HUMAN` in `spec.md`) read git state or artifacts and
apply to every harness. `docs/harness-contract.md` gains a table of the checks per harness.

## R9. Preflight and worktree scaffold (FR-007, US3)

**Decision**: `TargetPreflight.verify/2` and `Worktree.create/2` take `:integration_dirs` (the
deduplicated `integration.dir` of the routed harnesses, from `HarnessRoute.routed/1`) instead of the
fixed `.claude/skills`. Refusal `{:harness_integration_missing, harness, dir, install_hint}`
rendered by `Report.format_reason/1`. Continue runs it inside `preflight_stacked/1` against the
still-parked run (035 atomic continue), so a refusal leaves the run parked (US3-3). Shared
directories collapse by dedup (US3-4).

## R10. Credential readiness (FR-008)

**Decision**: `HarnessReadiness.check(description)` (edge module, called from the same
`preflight_stacked/1` step for each routed harness and from `Init.Prepare` for `--harness`):
`Harness.status/1` (wraps `Jido.Harness.status/1`: `installed and compatible`) and at least one of
`description.credentials.env` set non-empty or one of `description.credentials.login_files`
present under `$HOME`. Claude: env `CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN`,
login file `.claude/.credentials.json`. Refusal
`{:harness_credentials_missing, harness, names}`. No prompt is sent.

**Rationale**: `Jido.Harness` reports `authenticated: :unknown` for a cached login, so the
orchestrator's own file check is needed to refuse anything.

**Risk**: a Claude login stored only in the OS keychain is not a file; inside the container the
login is always the mounted `~/.claude` (feature 034), so this holds there. On the host (dev) the
check logs a warning instead of refusing, as `RuntimeNotice.container_warning/1` does.

## R11. Credential masking and inheritance (FR-011)

**Decision**: `CredentialMask` names = union of every description's `credentials.env` plus
`GH_TOKEN GITHUB_TOKEN`. Inheritance unchanged: sessions get the node env through `env_mode:
:overlay`; publishing variables are already deleted at boot (048). Helpers that run with a built
env (`PublishAuth.command_env/…`, `target_file.py`, `target_image.py`) are checked by extending
`session_env_inheritance_test` to every catalog credential.

## R12. `init --harness` / `--model` (FR-002a)

**Decision**: `scripts/autonomous init` accepts `--harness <name>` and `--model <m>`. The wrapper
validates both with `target_file.py harness-check --harness <h> [--model <m>]` (exit 2, before any
docker call); values reach `Init.Cli` through the existing input env. `Init.Prepare` runs
`HarnessReadiness.check/1` before the fetch (exit 90 class: new exit **93**, harness not ready).
Without the flags the init argv and request are byte-identical (default `claude`, model = Claude's
`init` default `opus`). `run.harness.init` and `run.models.init` are refused by both validators.

## R13. Console, report, PR body (FR-010) and the FR-012 boundary

**Decision**: Run Detail shows `data-harness` beside `data-model` on every attempt (old rows:
Claude Code); Configuration shows a route row per key with its `data-source`, and the live model
select lists the routed harness's `models.accepted` (free text with pattern validation when
`accepted` is empty). Report and PR body add a "Harnesses" line per phase **only when** a feature
ran any attempt on a harness other than `claude`.

**FR-012 boundary**: US5-1/US5-2 require the harness on every attempt, so Run Detail and
Configuration markup necessarily gain the harness for a Claude-only target. Argv, session
requests, image tags, report and PR body stay byte-identical. This is a deliberate exception to
FR-012's "console page" (precedent: 047's FR-022 exceptions); recorded in Complexity Tracking and
for `/speckit-analyze`.

## R14. Image

**Decision**: no Dockerfile or `target_image.py` change in 066 (spec assumption: only Claude Code
exists). `run.harness` is outside the image plan hash (`target_image.py` never reads `[run]`);
the existing hash-stability test gains a case with a `run.harness` table.

## R15. Constitution (FR-013)

**Decision**: 18.0.0 → **18.1.0** (MINOR: materially expanded guidance, nothing removed).
Principle V's `[run]` paragraph adds the harness routes to the per-run settings declared in the
file, captured with their source; Development Workflow's worktree bullet requires the integration
directory of each routed harness to travel in (instead of "the target's own `.claude/` content");
Technology Stack notes harness descriptions as data under `priv/harnesses/` and that
`claude-agent-acp` remains the only adapter in the image.
Sync Impact Report included.
