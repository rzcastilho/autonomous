# Implementation Plan: Harness routing per phase

**Branch**: `066-harness-routing-per-phase` | **Date**: 2026-12-01 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/066-harness-routing-per-phase/spec.md`

## Summary

Gather everything the orchestrator knows about Claude Code into one data file,
`priv/harnesses/claude.json`, read by an Elixir catalog and by the host validator, and add the
routing keys `run.harness.default` / `run.harness.<key>` (file, run option, checkpoint) plus
`init --harness/--model`. Every Claude literal (provider atom, seven model-name sites, defaults,
`.claude/skills`, `/speckit-` invocation, tool words in prompts, headless exclusions, masked
credentials, wording-dependent checks) becomes a field read. Routes resolve per key with the
precedence models already follow; the phase attempt records its harness (store schema v12).
Preflight requires the integration directory and usable credentials of every routed harness.
No harness is added: with only `claude.json` shipped, every argv, session request, prompt, image
tag, report and PR body is byte-identical to 065. A stub harness, registered only in tests, proves
routing.

**What this replaces (simplicity)**: removes `@provider :claude`, seven model-name lists, the
Claude defaults in `config/config.exs`, `@default_init_model`, `@scaffold_dirs`'s `.claude/skills`,
the fixed skill map, `@headless_disallowed`, `CredentialMask`'s Claude names and the literal tool
words and invocations in five prompts. Adds: one JSON file, `HarnessCatalog` + `HarnessDescription` (load/validate),
pure `HarnessRoute` and `PromptText`, edge `HarnessReadiness`, two `RunContext` fields, one store
column, one Python reader in `target_file.py`. No new process, table, image layer or Compose file.

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 (mise), Python ≥ 3.11 stdlib (`target_file.py`), POSIX
`sh`/bash (`scripts/autonomous`).

**Primary Dependencies**: unchanged (`jido_harness` @ `f810a4c`, Phoenix LiveView, Mnesia). Elixir
stdlib `JSON` for the description files.

**Storage**: Mnesia schema **v12** (append `speckit_phase_attempt.harness`); `RunContext`
gains two keys inside the existing `speckit_run_settings` maps.

**Testing**: `mise exec -- mix test` (hermetic; stub harness over `FakeAcp`), parity tests between
Python and Elixir validators, `scripts/container-smoke.sh harness-routing` by hand.

**Target Platform**: Linux container (`scripts/autonomous`); host for dev/test.

**Project Type**: Elixir/OTP service + LiveView console + container wrapper.

**Performance Goals**: catalog read once at boot (`:persistent_term`); no per-session file IO.

**Constraints**: FR-012 byte-identity for argv, requests, prompts, image tag, report, PR body;
`String.to_atom/1` banned on file content; one module branches on harness names (SC-003);
`warnings_as_errors`.

**Scale/Scope**: ~25 `lib/` modules touched (`Harness`, `Harness.{Events,Permission}`,
`SessionRequest`, `PhaseRequest`, `Config`, `LiveConfig`, `RunDefaults`, `RunContext`,
`SettingSource`, `TargetPreflight`, `Worktree`, `CredentialMask`, `WorkspaceTrust`, `SessionExit`,
`PhaseResult` callers, `Cost`, `Report`, `PrText`, `Store.{Schema,Migrations,Records,Export}`,
`Init.{Cli,Prepare,Session}`, `Web.{ConfigLive,RunDetailLive,RunSettingsView}`),
5 prompt files, `target_file.py`, `scripts/autonomous` (init options), docs, constitution.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|---|---|---|
| I. Pure core, isolated contracts | PASS | `HarnessRoute`, `PromptText`, `HarnessDescription` validation are pure; `Harness` stays the only module naming `Jido.Harness`; `Pipeline`, `Release`, `Feature`, `Ledger` untouched. |
| II. Fail loud at boundaries | PASS | Malformed description stops boot; wrong route/model refused on host and in container with the same rules (parity test); missing integration dir and missing credentials refused before any run; old records load as Claude Code. No retired name added. |
| III. Container-bounded execution | PASS | No new privilege, mount or variable; approval means stays the 065 responder; credential names masked from the catalog; `run.harness` outside the image plan. |
| IV. Cost transparency | PASS | `model_id` per harness keeps the tokens tier priced per model; no budget reintroduced. |
| V. Human-in-the-loop | PASS + **AMEND** | Gates unchanged. `[run]` paragraph lists harness routes among file-declarable per-run settings, captured with source (R15). |
| VI. Idiomatic Elixir/OTP | PASS | Catalog in `:persistent_term` read at boot, no GenServer; tagged tuples for refusals. |
| VII. Operator surfaces tell the truth | PASS | Harness shown on every attempt and route with source; old attempts shown as Claude Code because they were. |
| Development Workflow | **AMEND** | Worktree bullet: the routed harnesses' integration directories travel in, not "the target's own `.claude/` content". |
| Technology Stack | **AMEND** (wording) | Harness descriptions are data under `priv/harnesses/`; image unchanged. |
| Quality & Test Discipline | PASS | Stub harness test-only; real CLI only under `--include integration`. |

Amendment → constitution **18.1.0** (MINOR) with Sync Impact Report (FR-013), landed before the
code that changes the scaffold rule.

Post-design re-check: PASS, with one recorded exception (Complexity Tracking row 1).

## Project Structure

### Documentation (this feature)

```text
specs/066-harness-routing-per-phase/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── harness-description.md
│   ├── target-file-run-harness.md
│   └── init-harness-options.md
└── tasks.md            # /speckit-tasks
```

### Source Code (repository root)

```text
priv/harnesses/claude.json                       # NEW: the one Claude Code description
priv/prompts/{analyze_remediation,attachments,attachments_specify,describe,headless_rule}.md
                                                 # tool words / invocations → {{tool:…}} {{invoke:…}}
