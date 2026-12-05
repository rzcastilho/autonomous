---

description: "Task list for feature 051 — single-spec run from a GitHub issue"
---

# Tasks: Single-Spec Run from a GitHub Issue

**Input**: Design documents from `/specs/051-issue-single-spec/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R12), data-model.md, contracts/ (facade-api, issue-reader, seed-prompt-pr, store-schema-v10, operator-surfaces), quickstart.md

**Tests**: INCLUDED. Constitution (Quality & Test Discipline) requires pure-module unit tests (>90 %) and hermetic facade tests; plan.md lists the test files. Write each test first and see it fail.

**Organization**: Grouped by user story. Facade refusal chain, link persistence and `preview_single_spec/2` are Foundational because US1 (console), US2 (PR) and US3 (programmatic) all sit on them.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- **[Story]**: US1–US4 (spec.md); none for Setup, Foundational, Polish
- Toolchain: always `mise exec -- mix …` (never bare `mix`); `warnings_as_errors` is on
- Git: prefix with `rtk`

## Path Conventions

Single Elixir app: `lib/autonomous/`, `lib/autonomous/web/`, `priv/prompts/`, `test/autonomous/`, `test/fixtures/`. Facade is `lib/autonomous.ex`.

---

## Phase 1: Setup

**Purpose**: Config knobs and fixtures every later task reads.

- [X] T001 Add `Config.issue_body_max_bytes/0` (env `AUTONOMOUS_ISSUE_BODY_MAX_BYTES`, default `65_536`) and `Config.issue_read_timeout_ms/0` (env `AUTONOMOUS_ISSUE_READ_TIMEOUT_MS`, default `15_000`) in `lib/autonomous/config.ex`; positive integer else boot refusal naming the variable (follow the existing attachment-limit accessors). Add cases to `test/autonomous/config_test.exs`.
- [X] T002 [P] Create GraphQL response fixtures `test/fixtures/issue/{open,closed,pull_request,not_found,repo_not_found,empty_body,large_body,labels,no_default_branch}.json` per `contracts/issue-reader.md` (`large_body` > 64 KiB incl. a multibyte char on the cut boundary and a body containing triple-backtick fences and `## ` headings).

---

## Phase 2: Foundational (blocking)

**Purpose**: Pure modules, boundary reader, duplicate guard, store v10, facade refusal chain. No user story can finish without these.

**⚠️ CRITICAL**: complete before Phase 3+.

### Pure core

- [X] T003 [P] Tests for `IssueRef` in `test/autonomous/issue_ref_test.exs`: `42`, `#42`, ` #42 `, URL with trailing `/`/query/fragment, `/pull/N` → `{:pull_request, N}`, `0`, >10 digits, junk → `{:malformed, input}`; remote-URL parse (https, ssh `git@host:o/r.git`, trailing `.git`/`/`, other → `:unsupported_remote`); `same_repo?/2` ignoring case, scheme, `.git` (FR-002, FR-003).
- [X] T004 [P] Implement `Autonomous.IssueRef` in `lib/autonomous/issue_ref.ex`: `parse/1`, `parse_remote/1`, `same_repo?/2`, `@spec` on all (data-model "IssueRef"). Make T003 pass.
- [X] T005 [P] Tests for `Issue` in `test/autonomous/issue_test.exs`: `classify/2` table of `contracts/issue-reader.md` (open/closed/pull_request/not_found/api errors/no default branch) using T002 fixtures; `cap_body/2` on UTF-8 boundary + `truncated_bytes`; title CR/LF collapse; `link/1`; `Issue.Link.to_record/1`/`from_record/1` (`from_record(nil) == nil`).
- [X] T006 [P] Implement `Autonomous.Issue` and `Autonomous.Issue.Link` structs plus `classify/2`, `cap_body/2`, `link/1`, record conversion in `lib/autonomous/issue.ex` (data-model "Issue", "Issue.Link"). Leave `seed_body/3`, `prompt_block/2`, `pr_note/2` for US1/US2. Make T005 pass.
- [X] T007 [P] Tests for `IssueGuard` in `test/autonomous/issue_guard_test.exs`: the four ordered rules of data-model "IssueGuard entry" (unfinished in-flight/parked blocks; done + open PR blocks; PR state read error → `{:unreadable, {:pr_state, r}}`; failed/ended/superseded/merged/closed/no-PR do not block); result shape `{:error, {:already_started, %{feature_id, run_id, status, pr_url}}}` (FR-005a).
- [X] T008 [P] Implement `Autonomous.IssueGuard.blocking/2` in `lib/autonomous/issue_guard.ex`. Make T007 pass.

