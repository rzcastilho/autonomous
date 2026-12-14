# Implementation Plan: Fixed-environment guidance stops misclassifying project dependencies and declared capabilities

**Branch**: `067-fixed-environment-misclassification` | **Date**: 2026-12-13 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/067-fixed-environment-misclassification/spec.md`

## Summary

Feature 063's fixed-environment note made sessions treat a fresh worktree's missing project packages and
a declared capability's non-default location as "missing dependencies" (incident 2026-12-13,
guitar-ritual r000012: `{:needs_human, {:missing_dependencies, ["playwright"]}}` with `web` declared).
Three changes:

1. **Prompt (P1)**: rewrite `priv/prompts/fixed_environment.md` — the environment is system packages,
   toolchains and declared capabilities; project dependencies install from the committed
   manifest/lockfile into the worktree (new ones only when recorded there); name the system dependency
   when a project install fails on one; check advertised locations, also on resume. 063's prohibitions
   stay verbatim.
2. **Capability note (P1)**: a new block after the fixed-environment note, for the same three session
   kinds, only when the declared environment (054/055) lists a capability on. Locations come from a new
   pure `Autonomous.Capability` table guarded equal to `scripts/capabilities.py` `REGISTRY` by a parity
   test (new read-only `capabilities.py registry`). Docker usage rules stay in the 046 engine note.
3. **Backstop (P2)**: `NeedsHuman.Scan.classify/3` matches listed names against a fixed alias list of
   the capabilities on and saves the matches in the escalation reason
   (`{:needs_human, {:missing_dependencies, names, [declared_capabilities: pairs]}}`); no match keeps
   063's 2-tuple byte-for-byte. Escalation behaviour unchanged (never retried, run parks). `Report`,
   Run Detail and Escalations render the annotation from the saved term.

Constitution 18.1.0 → 18.2.0 (Principle III fixed-environment bullet). No store change.

## Technical Context

**Language/Version**: Elixir 1.20.2 / OTP 28.5.0.6 (mise); Python ≥ 3.11 stdlib for `scripts/capabilities.py`

**Primary Dependencies**: existing only — Jido/`jido_harness` (untouched), Phoenix LiveView (console)

**Storage**: Mnesia store, schema v12, **unchanged**; the annotation lives inside existing `reason` terms

**Testing**: ExUnit (`mise exec -- mix test`), hermetic; parity test shells to `python3 -I`; SC-001 replay is manual (quickstart §3)

**Target Platform**: orchestrator container (`scripts/autonomous`), host runs for dev

**Project Type**: OTP application + LiveView console + host Python helpers

**Performance Goals**: n/a (one extra pure match per escalation; one string build per prompt)

**Constraints**: `warnings_as_errors`; FR-010/FR-011 byte-identity when nothing matches / nothing declared; prompts outside implement/converge/remediation byte-identical; no target/worktree read beyond 063's `spec.md` scan (052, 066); design-contract guard green

**Scale/Scope**: ~2 new pure modules, 1 view module, 2 prompt packs, ~10 touched modules, 1 Python subcommand, docs + constitution

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Check | Status |
|-----------|-------|--------|
| I Pure core, isolated contracts | `Capability`, `CapabilityNote`, `NeedsHuman.missing_dependencies_reason/1`, `Web.DeclaredCapabilityView` pure; the only reads are `Capability.declared/0` (app env, via `DeclaredEnvironment.current/0`) and the existing `Scan` file read. No harness contract touched. | PASS |
| II Fail loud at boundaries | Malformed/absent declared env ⇒ no note (spec-mandated, same as 054's "unavailable"); registry drift fails the parity test loudly; no new silent default for escalations. | PASS |
| III Container-bounded, one target file, fixed environment | No new target read (capability facts from the boot-captured declared env, never the checkout). Sessions still offered no way to install system packages/toolchains; project-dependency installs into the worktree are stated as outside "the environment" — **amendment to Principle III wording** (MINOR, R7). | PASS (with amendment) |
| IV Cost transparency / drain | Untouched. | PASS |
| V Human-in-the-loop escalation | Every `## NEEDS HUMAN` still escalates, never retried, orchestrator never edits it; the annotation is informational only. | PASS |
| VI Idiomatic Elixir/OTP | Plain modules, pattern-matched clauses, no new processes. | PASS |
| VII Operator surfaces tell the truth | Annotation read from the saved term (receipt), real identifiers (`image.capabilities.web`), mono names, no new color/token; `G-inspect` respected. | PASS |
| Quality & test discipline | Tests per contract §§ guarantees; 063 suite unchanged. | PASS |
| Governance | Sync Impact Report + 18.2.0 bump; runbook/enforcement/CLAUDE.md updated. | PASS |