config/config.exs                                # :models defaults removed (moved to claude.json); :harness_dirs
config/test.exs                                  # :harness_dirs += test/support/harnesses
lib/autonomous/
├── harness_catalog.ex                           # NEW: load/validate/persistent_term; names/fetch/model_id
├── harness_description.ex                       # NEW: struct + strict decode
├── harness_route.ex                             # NEW pure: resolve/routed/model
├── harness_readiness.ex                         # NEW edge: installed + credentials, no prompt
├── prompt_text.ex                               # NEW pure: placeholder render
├── harness.ex                                   # provider from description; drop @provider
├── harness/{events,permission}.ex               # tools.meta_key/native; headless_disallowed from description
├── session_request.ex, phase_request.ex         # :harness; invocation template; PromptText
├── config.ex, live_config.ex                    # explicit models only; validation via route
├── run_defaults.ex, run_context.ex, setting_source.ex   # harness keys, precedence, sources
├── target_preflight.ex, worktree.ex             # :integration_dirs
├── credential_mask.ex                           # names from catalog
├── workspace_trust.ex, session_exit.ex, phase_result.ex callers   # gated by description.checks
├── cost.ex                                      # model_id via catalog
├── report.ex, pr_text.ex                        # new reasons; harness note when non-claude
├── store/{schema,migrations,records,export}.ex  # v12 :harness
├── actions/{run_feature_phase,run_remediation,run_auto_remediation}.ex, describe.ex, chunk_runner.ex
│                                                # route + record harness
├── init/{cli,prepare,session}.ex                # --harness/--model input, readiness (exit 93)
└── web/{live/config_live,live/run_detail_live,run_settings_view}.ex   # routes, harness per attempt
scripts/target_file.py                           # catalog reader, [run.harness], harness-check
scripts/autonomous                               # init --harness/--model
scripts/container-smoke.sh                       # harness-routing hook
test/support/harnesses/stub.json                 # NEW test-only harness (provider opencode → FakeAcp)
test/support/fake_acp.ex                         # configure a second provider
test/autonomous/{harness_catalog,harness_catalog_parity,harness_route,harness_readiness,
                 harness_name_guard,prompt_text,prompt_terms_coverage,harness_routing_run}_test.exs  # NEW
docs/harness-contract.md (checks per harness), docs/runbook.md, docs/container.md,
CLAUDE.md, .specify/memory/constitution.md
```

**Structure Decision**: single Elixir project, existing layout. Harness data lives in `priv/`
beside the prompts it renders; the catalog sits beside `harness.ex`.

## Delivery order

1. Constitution 18.1.0.
2. Catalog: `claude.json`, `HarnessDescription`, `HarnessCatalog`, Python reader, parity test,
   name guard (failing until step 3 ends). Gate: catalog equals today's literals.
3. Literal removal with goldens first (FR-012): provider, models/defaults, invocation +
   `PromptText`, permission, events, mask, checks. Gate: 065 goldens unchanged.
4. Routing: `RunDefaults`/`target_file.py` `[run.harness]` + cross-key model rule, `RunContext`,
   `SettingSource`, `HarnessRoute`, run option; every session site passes the route (US1, US2).
5. Preflight dirs + readiness (US3, FR-008); init flags (FR-002a).
6. Store v12 and surfaces (US5).
7. Stub-harness end-to-end test (US1 independent test), docs, smoke, one LedgerLite run.

## Risks

- **Prompt byte-identity**: placeholders must render today's bytes for Claude; a golden over every
  prompt file guards it (step 3 before step 4).
- **Model rule shared by two regex engines**: restricted subset, parity-tested; Claude uses no
  pattern.
- **Keychain-only Claude login on the host** fails the file check: host logs a warning instead of
  refusing (R10); the container always has the mounted file.
- **Default models moved out of `config.exs`**: any app env override of `:models` in deployments
  becomes an explicit choice (validated against the route). Documented in the runbook.
- **Stub provider `opencode`** must stay in the pinned harness; a SHA bump that drops it fails the
  catalog test loudly.

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| FR-012 "console page byte-identical" not met for Run Detail and Configuration | US5-1/US5-2 require the harness on every attempt (old ones as Claude Code) and the route source on Configuration; both are absent today | Showing the harness only when non-Claude would hide which harness ran what, against Principle VII and US5-2. Argv, requests, prompts, image tag, report and PR body stay byte-identical. Resolved at `/speckit-analyze`: spec FR-012 narrowed to those, FR-010 limits the report/PR note to non-`claude` attempts |
| Exit code 93 added to `init` | A harness with no usable credentials must refuse before the fetch (FR-008 for init) | Reusing 90 (publishing credential) would name the wrong credential |
