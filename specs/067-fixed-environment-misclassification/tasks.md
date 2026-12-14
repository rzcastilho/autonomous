---

description: "Task list for 067: fixed-environment guidance misclassification"
---

# Tasks: Fixed-environment guidance stops misclassifying project dependencies and declared capabilities

**Input**: Design documents from `/specs/067-fixed-environment-misclassification/`
(spec.md, plan.md, research.md, data-model.md, contracts/, quickstart.md)

**Tests**: Included. Spec SC-003/SC-004 and the contracts' "Guarantees (tested)" sections require them.
Write each story's tests first and see them fail before implementing.

**Toolchain**: every Elixir command through `mise exec --`. `warnings_as_errors` is on.

## Format: `[ID] [P?] [Story?] Description`

- **[P]**: can run in parallel (different files, no dependency on an unfinished task)
- **[US1]/[US2]/[US3]**: user story from spec.md
- All paths are relative to the repository root

---

## Phase 1: Setup

- [X] T001 Record the baseline: run `mise exec -- mix compile` and `mise exec -- mix test`, and note any pre-existing failures so later runs are compared against them (no file change)

---

## Phase 2: Foundational (capability table; blocks US2 and US3, not US1)

**Purpose**: the pure capability table, its single-source guard and the one edge read.

- [X] T002 [P] Add the read-only `registry` subcommand to `scripts/capabilities.py` per `contracts/capability-registry-parity.md` §1 (from `REGISTRY`, `sort_keys=True`, variables in registry order, exit 0, reads no recipe script; `variables` subcommand unchanged)
- [X] T003 [P] Write failing `test/autonomous/capability_test.exs` covering `data-model.md` `Capability.name`, `Capability.variables`, `Capability.path_suffix`, `Capability.aliases`: `all/0` and `fetch/1` in order web, desktop, android, docker; `on/1` for `nil`, all-off and each capability; `declared/0` returning `nil` when `:declared_environment` app env is unset or malformed; `match/2` for every alias in `contracts/declared-capability-escalation.md` §2, normalisation (trim, downcase, one trailing `@<version>`, leading scope `@` kept), off capability → `:none`, unknown name → `:none`, `playwright@<other version>` with `web` on → `:none`, declared version → `{:ok, :web}`
- [X] T004 [P] Write failing `test/autonomous/capability_registry_parity_test.exs` per `contracts/capability-registry-parity.md` §2 (`python3 -I scripts/capabilities.py registry` equals `Autonomous.Capability.all/0`; `path_suffix` joined with `:`; name order equals `capabilities.py` `NAMES`; follow the invocation style of `test/autonomous/harness_catalog_parity_test.exs`)
- [X] T005 Create pure module `lib/autonomous/capability.ex` (`all/0`, `fetch/1`, `on/1`, `match/2`, and `declared/0` as the only edge read via `DeclaredEnvironment.current/0`) with rows per `data-model.md` `Capability.name`/`Capability.variables`/`Capability.path_suffix` and aliases per `Capability.aliases`; matching rules in `data-model.md` "Validation rules". T003 and T004 pass

**Checkpoint**: capability table guarded against the registry.

---

## Phase 3: User Story 1 - Project dependencies are installed, not escalated (P1) 🎯 MVP

**Goal**: the fixed-environment note permits project-lockfile installs and keeps 063's prohibitions.

**Independent Test**: build `:implement`, `:converge` and remediation prompts; each states that project dependencies install into the worktree and are never a missing dependency, and still forbids system installs.

