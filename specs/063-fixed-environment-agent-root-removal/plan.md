# Implementation Plan: Fixed environment and agent root removal

**Branch**: `063-fixed-environment-agent-root-removal` | **Date**: 2026-11-26 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/063-fixed-environment-agent-root-removal/spec.md`

## Summary

Agent root (feature 037) goes entirely: the `--agent-root` build option and the sudo it baked
into the image, the entrypoint step that verified and advertised it, `Autonomous.AgentRoot`
(launch markers, prompt note, install log), the prompt file and the Configuration row.
`--agent-root` on any command exits 2 with a message naming `image.apt` and `image.setup`, before
anything is created. In its place, implement, converge and both remediation prompts carry one
fixed-environment note: the environment is what `.autonomous.toml` declares, never install by
hand, state a missing dependency as a `## NEEDS HUMAN` bullet list in this feature's `spec.md`,
clear that section on resume only when every name is present, and change the environment by
editing the file in the branch. After every implement, converge and remediation session the
existing `spec.md` scan (moved to `NeedsHuman.Scan`) runs right after the drift and session-death
gates; a hit escalates the feature `{:escalated, {:needs_human, {:missing_dependencies, names}}}`
through `Pipeline.next/3`, a new `Chunking` row, and the existing `terminal_reason` seam
(extended to `{:escalated, _}`) for the chunk, analyze and remediation sub-loops. Existing
`:escalated` handling parks a backlog run and keeps the worktree; `continue_run/1` resumes. A pull
request whose change set touches `.autonomous.toml` or a declared manager file (from the
declared-environment JSON, which already carries `managers[].files`) gets a fixed
merge-and-restart note. Constitution 16.0.0 lands first. No store change (schema v11).

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 (via `mise exec`); POSIX sh (`scripts/autonomous`,
`scripts/container-entrypoint.sh`, `scripts/container-smoke.sh`); Dockerfile.

**Primary Dependencies**: existing only — `NeedsHuman`, `SpecDir`, `Pipeline`, `Chunking`,
`ChunkRunner`, `AnalyzeRunner`, `FeatureRunner`, `PhaseStep`, `PhaseRequest`, `Prompts`,
`PrText`, `DeclaredEnvironment`, `Worktree`, `Report`.

**Storage**: No Mnesia change (schema stays v11). The reason lives in the existing terminal
reason / `stopped_reason`. No file written into a target or worktree by the orchestrator.

**Testing**: ExUnit, default suite hermetic. New: `environment_change_test` (pure note cases),
`pr_text_test` (note order), `needs_human/scan_test` (spec dir, stacked worktree, absent file).
Extended: `needs_human_test` (`dependency_names/1` table), `pipeline_test` (new clause, both
outcomes, implement/converge only, clarify unchanged), `chunking_test` (row M precedence vs D/B/2),
`chunk_runner_test` (lift + `terminal_reason`), `analyze_runner_test` (escalate after a
remediation session), `feature_runner_test` (pre-phase remediation escalates; `terminal_override`
`{:escalated, _}`; backlog run parks with `stopped_by`), `phase_step_test` (no retry),
`run_feature_phase_test` (classification order: drift > died > missing deps > artifact /
not-ready), `phase_request_test` (note in implement/converge/remediation, absent elsewhere, no
agent-root env/text), `report_test` (two renderings), `web/run_detail_live_test` (no `inspect`),
`web/config_live_test` (no row), `worktree_test` (`changed_paths/3` on a temp repo),
`declared_environment_test` (`managers[].files` pinned), `container_build_options_test` and
`container_published_cli_test` (exit 2, message, no docker call, other options byte-identical),
`ci_bake_guard_test` (unchanged guard), `init/request_test`, `init/session_test` (no
`agent_root`). Deleted: `agent_root_test`, `actions/agent_root_logging_test`,
`web/agent_root_view_test`, `container_agent_root_step_test`. Non-regression for FR-006: a pre-063
conversation fixture containing the old note renders. Smoke (by hand): `scripts/container-smoke.sh
sysdeps`.

**Target Platform**: Linux host + orchestrator container (dev, local release, published).

**Project Type**: OTP application + CLI wrapper + container image.

**Performance Goals**: N/A. One extra small file read (`spec.md`) after each implement chunk,
converge and remediation session; one `git diff --name-only` per publish.

**Constraints**: refusal before any docker call (FR-002); never read `.autonomous.toml` from a
worktree or under `lib/` (Principle III); orchestrator never edits `spec.md` (FR-013); no new
gate, marker, terminal status or store field (FR-010); other build flags byte-identical (FR-016).

