# Quickstart: validate feature 051

## Prerequisites

- `mise exec -- mix deps.get && mise exec -- mix compile` clean (warnings are errors).
- For the manual run only: a sandbox GitHub repository you may push to, with the orchestrator
  scaffold committed, a working `gh` login or `GH_TOKEN` (see `docs/runbook.md`, publishing
  credentials), and the container (`scripts/autonomous release` or `console`).

## 1. Hermetic suite

```bash
mise exec -- mix test test/autonomous/issue_ref_test.exs test/autonomous/issue_test.exs \
  test/autonomous/issue_guard_test.exs test/autonomous/issue_reader_test.exs
mise exec -- mix test test/autonomous/run_spec_issue_test.exs test/autonomous/issue_pr_note_test.exs \
  test/autonomous/issue_prompt_test.exs test/autonomous/issue_resume_test.exs
mise exec -- mix test test/autonomous/store/migration_v10_test.exs
mise exec -- mix test test/autonomous/web
mise exec -- mix test          # full suite, incl. design_contract_test and run_spec_test (no-issue path)
```

Expected: all green. Proves: grammar and repo match (FR-002/003); every refusal leaves nothing behind
(FR-005, SC-003); duplicate rule (FR-005a); slug and seed (FR-008/009/010); prompt block (FR-011);
`Closes`/`Refs` (FR-014); v9→v10 migration and link round trip (FR-012/013, SC-004/006); no-issue
byte-identity (FR-016, SC-005).

## 2. Real read (opt-in)

```bash
AUTONOMOUS_ISSUE_IT_REPO=<path to sandbox clone> AUTONOMOUS_ISSUE_IT_NUMBER=<open issue> \
  mise exec -- mix test --include integration test/autonomous/issue_read_integration_test.exs
```

Expected: snapshot has the title, labels and body of the issue and the repository default branch.

## 3. Console, end to end (manual, sandbox)

1. Open an issue in the sandbox whose body has a requirement found nowhere else, e.g.
   "Exports MUST include a `generated_at` field".
2. Trigger → Single-spec. Type `abc` in `issue`: field error, no network call.
3. Type the issue number: preview shows `<id>-<slug-from-title> · #N`. Leave description blank.
4. Start. Expected: run starts; `specs/<id>-<slug>/spec.md` in the worktree contains the requirement;
   Run Detail shows the `issue` row linking to the issue.
5. Start again with the same number while the first run is in flight or its PR is open: refused,
   naming the first feature.
6. When the feature is `:done`, open the PR: body ends with `Closes #N` (base = default branch).
   Merge it: the issue closes.
7. Repeat with `pr_base` set to a non-default branch: body ends with `Refs #N` and the manual-close
   note; merging leaves the issue open.

## 4. Refusals (manual spot check)

| Input | Expected refusal |
|---|---|
| `https://github.com/other/repo/issues/1` | other repository, names both |
| a PR number | not an issue |
| a closed issue | closed, remedy: reopen or pick an open one |
| `999999` | not found |
| `GH_TOKEN` unset and no `gh` login | existing PR-credential remedy text |

After each: no new `feature/*` branch (`git branch --list 'feature/*'`), no worktree
(`git worktree list`), no new run in Runs.

## 5. Survival

Start from an issue, stop the container mid-run, start it again, `continue_run/1` (or `resume/2`):
Run Detail still shows the issue row, and the PR body still carries the reference.