- [X] T006 [US1] Extend the "fixed-environment note (063)" describe block in `test/autonomous/phase_request_test.exs` with failing assertions for both builders per `contracts/session-prompt.md` §4: 063's statements stay, plus project dependencies allowed (FR-001), new package only when recorded in the committed manifest and lockfile, "the environment" defined as system packages, toolchains and declared capabilities (FR-002), name the system dependency when a project install fails on it (FR-003), look at the advertised location, resume check at the advertised location (FR-008); other phases' prompts carry none of it
- [X] T007 [US1] Rewrite `priv/prompts/fixed_environment.md` per `contracts/session-prompt.md` §2, keeping the opening words "The environment of this session is fixed" (asserted by `test/autonomous/phase_request_test.exs` and `test/autonomous/feature_runner_test.exs`) and no harness-specific literal
- [X] T008 [US1] Re-record the golden bytes deliberately: `UPDATE_GOLDEN=1 mise exec -- mix test test/autonomous/golden_065_test.exs` for `test/fixtures/golden_065/requests.json`, and copy the rendered new pack to `test/fixtures/golden_065/prompts/fixed_environment.md` (that test case does not honour `UPDATE_GOLDEN`). Verify with `git diff test/fixtures/golden_065` that only implement, converge and remediation entries in `requests.json` and the one prompt file changed, and that `image_tag.txt` and `run_defaults.json` are untouched
- [X] T009 [US1] Run `mise exec -- mix test test/autonomous/phase_request_test.exs test/autonomous/implement_prompt_test.exs test/autonomous/golden_065_test.exs test/autonomous/prompt_terms_coverage_test.exs test/autonomous/harness_name_guard_test.exs test/autonomous/feature_runner_test.exs` and fix failures

**Checkpoint**: US1 alone removes the most frequent wrong escalation.

---

## Phase 4: User Story 2 - Sessions look where the image puts declared capabilities (P1)

**Goal**: a capability note after the fixed-environment note, only when a capability is declared.

**Independent Test**: build prompts with `capabilities:` set to each of the 16 combinations; each names exactly the ones on; `nil`/all-off adds nothing.

Depends on Phase 2; same files as US1 (`phase_request_test.exs`), so do after Phase 3.

- [X] T010 [P] [US2] Write failing `test/autonomous/capability_note_test.exs` per `contracts/session-prompt.md` §3–§4: `""` for `nil`/all-off; for all 16 combinations of `%DeclaredEnvironment.Capabilities{}` header present iff at least one on, bullets exactly the ones on in registry order, each naming every variable and value of its `Autonomous.Capability` row (and `path_suffix` directories for android); web bullet carries the declared version, download-off statement and `image.capabilities.web.playwright`; desktop bullet names `DISPLAY` and `xvfb-run` (template prose, §3); `engine_note?: true` makes the docker bullet only point to the container-engine note (no `DOCKER_HOST`, `compose`, `buildx`, mount/port/cleanup rule); `engine_note?: false` gives the full docker bullet naming `DOCKER_HOST`
- [X] T011 [P] [US2] Add failing tests to `test/autonomous/phase_request_test.exs` per `contracts/session-prompt.md` §1 and §4: `:capabilities` option on `build/3` and `build_remediation/3`; placement after fixed environment and before container engine / attachments; only `:implement`, `:converge`, remediation; `nil`, all-off and malformed declared env produce the same bytes as `capabilities: nil`; docker on with `container_engine: true` contains "Bind-mount", "reserved" and `DOCKER_HOST` exactly once each (FR-007); docker on in a `build_remediation/3` prompt names `DOCKER_HOST` once
- [X] T012 [US2] Create header `priv/prompts/capabilities.md` (`contracts/session-prompt.md` §3) and register `capabilities` in the pack list in `lib/autonomous/prompts.ex`
- [X] T013 [US2] Create pure module `lib/autonomous/capability_note.ex` with `render(caps, opts)` (option `:engine_note?`) returning `""` or header plus generated bullets, interpolating variable names and values from `Autonomous.Capability` and the version from `caps.web` (`data-model.md` "Capability note"). T010 passes
- [X] T014 [US2] In `lib/autonomous/phase_request.ex` add the `:capabilities` option (default `Keyword.get_lazy(opts, :capabilities, &Capability.declared/0)`) and `append_capabilities/3` (phases `:implement`, `:converge`, `:remediation`) between `append_fixed_environment` and `append_container_engine` in `build/3`, and after the fixed-environment note in `build_remediation/3`; document the option in the moduledoc/`@doc` list. T011 passes and `golden_065_test` stays green

**Checkpoint**: US1 + US2 remove both causes of the 2026-12-13 incident.

---

## Phase 5: User Story 3 - A `## NEEDS HUMAN` naming a declared capability is caught (P2)

**Goal**: the escalation is unchanged but carries a saved declared-capability annotation, shown on every surface.

