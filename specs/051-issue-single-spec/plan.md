# Implementation Plan: Single-Spec Run from a GitHub Issue

**Branch**: `051-issue-single-spec` | **Date**: 2026-11-10 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/051-issue-single-spec/spec.md`

## Summary

An operator starts an ad-hoc single-spec run by naming an issue of the target repository
(`42`, `#42` or the issue URL), through `run_spec/2` (`:issue` option) and the console
Single-spec form (new `issue` field). Before any side effect the facade parses the reference
(pure), matches it against the `pr_remote` repository, checks the PR credential, reads the issue
and the repository's default branch with **one** `gh api graphql` call, and refuses a duplicate
start for the same issue. The issue title drives the slug (`SingleSpec.slug/1`, unchanged). The seed
the `specify` phase reads carries the source URL, title, labels and the (capped, fenced) body, then
the operator's text under `## Operator notes`. Every session of the feature gets a third-party-data
prompt block (the 047 attachments mechanism). The persistent issue link (number, URL, title,
default branch) is a new `Feature.issue` field and a new `speckit_feature_run.issue` attribute
(store schema **v10**, plain append transform, `nil` = no issue). It flows through `Recovery.to_feature/1`,
so resume, continue and the publish-only route keep it. The PR body ends with `Closes #N` when the PR
base equals the recorded default branch, else `Refs #N` plus a manual-close note. Run Detail shows
the issue row. No issue ⇒ every code path is byte-identical to today.

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 (Erlang/OTP 28.5.0.6), via `mise exec --`

**Primary Dependencies**: existing only — Phoenix LiveView 1.x (console), Mnesia (store), `gh` CLI
(already required for publishing). No new Hex dependency.

**Storage**: Mnesia, schema v9 → v10 (`speckit_feature_run.issue`, append transform)

**Testing**: ExUnit, hermetic default suite; `gh` behind an injected reader seam (`:issue_reader`
option / app env); real `gh` read only under `--include integration`

**Target Platform**: Linux container (`scripts/autonomous`), host for development

**Project Type**: single Elixir application (control plane + LiveView console)

**Performance Goals**: issue read ≤ 1 network round trip per start/preview; bounded by
`Config.issue_read_timeout_ms/0` (default 15 000 ms)

**Constraints**: zero side effects before every refusal (FR-005, SC-003); no writes to the issue
(FR-019); no publishing credential in any session env (Principle III); byte-identical no-issue path
(FR-016, SC-005); `warnings_as_errors`

**Scale/Scope**: one issue per run; body cap 64 KiB (`AUTONOMOUS_ISSUE_BODY_MAX_BYTES`); ~6 new
modules, ~10 touched modules, 1 migration, 2 prompt files

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

Constitution 7.3.1.

| Principle | Assessment |
|-----------|------------|
| I. Pure core, isolated contracts | PASS. `IssueRef` (parse/match), `Issue` (classify GraphQL payload, cap, seed, prompt block, PR note), `IssueGuard` (duplicate decision) are pure. The only `gh` contract lives in `IssueReader`, injected as a seam. |
| II. Fail loud at boundaries | PASS. Every invalid reference, foreign repository, missing/PR/closed/unreadable issue, missing credential and duplicate start is refused in `run_spec/2` before taken-id gathering, worktree, branch or store write, each with its own tagged reason rendered by `Report.format_reason/1`. No invented data: an empty body stays empty (clarify decides). |
| III. Container-bounded execution | PASS. The read runs orchestrator-side with `PublishAuth.command_env(_, :gh, _)`, exactly like `PullRequest.open/2`; no credential reaches a session. Issue text reaches sessions only as data, with a third-party-data prompt block (FR-011). The container stays the boundary; no deny list is reintroduced. |
| IV. Cost transparency; drain, don't kill | PASS. No cost gate. The read happens before any session; a read timeout kills only the reader task, never a session. |
| V. Human-in-the-loop | PASS. Clarify's materiality test still decides whether an empty/thin issue is enough. No gate changes. |
| VI. Idiomatic Elixir/OTP | PASS. `with` chain of tagged tuples in the facade; reader runs in `Task.Supervisor.async_nolink` under `Autonomous.SessionSup`-style supervision (reuses an existing `Task.Supervisor`); console read via `start_async`, never blocking the LiveView. `@spec` on all public functions. |
| VII. Operator surfaces tell the truth | PASS. Field label is the real option name `issue`; `#N` and URL render mono, issue title sans; refusal text from `Report.format_reason/1` names cause and remedy; no new tokens, no inline style; `design_contract_test` guards it. |
| Persistence (schema evolution) | PASS. v10 is an explicit, ordered, plain-append `transform_table` migration; `nil` = no issue for every pre-051 row; no row dropped; export adds `"issue"` only when present. |
| Quality & Test Discipline | PASS. Pure modules unit-tested (>90 %); facade refusals tested through the reader seam with no network; one opt-in integration test against a real issue. |