**Scale/Scope**: removals across 6 lib files, 1 prompt, 6 scripts/image files, 4 test files;
additions: `NeedsHuman.dependency_names/1`, `NeedsHuman.Scan`, `EnvironmentChange`,
`Worktree.changed_paths/3`, `priv/prompts/fixed_environment.md`, one `Pipeline` clause, one
`Chunking` row, `terminal_override` clause, `AnalyzeRunner.escalate/4`, remediation branch in
`FeatureRunner`, `Report` clauses, Run Detail clause; constitution; docs (runbook, container,
enforcement, QUICKSTART, CLAUDE.md).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|-----------|--------|------|
| I. Pure core, isolated contracts | Pass | Decisions stay pure: `Pipeline` clause and `Chunking` row take the signal as input; `dependency_names/1` and `EnvironmentChange.pr_note/2` are pure. The file read is in `NeedsHuman.Scan` (edge), git in `Worktree`. |
| II. Fail loud at boundaries | **Amend → Pass** | `--agent-root` is a retired setting refused on every surface with exit 2 naming its replacement. Name parsing salvages bullets and never invents a name; an empty list still escalates. 16.0.0 adds "a build-time privilege option" to the retired-settings examples. |
| III. Container-bounded execution | **Amend → Pass** | 16.0.0 (research R12) adds: no orchestrator-built image gives the session user privilege escalation; a session's environment is exactly the operator's file and its image; a session is offered no way to install packages/toolchains. Limit (1) holds: the PR note uses the declared-environment JSON written from the operator checkout, never a worktree read; nothing in `lib/` reads `.autonomous.toml`. Lands first. |
| IV. Cost transparency; drain, don't kill | Pass | Escalation is a normal terminal; cost recorded as before. No kill; drain unchanged. |
| V. Human-in-the-loop escalation | **Amend → Pass** | 16.0.0 extends the unresolved-`## NEEDS HUMAN` escalation to implement, converge and remediation sessions; the orchestrator never clears it; a diversion is never retried (`PhaseStep`). Interactive clarify stays clarify-only (`InteractiveClarify.decide/3` matches only plain `:needs_human` at `:clarify`). |
| VI. Idiomatic Elixir/OTP | Pass | Multi-clause functions and tagged terms; no new process. |
| VII. Operator surfaces tell the truth | Pass | Reason rendered by `Report.format_reason/1` everywhere (Run Detail gains a clause instead of `inspect/1`); the Configuration page stops showing a capability that no longer exists. |
| Persistence | Pass | No schema change; reason is a term in existing fields. |

**Post-design re-check**: Pass with the 16.0.0 amendment. The design removes a privilege and adds
no mount, device, package, credential, store field or target write.

## Project Structure

### Documentation (this feature)

```text
specs/063-fixed-environment-agent-root-removal/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── missing-dependency.md      # section format, names, scan, order, decisions, rendering
│   ├── session-prompt.md          # fixed_environment.md text and placement
│   ├── pr-environment-note.md     # change-set test and note text
│   └── wrapper-agent-root.md      # refusal, image, entrypoint, smoke
├── checklists/
└── tasks.md                       # /speckit-tasks
```

### Source Code (repository root)

```text
.specify/memory/constitution.md       # 16.0.0: II example, III bullet, V NEEDS HUMAN scope
lib/autonomous/
├── agent_root.ex                     # DELETE
├── needs_human.ex                    # + dependency_names/1
├── needs_human/scan.ex               # NEW: missing_dependencies(worktree, feature)
├── environment_change.ex             # NEW: pr_note(changed, declared)
├── pipeline.ex                       # + :missing_dependencies clause (implement, converge)
├── chunking.ex                       # + row M, {:escalated, reason, state}
├── chunk_runner.ex                   # lift signal; terminal_reason {:escalated, _}
├── analyze_runner.ex                 # escalate/4 after a remediation session hit
├── feature_runner.ex                 # terminal_override {:escalated,_}; pre-phase remediation escalates
├── phase_step.ex                     # no retry on :missing_dependencies
├── phase_request.ex                  # drop :agent_root; append fixed_environment note
├── prompts.ex                        # whitelist: agent_root → fixed_environment
├── pr_text.ex                        # :environment_note context key
├── worktree.ex                       # + changed_paths/3
├── report.ex                         # two format_reason clauses
├── autonomous.ex                     # pr_text/2 computes the environment note
├── actions/run_feature_phase.ex      # scan for implement/converge; clarify uses Scan; drop AgentRoot
├── actions/run_remediation.ex        # scan; drop AgentRoot
├── actions/run_auto_remediation.ex   # scan; drop AgentRoot
├── init/session.ex                   # drop :agent_root pass-through
└── web/
    ├── agent_root_view.ex            # DELETE
    └── live/
        ├── config_live.ex            # drop agent root row/assign
        └── run_detail_live.ex        # route new reason to Report.format_reason/1
priv/prompts/
├── agent_root.md                     # DELETE
└── fixed_environment.md              # NEW
scripts/
├── autonomous                        # --agent-root → exit 2 everywhere; usage/header
├── container-entrypoint.sh           # drop agent_root step, call sites, smoke hook
└── container-smoke.sh                # sysdeps: drop sudo checks, add sudo-absent check
Dockerfile                            # drop WITH_AGENT_ROOT ARG and RUN block
compose.yaml                          # drop WITH_AGENT_ROOT build args
docker-bake.hcl                       # comment only
docs/{runbook,container,enforcement}.md, QUICKSTART.md, CLAUDE.md   # retired-surface note
test/autonomous/...                   # see Testing above
```

**Structure Decision**: Single OTP application plus its wrapper scripts and image, as in every
prior feature. New pure logic sits next to the module it extends (`NeedsHuman`, `PrText`); the
one new IO edge (`NeedsHuman.Scan`) replaces a private function that already did the same read.

## Complexity Tracking

No constitution violation to justify. The amendment (16.0.0) is recorded in research R12 and
lands as the first implementation task.