**Independent Test**: classify a `spec.md` block naming `playwright` with `web` on (3-tuple, annotated) and off (063's 2-tuple, identical rendering).

Depends on Phase 2 only.

### Tests (write first)

- [X] T015 [P] [US3] Add failing tests to `test/autonomous/needs_human_test.exs` for `missing_dependencies_reason/1` over `data-model.md` signals `missing_dependencies` and `declared_capabilities`: without the key → 063 2-tuple; with it → `{:needs_human, {:missing_dependencies, names, [declared_capabilities: pairs]}}`
- [X] T016 [P] [US3] Add failing tests to `test/autonomous/needs_human/scan_test.exs` for `classify/3` per `contracts/declared-capability-escalation.md` §1 and §5: `nil` without marker; no `declared_capabilities` key when caps are `nil`/off/no alias; mixed names annotate only matches, in `names` order; `playwright@1.66.0` against `web = "1.65.2"` not annotated
- [X] T017 [P] [US3] Add failing annotated cases (`web` on, `playwright`) to `test/autonomous/pipeline_test.exs`, `test/autonomous/chunking_test.exs` (row M), `test/autonomous/chunk_runner_test.exs` (key copied into chunk signals), `test/autonomous/analyze_runner_test.exs`, `test/autonomous/feature_runner_test.exs` (remediation terminal; escalated, not retried, run parks) and `test/autonomous/phase_step_test.exs` (never retried)
- [X] T018 [P] [US3] Add failing annotated cases to `test/autonomous/run_feature_phase_test.exs`, `test/autonomous/run_remediation_test.exs` and `test/autonomous/actions/run_auto_remediation_test.exs`: with `:declared_environment` app env listing `web`, `last_signals` carries `declared_capabilities` (restore env as found; delete the key if it was unset)
- [X] T019 [P] [US3] Add failing tests to `test/autonomous/report_test.exs` for the 3-tuple string in `contracts/declared-capability-escalation.md` §4 (one and several pairs); existing 2-tuple assertions unchanged
- [X] T020 [P] [US3] Write failing `test/autonomous/web/declared_capability_view_test.exs` (`items/1` gives one item per pair with name and `image.capabilities.<cap>`; `[]` for every other reason; `reason_line/1` gives the 063 names-only string for the 3-tuple and `nil` for every other reason) and add failing cases to `test/autonomous/web/escalations_live_test.exs` (`[data-declared-capabilities]` present only for the 3-tuple; for the 3-tuple, `[data-divert-reason]` shows `needs human — missing dependencies: …` with no `declared_capabilities` / `{` text, and `image.capabilities.` appears only inside `[data-declared-capabilities]`; 2-tuple reason line byte-identical to today; render unchanged after `:declared_environment` app env changes, FR-009a) and `test/autonomous/web/run_detail_live_test.exs` (3-tuple renders the `Report` string)

### Implementation

- [X] T021 [US3] Add pure `missing_dependencies_reason/1` to `lib/autonomous/needs_human.ex` building the terms in `data-model.md` "Escalation reason" from `missing_dependencies` and `declared_capabilities` (never present empty). T015 passes
- [X] T022 [US3] Add `classify/3` (`worktree, feature, caps`) to `lib/autonomous/needs_human/scan.ex`, returning `nil` or the signal map using `Capability.match/2`, setting `declared_capabilities` only when non-empty; keep `missing_dependencies/2`. T016 passes
- [X] T023 [US3] Switch the classification call sites to `Scan.classify(worktree, feature, Capability.declared())`: `classify_after_drift` in `lib/autonomous/actions/run_feature_phase.ex` (keep `spec_has_needs_human?/2` on `missing_dependencies/2`), `lib/autonomous/actions/run_remediation.ex`, `lib/autonomous/actions/run_auto_remediation.ex`; gate order unchanged. T018 passes
- [X] T024 [US3] Build the reason through `NeedsHuman.missing_dependencies_reason/1` at every escalation site and carry the key: `lib/autonomous/pipeline.ex` (and its signal typespec), `lib/autonomous/chunking.ex` row M (and typespecs), `lib/autonomous/chunk_runner.ex` (copy `:declared_capabilities` with `:missing_dependencies`), `lib/autonomous/analyze_runner.ex`, `lib/autonomous/feature_runner.ex` `remediation_terminal/1`; `lib/autonomous/phase_step.ex` unchanged. T017 passes
- [X] T025 [P] [US3] Add the 3-tuple `format_reason/1` clause to `lib/autonomous/report.ex`: `needs human — missing dependencies: <names> (declared capability: <name> → <cap>, …)`; leave the 2-tuple clauses untouched. T019 passes
- [X] T026 [US3] Create pure `lib/autonomous/web/declared_capability_view.ex` with `items/1` and `reason_line/1` (3-tuple → `Report.format_reason/1` of the 2-tuple projection `{:needs_human, {:missing_dependencies, names}}`; anything else → `nil`), reading only the saved reason term. After T025
- [X] T027 [US3] Render the annotation: in `lib/autonomous/web/live/escalations_live.ex` render the divert reason line and the checkpoint `reason` cell through `DeclaredCapabilityView.reason_line/1`, falling back to the existing `format_value/1` when it returns `nil`, and add the `[data-declared-capabilities]` line under the divert reason (mono name and key, sans text per `contracts/declared-capability-escalation.md` §4, existing classes/tokens only, no `inspect/1`); in `lib/autonomous/web/live/run_detail_live.ex` make `format_legacy_reason/1` delegate the 3-tuple to `Report`. T020 passes and `test/autonomous/web/design_contract_test.exs` stays green

**Checkpoint**: all three stories work; 063 tests pass unchanged (SC-004).

---

## Phase 6: Polish & cross-cutting

- [X] T028 [P] Add a "Missing dependency that names a declared capability" section to `docs/runbook.md` (FR-014; research.md R8): reading the annotation, checking the image, resume with `resume/2` versus a real one (edit `.autonomous.toml`, restart, `continue_run/1`), and the alias table from `contracts/declared-capability-escalation.md` §2
- [X] T029 [P] Update the fixed-environment paragraph in `docs/enforcement.md` (project dependencies are not the environment; capability note; annotation is informational)
- [X] T030 [P] Amend `.specify/memory/constitution.md` 18.1.0 → 18.2.0: Principle III fixed-environment bullet per research.md R7, prepend a Sync Impact Report, update the version/date footer; Principle V untouched (FR-013)
- [X] T031 [P] Add a short "Fixed-environment misclassification (feature 067)" section to `CLAUDE.md` and update the latest feature number (066 → 067) in its "What this is" paragraph
- [X] T032 Run `quickstart.md` §1: `mise exec -- mix compile`, `mise exec -- mix test`, `python3 -I scripts/capabilities.py registry`; confirm no store migration was added (FR-012) and compare with the T001 baseline
- [X] T033 Run `quickstart.md` §2 console check (SC-005)
- [ ] T034 Run `quickstart.md` §3 incident replay (SC-001): manual, needs the container and a real harness session and spends money, so confirm with the operator first; if not run, report SC-001 as unverified

---

## Dependencies & Execution Order

- **Setup (T001)** → everything.
- **Foundational (T002–T005)**: blocks US2 and US3. US1 does not need it.
- **US1 (T006–T009)**: independent; MVP.
- **US2 (T010–T014)**: after Foundational and after US1 (shares `phase_request_test.exs` and the golden bytes).
- **US3 (T015–T027)**: after Foundational; independent of US1 and US2.
- **Polish (T028–T034)**: after the stories it documents.

Within stories: tests first. T021 → T022 → T023, T024. T025 → T026 → T027 (`reason_line/1` calls `Report.format_reason/1`).

## Parallel Opportunities

- Foundational: T002, T003, T004 together, then T005.
- US1: none (one test file, one prompt, then golden).
- US2: T010 and T011 together; T012 → T013 → T014.
- US3: T015–T020 together; then T025 → T026 alongside T021–T024.
- Polish: T028–T031 together.
- US3 can be built by a second worker while US1/US2 are in progress.

## Parallel Example: User Story 3

```bash
Task: "Failing tests for missing_dependencies_reason/1 in test/autonomous/needs_human_test.exs"
Task: "Failing tests for classify/3 in test/autonomous/needs_human/scan_test.exs"
Task: "Failing 3-tuple tests in test/autonomous/report_test.exs"
Task: "Failing view tests in test/autonomous/web/declared_capability_view_test.exs"
```

## Implementation Strategy

1. **MVP**: T001, then US1 (T006–T009). Prompt-only change that removes the most frequent wrong escalation.
2. **Complete the P1 fix**: Foundational + US2. Both incident causes gone.
3. **Backstop**: US3.
4. **Close out**: docs, constitution, quickstart.
