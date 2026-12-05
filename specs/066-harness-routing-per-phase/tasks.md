---

description: "Task list for feature 066 - Harness routing per phase"
---

# Tasks: Harness routing per phase

**Input**: Design documents from `/specs/066-harness-routing-per-phase/`

**Prerequisites**: plan.md, spec.md, research.md (R0-R15), data-model.md, contracts/ (`harness-description.md`, `target-file-run-harness.md`, `init-harness-options.md`), quickstart.md

**Tests**: Included. plan.md and quickstart.md require goldens (FR-012), parity tests (FR-004), the name guard (SC-003) and a stub-harness end-to-end test. Run everything with `mise exec -- mix test`; prefix git with `rtk`.

**Organization**: By user story. Foundational phase = catalog + literal removal (blocks all stories). Delivery order of plan.md is kept: constitution, catalog, literal removal with goldens first, routing, preflight, store/surfaces, e2e.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- Field citations use `data-model.md` + `Entity.field`; unchanged constraints are not restated.

## Path Conventions

Single Elixir project: `lib/autonomous/`, `test/autonomous/`, `priv/`, `config/`, `scripts/`, `docs/`. Paths per plan.md "Source Code".

---

## Phase 1: Setup

**Purpose**: Amend constitution first (plan.md delivery step 1); create empty shells.

- [X] T001 Amend `.specify/memory/constitution.md` to 18.1.0 per research.md R15 (Principle V `[run]` paragraph, Development Workflow worktree bullet, Technology Stack wording) with Sync Impact Report (FR-013)
- [X] T002 [P] Create `test/support/harnesses/stub.json` (name `stub`, provider `opencode`, own dir `.stub/skills`, invocation `$speckit-{command}`, distinct models/defaults, `checks` empty) conforming to `data-model.md` `HarnessDescription.*` and `contracts/harness-description.md`
- [X] T003 [P] Add `config :autonomous, :harness_dirs` (`priv/harnesses`) in `config/config.exs` and `+ test/support/harnesses` in `config/test.exs`; document `AUTONOMOUS_HARNESS_DIRS` for Python (R1)

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: One description per harness, read by Elixir and Python; every Claude literal becomes a field read with 065 bytes unchanged (FR-005, FR-012).

**⚠️ CRITICAL**: No user story work starts until this phase completes.

### Goldens first (FR-012)

- [X] T004 [P] Capture 065 goldens before any change: rendered bytes of every `priv/prompts/*.md` per phase (`test/autonomous/prompt_text_test.exs`), v3 request (`test/autonomous/harness_request_test.exs`), `run-defaults` JSON, image tag (`test/autonomous/target_image_py_test.exs`); confirm green on current code

### Catalog