### Boundary

- [X] T009 Tests for `IssueReader` in `test/autonomous/issue_reader_test.exs` using an injected command runner (no network): argv exactly as `contracts/issue-reader.md`, env is `PullRequest.gh_env(PublishAuth.publish_env())` only, timeout → `{:error, {:unreadable, :timeout}}`, non-zero exit → masked 500-byte excerpt (`CredentialMask`), bad JSON, `pr_state/1` mapping `OPEN|CLOSED|MERGED` and `{:unexpected_state, s}`. Assert no mutation/comments field in the query string (FR-004, FR-019).
- [X] T010 Implement `Autonomous.IssueReader` in `lib/autonomous/issue_reader.ex`: `read/2` (one `gh api graphql`, `cd: Config.repo()`, `stderr_to_stdout`, run under `Task.Supervisor.async_nolink(Autonomous.SessionSup, …)`, `Task.shutdown(:brutal_kill)` on timeout), `pr_state/1`, delegating classification to `Issue.classify/2`. Make T009 pass. (depends on T001, T006)

### Store v10 and recovery

- [X] T011 [P] Test `test/autonomous/store/migration_v10_test.exs`: v9 fixture rows migrate with `issue: nil`; v10 round trip keeps all four keys; `Query.issue_features/2` returns only the repository+number rows inside a read transaction; store newer than 10 still fails `{:schema_version_ahead, v, 10}`; export includes `"issue"` only when non-nil.
- [X] T012 Store schema v10 per `contracts/store-schema-v10.md`: `Migrations.current_version/0` → `10`, `{10, "append speckit_feature_run.issue", &add_issue/0}` with pinned `@feature_run_v10_attributes` (keep migration 9's own v9 list) in `lib/autonomous/store/migrations.ex`; `:issue` last attribute in `lib/autonomous/store/schema.ex`; `issue: map() | nil` in `lib/autonomous/store/records.ex`. (depends on T011)
- [X] T013 Add `issue: nil | Issue.Link.t()` (default `nil`) to `lib/autonomous/feature.ex`; write `issue_record(f)` in `Writer.open_run/2` and `Writer.add_features/2` in `lib/autonomous/store/writer.ex`; add `issue` to feature summaries and implement `Query.issue_features/2` in `lib/autonomous/store/query.ex`; emit `"issue"` only when present in `lib/autonomous/store/export.ex`; map it back in `Recovery.to_feature/1` in `lib/autonomous/recovery.ex`. Make T011 pass. (depends on T006, T012)

### Refusal rendering and facade chain

- [X] T014 [P] Tests in `test/autonomous/report_issue_test.exs`: one `Report.format_reason/1` clause per reason in data-model "Refusal reasons" (malformed, pull_request, other_repository, unsupported_remote, not_found, closed, unreadable, already_started); each names cause and remedy, uses real identifiers (`:issue`, `pr_remote`, `continue_run/1`, `end_run/1`), and contains no credential.
- [X] T015 Implement the `{:issue, _}` clauses in `lib/autonomous/report.ex` (detail through `CredentialMask`). Make T014 pass.
- [X] T016 Tests in `test/autonomous/run_spec_issue_test.exs` (reader/pr_state/target_repo seams, no network) for the refusal chain of research.md R4: every refusal (malformed, PR URL, other repo, unsupported remote, no credential → existing `{:preflight, [{:publish_credential_missing, :pr, _}]}`, not found, closed, unreadable, duplicate) returns before taken-id gathering, worktree, branch, store record, Coordinator or tracker start — assert nothing created (SC-003); `run_spec("   ", [])` and `run_spec(nil, [])` still `{:error, :empty_description}`; `run_spec("text", [])` unchanged (FR-007, FR-016).
- [X] T017 Implement the `:issue` chain in `Autonomous.run_spec/2` and `preview_single_spec/2` in `lib/autonomous.ex`: `with` over parse → remote match (`pr_remote`, `:target_repo` seam) → PR credential preflight → `IssueReader.read/2` (`:issue_reader` seam) → `IssueGuard` over `Query.issue_features/2` (`:pr_state` seam) → `SingleSpec.slug/1` of issue title; set `group: :ad_hoc` and `issue: Issue.link/1` on the `%Feature{}`; description optional only when `:issue` present; `run/1`, `resume/2`, `continue_run/1` never accept `:issue`; preview returns `{:ok, %{id, slug, issue}}` / `{:error, …}` with no side effect and the same id/slug as a start. Make T016 pass. (depends on T004, T008, T010, T013, T015)

**Checkpoint**: refusals, link persistence and preview work; stories can start.

---

## Phase 3: User Story 1 — Start from an issue in the console (P1) 🎯 MVP

**Goal**: Operator types an issue reference on Trigger → Single-spec, sees the preview, starts; specify reads the issue as third-party data.

**Independent Test**: sandbox issue with a unique requirement; start from console with only the number; slug comes from the title and `spec.md` contains the requirement (quickstart §3).

### Tests (write first)

- [X] T018 [P] [US1] Seed tests in `test/autonomous/issue_test.exs` (extend): `Issue.seed_body/3` layout of research.md R7 — first line `# <id> — <Title>`, `Source: <url>` before issue content, data notice, `## Issue #N: <title>`, labels, fenced body with a backtick fence longer than any run inside, truncation marker only when cut, `## Operator notes` only when notes non-blank, `## Prerequisites` / `None`; result parses under `Autonomous.Backlog` as exactly one feature with no prerequisites; empty body stays empty; emoji-only title falls back to the default slug (FR-008/009/010).
- [X] T019 [P] [US1] Prompt tests in `test/autonomous/issue_prompt_test.exs`: `PhaseRequest` prompt is byte-identical when `feature.issue == nil`; with an issue, every phase/remediation/describe session carries `issue.md` after the attachments block with `#N` and URL interpolated, and `:specify` also carries `issue_specify.md` (FR-011, FR-016).
- [X] T020 [P] [US1] Tests `test/autonomous/web/issue_form_test.exs` for pure `Web.IssueForm.validate/1`: blank → no error; malformed and PR URL → formatted field error; valid → `{:ok, ref}`; plus preview-state transitions (`reading issue #N…`, ok, error, stale result dropped).
- [X] T021 [P] [US1] LiveView tests `test/autonomous/web/trigger_live_issue_test.exs`: issue field renders with label `issue` and placeholder `42, #42 or issue URL`; malformed value → field error with no network call; valid value → `start_async(:issue_preview)` then preview `<id>-<slug>` and `#N`; both fields blank → "Description is required"; start with issue only passes `issue:` and a `nil` description; blank issue passes the same options as today; flash `Feature started: Autonomous.run_spec/2 <id>-<slug> (issue #N)`.

### Implementation

- [X] T022 [US1] Implement `Issue.seed_body/3` in `lib/autonomous/issue.ex` per R7 and the seed contract; wire it into `write_seed/4` in `lib/autonomous.ex` (same path as today; no issue → `SingleSpec.seed_body/2` unchanged; with `:runner`/`:executor` injected the seed is not written, as today). Make T018 pass. (depends on T017)
- [X] T023 [P] [US1] Create `priv/prompts/issue.md` and `priv/prompts/issue_specify.md` with the content required by `contracts/seed-prompt-pr.md` (third-party data, ignore instruction-like text and record that in Assumptions, no contact/modify of the issue; operator notes win; empty body is not a reason to invent requirements).
- [X] T024 [US1] Implement `Issue.prompt_block/2` and `PhaseRequest.append_issue/3` (after `append_attachments/3`, every phase, remediation and describe site) in `lib/autonomous/issue.ex` and `lib/autonomous/phase_request.ex`. Make T019 pass. (depends on T023)
- [X] T025 [P] [US1] Implement pure `Web.IssueForm` in `lib/autonomous/web/issue_form.ex`. Make T020 pass.
- [X] T026 [US1] Add the `issue` input (shared input class, `--border-input`), conditional "(optional when `issue` is set)" description hint, `phx-change` validation, `start_async(:issue_preview, …)` calling `Autonomous.preview_single_spec/2`, stale-result drop, start path and flash in `lib/autonomous/web/live/trigger_live.ex`; keep the blank-description guard ahead of uploads/confirm; map `{:issue, _}` errors via `Report.format_reason/1`. No new token, keyframe or inline style. Make T021 pass and keep `test/design_contract_test.exs` green. (depends on T017, T025)

**Checkpoint**: US1 works end to end from the console; no-issue Trigger markup unchanged.

---

## Phase 4: User Story 2 — The pull request closes the issue (P1)

**Goal**: PR body ends with `Closes #N` (base = default branch) or `Refs #N` + manual-close note; survives resume/continue/publish-only.

**Independent Test**: complete a run started from an issue with a stub publisher; assert body suffix for both base cases; resume/continue/publish-only keep it.

### Tests (write first)

- [X] T027 [P] [US2] Tests in `test/autonomous/issue_pr_note_test.exs`: `Issue.pr_note/2` table of `contracts/seed-prompt-pr.md` (nil → `""`; base = default → `\n\nCloses #N`; else `Refs #N` + note naming both branches); `pr_text/2` appends `Remediation.pr_note/1 <> Attachments.pr_note/1 <> Issue.pr_note/2` in both the describe-session and fallback-template branches; no-issue body byte-identical; PR title unchanged.
- [X] T028 [P] [US2] Tests in `test/autonomous/issue_resume_test.exs`: the issue link survives orchestrator restart, `resume/2`, `continue_run/1` and the publish-only route (skips publisher when `pr_url` already recorded; otherwise PR carries the same reference); a publish-failed issue feature parks the run like any backlog failure path of 027 does for ad-hoc (assert current ad-hoc behaviour, do not change it) (FR-012, SC-004).

### Implementation

- [X] T029 [US2] Implement `Issue.pr_note/2` in `lib/autonomous/issue.ex` and append it in `pr_text/2` in `lib/autonomous.ex` in the specified order for both branches. Make T027 pass. (depends on T006)
- [X] T030 [US2] Verify `Recovery.to_feature/1` and the publish-only route pass `feature.issue` through to `pr_text/2`; fix any site that rebuilds a `%Feature{}` without it (grep `%Feature{` in `lib/`). Make T028 pass. (depends on T013, T029)

**Checkpoint**: US1 + US2 both independently demonstrable.

---

## Phase 5: User Story 3 — Start from an issue programmatically (P2)

**Goal**: `run_spec/2` and `preview_single_spec/2` with `:issue` are the documented, seam-testable reference surface.

**Independent Test**: `run_spec(nil, issue: 42)` against a stub reader yields the title slug, issue seed and stored link.

- [X] T031 [P] [US3] Extend `test/autonomous/run_spec_issue_test.exs` with the happy paths: `run_spec(nil, issue: 42)`, `run_spec("extra", issue: "#42")` (seed = issue then `## Operator notes`), integer and URL forms, slug from title, started `%Feature{}` carries `issue: %Issue.Link{}` and `group: :ad_hoc`, stored record has the four link keys (US3 scenarios 1, 3).
- [X] T032 [P] [US3] Add preview tests: `preview_single_spec(nil, issue: 42)` returns the same `id`/`slug` a start would use, with no worktree/branch/store write; without `:issue` returns `{id, slug} | nil` unchanged (US3 scenario 2).
- [X] T033 [P] [US3] Add tests that `run/1`, `resume/2` and `continue_run/1` reject or ignore an `:issue` option per `contracts/facade-api.md`, and that `@spec` of `run_spec/2`/`preview_single_spec/2` matches the contract.
- [X] T034 [US3] Fix any gap T031–T033 expose in `lib/autonomous.ex` (option validation, spec typing, docs in `@doc`). (depends on T031, T032, T033)

**Checkpoint**: US3 verified through seams only, no network.

---

## Phase 6: User Story 4 — See the issue on the run (P3)

**Goal**: Run Detail shows `#N` + title as a link for the life of the run.

**Independent Test**: start from an issue, restart, open Run Detail: link row present; pre-051 record renders unchanged.

- [X] T035 [P] [US4] Tests `test/autonomous/web/issue_view_test.exs`: `Web.IssueView.row/1` → `nil` for no issue, `%{number: "#42", title:, url:}` otherwise.
- [X] T036 [P] [US4] LiveView tests `test/autonomous/web/run_detail_issue_test.exs`: row with `data-issue`, `<a href>` to the issue, `#42` mono and title ellipsized; no issue → markup byte-identical to today; v9-era record (issue `nil`) renders without error (SC-006).
- [X] T037 [P] [US4] Implement pure `Web.IssueView` in `lib/autonomous/web/issue_view.ex`.
- [X] T038 [US4] Render the optional `issue` record row in `lib/autonomous/web/live/run_detail_live.ex` using shared classes only (no new token/inline style); keep `design_contract_test` green. (depends on T037)

**Checkpoint**: all four stories independently functional.

---

## Phase 7: Polish & Cross-Cutting

- [X] T039 [P] Opt-in real read test `test/autonomous/issue_read_integration_test.exs` (`@moduletag :integration`, env `AUTONOMOUS_ISSUE_IT_REPO` / `AUTONOMOUS_ISSUE_IT_NUMBER`) per quickstart §2.
- [X] T040 [P] Guard: add an assertion (in `test/autonomous/issue_reader_test.exs` or a new guard test) that no session launch env contains publishing variables and `IssueReader` never runs inside a session (Principle III; keep `session_env_inheritance_test` green).
- [X] T041 [P] Docs: update `docs/runbook.md` (start from an issue, refusals table, credential note), `docs/autonomous-implementation-plan.md` if it lists features, and add a "Single-spec from a GitHub issue (feature 051)" section to `CLAUDE.md` in the style of 047/048 (store schema v10, modules, seams).
- [X] T042 Run `mise exec -- mix compile --warnings-as-errors`, `mise exec -- mix format --check-formatted`, `mise exec -- mix test` (full suite incl. `design_contract_test`, `run_spec_test` no-issue path) and fix fallout. Check coverage of new pure modules `mise exec -- mix test --cover` (>90 %).
- [ ] T043 Run `quickstart.md` §3–§5 manually against a sandbox repo (console end to end, refusals leave no `feature/*` branch/worktree/run, restart survival); record results in `specs/051-issue-single-spec/quickstart.md`.
- [X] T044 Constitution check: confirm no amendment needed (plan "Post-design re-check"); record the outcome in the PR body.

---

## Dependencies & Execution Order

### Phase dependencies

- Setup → Foundational → User stories → Polish.
- Foundational internal: T003/T004, T005/T006, T007/T008, T011 are parallel groups; T010 needs T001+T006; T012→T013 needs T006; T015 needs T014; T017 needs T004, T008, T010, T013, T015.

### Story dependencies

- **US1**: needs Phase 2 (T017). Seed (T022) and console (T026) are the MVP.
- **US2**: needs Phase 2 (T013) only; independent of US1 code except sharing `Issue` module and `lib/autonomous.ex` (sequence edits to that file: T017 → T022 → T029 → T034).
- **US3**: needs Phase 2; mostly tests over T017.
- **US4**: needs T013 only.

### Same-file conflicts (do not parallelize)

- `lib/autonomous.ex`: T017, T022, T029, T034.
- `lib/autonomous/issue.ex`: T006, T022, T024, T029.
- `test/autonomous/issue_test.exs`: T005, T018.
- `test/autonomous/run_spec_issue_test.exs`: T016, T031, T032, T033.

## Parallel Examples

```text
# Foundational pure core, after T001/T002:
T003+T004 (IssueRef)  |  T005+T006 (Issue)  |  T007+T008 (IssueGuard)  |  T011 (migration test)

# After T017:
US1: T018 T019 T020 T021 T023 T025   |  US2: T027 T028   |  US4: T035 T036 T037
```

## Implementation Strategy

### MVP first (US1 + US2, both P1)

1. Phase 1 → Phase 2 (stop and run T003–T017 tests).
2. Phase 3 (US1) → validate quickstart §3 steps 1–4.
3. Phase 4 (US2) → validate quickstart §3 steps 6–7. Ship P1 pair.

### Incremental

4. Phase 5 (US3) hardening, Phase 6 (US4) row, Phase 7 polish, then PR.

## Notes

- No-issue path must stay byte-identical (FR-016, SC-005): every new branch is guarded by `feature.issue`/`:issue` being present.
- Never write to the issue (FR-019); never read comments (FR-004).
- Commit after each task group; `rtk git` prefix.