No violations. Complexity Tracking empty.

**Post-design re-check (after Phase 1)**: still PASS. Design added no dependency, no new durable
artifact outside Mnesia, no new token or keyframe, no new `Pipeline` gate. Constitution amendment
not required.

## Project Structure

### Documentation (this feature)

```text
specs/051-issue-single-spec/
├── plan.md              # this file
├── research.md          # Phase 0
├── data-model.md        # Phase 1
├── quickstart.md        # Phase 1
├── contracts/
│   ├── facade-api.md          # run_spec/2 :issue, preview_single_spec/2, refusal reasons
│   ├── issue-reader.md        # gh api graphql boundary + classification
│   ├── seed-prompt-pr.md      # seed layout, session prompt block, PR issue reference
│   ├── store-schema-v10.md    # migration 10, record/export shape
│   └── operator-surfaces.md   # Trigger issue field + preview, Run Detail issue row
├── checklists/requirements.md
└── tasks.md             # Phase 2 (/speckit-tasks)
```

### Source Code (repository root)

```text
lib/autonomous/
├── issue_ref.ex            # NEW pure: parse "42" | "#42" | URL; parse remote URL; same_repo?/2
├── issue.ex                # NEW pure: %Issue{} snapshot + %Issue.Link{}; classify/2, cap_body/2,
│                           #   seed_body/3, prompt_block/2, pr_note/2, link/1
├── issue_reader.ex         # NEW boundary: one `gh api graphql` call, timeout, injected seam
├── issue_guard.ex          # NEW pure: duplicate-start decision over store entries + PR states
├── single_spec.ex          # build/3 unchanged; caller passes issue title as the text
├── feature.ex              # + issue: nil | Issue.Link.t()
├── config.ex               # + issue_body_max_bytes/0, issue_read_timeout_ms/0
├── phase_request.ex        # + append_issue/3 next to append_attachments/3
├── report.ex               # + format_reason({:issue, _}) clauses
├── recovery.ex             # to_feature/1 + issue
├── store/
│   ├── migrations.ex       # current_version 10; {10, "append speckit_feature_run.issue", …}
│   ├── schema.ex           # + :issue attribute
│   ├── records.ex          # FeatureRun + issue
│   ├── writer.ex           # open_run/add_features write issue_record(f)
│   ├── query.ex            # summary + issue; issue_features/2 (transactional read)
│   └── export.ex           # "issue" only when present
├── web/
│   ├── issue_form.ex       # NEW pure: field validation + preview state for TriggerLive
│   ├── issue_view.ex       # NEW pure: Run Detail row
│   └── live/{trigger_live.ex, run_detail_live.ex}
└── (autonomous.ex)         # run_spec/2 :issue chain, preview_single_spec/2 :issue, pr_text/2 note

priv/prompts/issue.md, priv/prompts/issue_specify.md   # NEW session prompt blocks

test/autonomous/
├── issue_ref_test.exs, issue_test.exs, issue_guard_test.exs, issue_reader_test.exs
├── run_spec_issue_test.exs          # facade refusals + happy path via reader seam
├── issue_pr_note_test.exs, issue_prompt_test.exs
├── issue_resume_test.exs            # link survives restart/resume/continue/publish-only
├── store/migration_v10_test.exs
├── web/{issue_form_test.exs, issue_view_test.exs, trigger_live_issue_test.exs,
│        run_detail_issue_test.exs}
└── issue_read_integration_test.exs  # @moduletag :integration (real gh)
```

**Structure Decision**: single Elixir app, existing layout. New pure modules sit beside
`attachments.ex`/`single_spec.ex`; the only new boundary module is `IssueReader`. Console logic
goes into pure `Web.IssueForm`/`Web.IssueView` (feature 033 rule), LiveViews stay thin.

## Complexity Tracking

No constitution violations to justify.