- [X] T005 [P] Create `priv/harnesses/claude.json` with every value from `data-model.md` `HarnessDescription.*` Claude column and `contracts/harness-description.md` (`models.defaults` must equal today's `config/config.exs` and `Config` defaults incl. `init`)
- [X] T006 [P] Create `lib/autonomous/harness_description.ex`: struct + strict decode; enforce `HarnessDescription.name`, `HarnessDescription.invocation`, `HarnessDescription.models.defaults`, `HarnessDescription.models.pattern`, `HarnessDescription.approval`, `HarnessDescription.checks`, and `version = 1`; unknown field refused naming file and field; provider matched via `Atom.to_string/1` against `Jido.Harness.providers/0` (R3, no `String.to_atom/1`)
- [X] T007 Create `lib/autonomous/harness_catalog.ex` (depends T005, T006): read `:harness_dirs` once at boot into `:persistent_term`; `names/0`, `fetch/1`, `fetch!/1`, `default_name/0` (the one `"claude"` literal in `lib/`), `model_id/2` (via `HarnessDescription.models.resolvable` / `models.resolve_env`); duplicate name across dirs = boot error; start from `lib/autonomous/application.ex` before any child
- [X] T008 [P] Add catalog reader to `scripts/target_file.py` (same rules, `AUTONOMOUS_HARNESS_DIRS`, restricted regex subset), one default constant for `claude`, and `harness-check --harness <h> [--model <m>]` subcommand per `contracts/init-harness-options.md`
- [X] T009 [P] Create `test/autonomous/harness_catalog_test.exs` (accepts claude + stub, refuses malformed/unknown-field/duplicate/bad-default/unknown-provider) and `test/autonomous/harness_catalog_parity_test.exs` (Python and Elixir accept/refuse the same fixture files, FR-004)
- [X] T010 [P] Create `test/autonomous/harness_name_guard_test.exs`: greps `lib/` and `scripts/*.py` for `"claude"`/`:claude`/`"codex"`/`"gemini"`/`"antigravity"`; allowed only in `harness_catalog.ex` and `target_file.py`'s default constant; every other default goes through `HarnessCatalog.default_name/0` (SC-003; expected to fail until T011-T018 finish)

### Literal removal (each keeps T004 goldens green)

- [X] T011 [P] `lib/autonomous/harness.ex` + `lib/autonomous/session_request.ex`: drop `@provider :claude`; add `harness` field (`SessionRequest.harness`, default from catalog default); provider from description; add `Harness.status/1` wrapper over `Jido.Harness.status/1`; update `test/support/fake_acp.ex` to configure a second provider (`opencode`: `amp` refuses the `model` session option) for the stub
- [X] T012 [P] `lib/autonomous/harness/permission.ex` and `lib/autonomous/harness/events.ex`: headless exclusions from `HarnessDescription.headless_disallowed`; `Events.tool_name/2` from `HarnessDescription.tools.meta_key` / `tools.native`
- [X] T013 Replace the seven model-name sites of research.md R0 with catalog reads: `lib/autonomous/config.ex` (`@valid_models`, `model_id/1` -> `HarnessCatalog.model_id/2`, `@default_init_model`), `lib/autonomous/live_config.ex`, `lib/autonomous/web/live/config_live.ex` select, `scripts/target_file.py` `RUN_MODELS`; remove `:models` Claude defaults from `config/config.exs` (explicit values only). Error text for Claude stays `is not one of opus, sonnet`
- [X] T014 [P] Create `lib/autonomous/prompt_text.ex` (pure `render/2`, placeholders `{{tool:…}}`/`{{invoke:…}}` from `HarnessDescription.prompt_terms`; unknown placeholder = error) and convert the five prompts `priv/prompts/{analyze_remediation,attachments,attachments_specify,describe,headless_rule}.md`; `lib/autonomous/phase_request.ex` skill invocation from `HarnessDescription.invocation` (command names only in the skill map)
- [X] T015 [P] Create `test/autonomous/prompt_terms_coverage_test.exs`: every placeholder in `priv/prompts/*.md` exists in every catalog description's `prompt_terms`; and no prompt converted by T014 names a harness tool (any `tool:` key of any description) outside a `{{tool:…}}` placeholder
- [X] T016 [P] `lib/autonomous/credential_mask.ex`: names = union of all `HarnessDescription.credentials.env` + `GH_TOKEN GITHUB_TOKEN`; extend `test/autonomous/credential_mask_test.exs`
- [X] T017 [P] Gate wording-dependent checks by `HarnessDescription.checks`: `lib/autonomous/workspace_trust.ex`, `lib/autonomous/session_exit.ex`, `PhaseResult.stranded_background/1` callers; absent check returns its neutral value (R8); tests in `test/autonomous/` per existing file names
- [X] T018 [P] `lib/autonomous/cost.ex`: price via `HarnessCatalog.model_id/2` with the routed harness
- [X] T019 Run `mise exec -- mix test`; confirm T004 goldens unchanged and `harness_name_guard_test` green

**Checkpoint**: One description drives all Claude behaviour; bytes identical to 065.

---

## Phase 3: User Story 1 - Declare harnesses and route phases (Priority: P1) 🎯 MVP

**Goal**: `run.harness.default` / `run.harness.<key>` (file, run option, checkpoint) pick the harness per session.

**Independent Test**: With the stub harness, route `implement` to it, run a feature, check the harness used per session (spec US1 scenarios 1-6).

### Tests for User Story 1

- [X] T020 [P] [US1] `test/autonomous/harness_route_test.exs`: `resolve/2`, `routed/1`, `model/3` per `data-model.md` HarnessRoute; remediation takes the target phase default; a harness default never reaches another harness (FR-003)
- [X] T021 [P] [US1] `test/autonomous/harness_routing_run_test.exs`: stub harness over `FakeAcp`; implement on stub and rest on Claude; analyze/auto-remediation/remediation/describe use their own keys; default-only route; no `run.harness` = 065 behaviour (spec US1 1-4, 6)
- [X] T022 [P] [US1] Extend `test/autonomous/run_context_test.exs`/`setting_source` tests: precedence run option > checkpoint > file > `claude` for `RunContext.harness_default` and `RunContext.harness_routes`, sources `run.harness.<key>`; pre-066 record decodes to `claude`; resume/continue: a file route edited after the checkpoint does not change the recorded route, a resume run option does (spec US5-5)

### Implementation for User Story 1

- [X] T023 [P] [US1] Create `lib/autonomous/harness_route.ex` (pure `resolve/2`, `routed/1`, `model/3`) per data-model.md; fallback via `HarnessCatalog.default_name/0`, never a literal
- [X] T024 [US1] `lib/autonomous/run_defaults.ex`: decode `[run.harness]` (`RunDefaults.harness`), `keys/0` gains `run.harness.default` and per-routable-key entries, `app_env/1` carries routes; `run.harness.init` refused (depends T023)
- [X] T025 [US1] `lib/autonomous/run_context.ex` + `lib/autonomous/setting_source.ex`: add `RunContext.harness_default` and `RunContext.harness_routes` (11 -> 13 keys), `merge_detailed/2` precedence, sources; no table change
- [X] T026 [US1] Run option `harness: [default: …, <key>: …]` on `run/1`, `run_spec/2`, `resume/2`, `continue_run/1` in the facade (`lib/autonomous.ex`); refused on invalid with `{:run_harness_invalid, violations}` before anything is created (`contracts/target-file-run-harness.md`); resume follows model precedence (spec US5-5)
- [X] T027 [US1] Pass the route at every session site: `lib/autonomous/actions/run_feature_phase.ex`, `run_remediation.ex`, `run_auto_remediation.ex`, describe, `chunk_runner.ex`/`chunking.ex`; `SessionRequest.harness` and model from `HarnessRoute.model/3`
- [X] T028 [US1] `scripts/target_file.py` `run-defaults --repo` emits `"harness"` only when `[run.harness]` is present (JSON byte-identical otherwise); `AUTONOMOUS_RUN_DEFAULTS` path unchanged
- [X] T029 [US1] `init`: `scripts/autonomous` options `--harness`/`--model` (grammar, repeated/empty = exit 2, `harness-check` before docker, env `AUTONOMOUS_INIT_HARNESS`/`AUTONOMOUS_INIT_MODEL` omitted when unset); `lib/autonomous/init/cli.ex`, `prepare.ex`, `session.ex`, `PhaseRequest.build_init/1` per `contracts/init-harness-options.md` (spec US1-5, FR-002a); tests `container_init_cli_test`, `init/*_test`

**Checkpoint**: US1 works end to end with the stub harness (provider selection and recorded route; the stub still receives Claude prompt text until US4 T045); no-key targets unchanged.

---

## Phase 4: User Story 2 - Wrong declaration refused before anything starts (Priority: P1)

**Goal**: All violations in one block, exit 2, nothing created; both validators equal.

**Independent Test**: Each wrong declaration of `quickstart.md` §3; check exit, text, and no docker objects.

### Tests for User Story 2

- [X] T030 [P] [US2] Extend `test/autonomous/run_defaults_parity_test.exs` with every case of `contracts/target-file-run-harness.md` (unknown name, non-string, unknown key, `init`, non-table, model not accepted, auto-remediation model) (FR-004, spec US2-6)
- [X] T031 [P] [US2] Extend `test/autonomous/target_file_py_test.exs` and `container_target_file_cli_test.exs`: reason texts, collected block with closing line, exit 2, no container/image/volume/network created (SC-002); Claude-only `haiku` keeps text `is not one of opus, sonnet`
- [X] T032 [P] [US2] Extend `test/autonomous/target_image_py_test.exs`: a `run.harness` table leaves the image tag unchanged (FR-001, R14)

### Implementation for User Story 2

- [X] T033 [US2] `scripts/target_file.py`: validate `[run.harness]` per the contract table; cross-key rule validates `run.models.<key>` and `run.analyze.auto_remediation_model` against the routed harness after routes are known; one violation block (depends T028)
- [X] T034 [US2] `lib/autonomous/run_defaults.ex`: same cross-key validation in `decode/1`/`boot!/0` via `HarnessRoute.model/3`; `lib/autonomous/live_config.ex` validates live model edits against the phase's harness (edge case)
- [X] T035 [US2] `lib/autonomous/report.ex`: `format_reason/1` for `{:run_harness_invalid, …}`; spec US2-4 default-model behaviour covered by T020

**Checkpoint**: Wrong declarations refused identically on host and in container.

---

## Phase 5: User Story 3 - Target ready for every routed harness (Priority: P1)

**Goal**: Preflight and worktree require the integration dir and usable credentials of each routed harness, and no other.

**Independent Test**: Route one phase to the stub in a target without `.stub/skills`; start is refused, nothing created.

### Tests for User Story 3

- [X] T036 [P] [US3] Extend `test/autonomous/target_preflight_test.exs` and `worktree_test.exs`: missing dir refused with harness, dir, install hint; unrouted harness not required; shared dir passes once (spec US3-1, -2, -4)
- [X] T037 [P] [US3] `test/autonomous/harness_readiness_test.exs`: installed + env or login file; refusal `{:harness_credentials_missing, harness, names}`, no prompt sent; host warns instead of refusing (R10)
- [X] T038 [P] [US3] Extend continue/resume test (existing `continue_run` atomic tests): refusal after a new route leaves the run parked and byte-identical (spec US3-3, feature 035)

### Implementation for User Story 3

- [X] T039 [US3] `lib/autonomous/target_preflight.ex` and `lib/autonomous/worktree.ex`: replace fixed `.claude/skills` scaffold dir with `:integration_dirs` from `HarnessRoute.routed/1` (`HarnessDescription.integration.dir`, dedup); refusal `{:harness_integration_missing, harness, dir, hint}`
- [X] T040 [P] [US3] Create `lib/autonomous/harness_readiness.ex` (edge: `Harness.status/1` + credentials env/login files, no prompt)
- [X] T041 [US3] Wire both checks into the facade `preflight_stacked/1` (run, resume, continue, `run_spec/2`) and `Init.Prepare` step 0b (new exit 93, state dir removed); `Report.format_reason/1` renders `harness_integration_missing` and `harness_credentials_missing` (data-model.md refusal table)

**Checkpoint**: Unready targets fail at start, never at the artifact gate.

---

## Phase 6: User Story 4 - Each session speaks its harness's dialect (Priority: P1)

**Goal**: Invocation, tool words, approval and gated checks follow the routed description.

**Independent Test**: Build the request for one phase under Claude and stub; compare invocation line, approval, env.

### Tests for User Story 4

- [X] T042 [P] [US4] Extend `test/autonomous/prompts_test.exs`, `implement_prompt_test.exs`, `attachments_prompt_test.exs`, `issue_prompt_test.exs`: stub renders its invocation and tool terms; Claude bytes equal goldens (spec US4-1, -2)
- [X] T043 [P] [US4] Extend `test/autonomous/harness_permission_test.exs` and `harness_events_test.exs`: exclusions and tool-name mapping per description; wording checks skipped for a harness without them, gates still apply (spec US4-3, -4)
- [X] T044 [P] [US4] Extend `test/autonomous/session_env_inheritance_test.exs`: every catalog credential variable inherited by sessions and by no helper that does not need it (FR-011)

### Implementation for User Story 4

- [X] T045 [US4] Thread the routed description through `PhaseRequest` builders (all phases, implement chunks, remediation builders, describe, init) so `PromptText.render/2` and `invocation` use the session's harness, not the default
- [X] T046 [US4] `docs/harness-contract.md`: table of which checks apply per harness (R8)

**Checkpoint**: A route is honoured by the prompt and approval, not only by provider selection.

---

## Phase 7: User Story 5 - See and change which harness ran what (Priority: P2)

**Goal**: Store v12, Run Detail, Configuration, report and PR body show the harness.

**Independent Test**: Run a feature on two harnesses; read the four surfaces (spec US5).

### Tests for User Story 5

- [X] T047 [P] [US5] Migration test for schema v12 (append `speckit_phase_attempt.harness`; old rows `nil` read as `claude`; export field) in `test/autonomous/store/`
- [X] T048 [P] [US5] Web tests: Run Detail `data-harness` beside `data-model` (old attempt = Claude Code); Configuration route row with `data-source`; model select from routed harness; extend `design_contract_test` if markup adds tokens
- [X] T049 [P] [US5] `Report` and `PrText` tests: "Harnesses" line per phase only when a non-default-claude attempt exists; Claude-only output byte-identical (R13)

### Implementation for User Story 5

- [X] T050 [US5] Store v12: `lib/autonomous/store/{schema,migrations,records,export}.ex` add `:harness` appended last (migration 12); `PhaseAttempt.harness/1` maps `nil` -> `HarnessCatalog.default_name/0`; every attempt writer (phase, chunk, remediation, auto-remediation, describe) records it
- [X] T051 [US5] `lib/autonomous/web/live/run_detail_live.ex`, `lib/autonomous/web/live/config_live.ex`, `lib/autonomous/web/run_settings_view.ex`: harness per attempt, route rows with source, per-harness model select (free text + pattern when `accepted` empty)
- [X] T052 [US5] `lib/autonomous/report.ex` and `lib/autonomous/pr_text.ex`: harness note when any attempt ran on a harness other than `claude`

**Checkpoint**: All five stories functional.

---

## Phase 8: Polish & Cross-Cutting

- [X] T053 [P] Add `harness-routing` hook to `scripts/container-smoke.sh` (catalog loads via `bin/autonomous rpc 'Autonomous.HarnessCatalog.names()'`; readiness refusal with credentials masked)
- [X] T054 [P] Docs: `docs/runbook.md` (routes, init flags, exit 93, `:models` defaults moved note), `docs/container.md`, root `CLAUDE.md` section for feature 066 (store v12, constitution 18.1.0)
- [X] T055 Check the shipped surfaces against spec FR-010/FR-012 as narrowed at `/speckit-analyze`: only Run Detail and Configuration markup differs from 065; report and PR body byte-identical for Claude-only runs
- [X] T056 Run `mise exec -- mix compile` (warnings as errors), `mise exec -- mix format --check-formatted`, `mise exec -- mix test`
- [ ] T057 Validate `quickstart.md` §1-§6 (§4 real LedgerLite run by hand)

---

## Dependencies & Execution Order

- Phase 1 -> Phase 2 (T004 goldens before T011-T018; T007 after T005/T006; T019 closes phase).
- Phase 2 blocks all stories.
- US1 (T023-T029) first: introduces `HarnessRoute`, `RunContext` fields, session-site wiring.
- US2 depends on T024/T028 (decoder + JSON) but is otherwise independent.
- US3 depends on T023 (`routed/1`); US4 depends on T014, T027; US5 depends on T027 (session sites record harness) and T050 before T051/T052.
- Polish after desired stories.

Story order: US1 -> {US2, US3, US4 in parallel} -> US5.

## Parallel Examples

```text
Phase 2:  T005 + T006 + T008 + T010 | then T011 + T012 + T014 + T016 + T017 + T018
US1 tests: T020 + T021 + T022
US3:      T036 + T037 + T038 | T039 then T040 in parallel with T039 (different file)
```

## Implementation Strategy

- **MVP**: Phases 1-3 (US1). Stub-harness routing works; 065 behaviour intact.
- Then US2 + US3 (safe refusals), US4 (dialect), US5 (visibility), Polish.
- Gate after Phase 2: T004 goldens green. Gate after each story: its tests plus full suite.

## Notes

- Never `String.to_atom/1` on file content.
- No harness is added; only `claude.json` ships. `stub.json` is test-only.
- Commit after each task or logical group; use `rtk git`.