Post-design re-check (after Phase 1): unchanged — PASS. No Complexity Tracking entries.

## Project Structure

### Documentation (this feature)

```text
specs/067-fixed-environment-misclassification/
├── plan.md              # This file
├── research.md          # Phase 0 (R1–R8)
├── data-model.md        # Phase 1
├── quickstart.md        # Phase 1
├── contracts/
│   ├── session-prompt.md                    # fixed-environment rewrite + capability note
│   ├── declared-capability-escalation.md    # classify, aliases, reason term, rendering
│   └── capability-registry-parity.md        # capabilities.py registry + parity test
└── tasks.md             # Phase 2 (/speckit-tasks)
```

### Source Code (repository root)

```text
priv/prompts/
├── fixed_environment.md         # rewritten (contracts/session-prompt.md §2)
└── capabilities.md              # new header (§3)

lib/autonomous/
├── capability.ex                # new, pure: registry rows, aliases, on/1, match/2; declared/0 edge read
├── capability_note.ex           # new, pure: render/2
├── prompts.ex                   # register "capabilities" pack
├── phase_request.ex             # :capabilities option, append_capabilities/3 (build/3, build_remediation/3)
├── needs_human.ex               # missing_dependencies_reason/1
├── needs_human/scan.ex          # classify/3
├── actions/run_feature_phase.ex # classify_after_drift → Scan.classify/3
├── actions/run_remediation.ex   # Scan.classify/3
├── actions/run_auto_remediation.ex
├── pipeline.ex                  # reason via missing_dependencies_reason/1
├── chunking.ex                  # row M via helper
├── chunk_runner.ex              # copy :declared_capabilities
├── analyze_runner.ex            # helper
├── feature_runner.ex            # remediation_terminal/1 helper
├── report.ex                    # 3-tuple format_reason clause
└── web/
    ├── declared_capability_view.ex      # new, pure
    └── live/
        ├── escalations_live.ex          # [data-declared-capabilities] line
        └── run_detail_live.ex           # delegate 3-tuple to Report

scripts/capabilities.py          # new `registry` subcommand (read-only)

test/autonomous/
├── capability_test.exs                       # new (aliases, normalisation, version rule)
├── capability_note_test.exs                  # new (16 combinations, docker/engine no-dup)
├── capability_registry_parity_test.exs       # new
├── phase_request_test.exs / implement_prompt_test.exs   # fixed-env text, placement, byte-identity
├── needs_human_test.exs, needs_human/scan_test.exs      # reason helper, classify/3
├── pipeline_test.exs, chunking_test.exs, report_test.exs
├── (analyze_runner / feature_runner / chunk_runner tests touching 063 escalation)
└── web/escalations_live_test.exs, web/run_detail_live_test.exs

docs/runbook.md, docs/enforcement.md, CLAUDE.md, .specify/memory/constitution.md (18.2.0)
```

**Structure Decision**: Existing single OTP app layout. New pure modules sit beside `DeclaredEnvironment`
and `NeedsHuman`; console logic goes in a pure `Web.*View` per feature 033's rule.

## Phase summary

- **Phase 0** — `research.md`: R1 capability source (Elixir table + parity, not declared-env JSON), R2
  prompt texts, R3 option plumbing, R4 alias list + version rule, R5 reason shape, R6 surfaces, R7
  constitution 18.2.0, R8 docs. No NEEDS CLARIFICATION left.
- **Phase 1** — `data-model.md`, `contracts/*.md`, `quickstart.md`.
- **Phase 2** — `/speckit-tasks`. Suggested order: (1) `Capability` + parity + `capabilities.py registry`;
  (2) prompt packs + `CapabilityNote` + `PhaseRequest`; (3) `NeedsHuman` helper + `Scan.classify/3` +
  call sites; (4) renderers + console; (5) docs, constitution, CLAUDE.md.

## Complexity Tracking

None.
