# Contract: test report markers (amends 070 `contracts/bug-reports.md`, `test.md` section)

`BugReport` stays the only module that knows report wording. Upstream `speckit.bug.test` has none of
these; they are defined by our `test` instructions (`priv/prompts/bug_test_markers.md`,
`bug_test_deferred.md`) and parsed only here. Unknown or malformed wording is "absent" — never inferred.

## Field

```markdown
- **Reassess**: no
```

`no` | `yes` (case-insensitive, existing `clean/1` rules). Absent or other ⇒ `:unknown`. Only `:no` permits
a re-fix.

## Notes-cell tokens (`## Checks Performed`, 4th cell)

```text
[fix-test: tests/test_session.py]
[deferred: ci: leg duration only observable on the CI runner]
[deferred: environment postgres: needs a database server]
[deferred: environment docker compose: compose stack not started]
```

Grammar (whitespace around `:` tolerated; one or more tokens per cell; other text in the cell ignored):

```
fix-test   := "[fix-test:" SP? path "]"            path: no "]", trimmed, non-empty
deferred   := "[deferred:" SP? category (SP subject)? ":" SP? reason "]"
category   := "ci" | "production" | "repeated-runs" | "external-service" | "environment"
subject    := 1*(not ":" or "]")                   trimmed, inner whitespace collapsed to one space;
                                                   may contain spaces (multi-word 067 aliases such as
                                                   "docker compose", "container engine" must match);
                                                   required for "environment"
reason     := 1*(not "]")
```

The category is the first word after `[deferred:`; everything up to the next `:` is the subject.

A `[deferred:` token that does not match ⇒ `deferral: {:malformed, raw}` ⇒ never accepted (FR-015).
A row may carry at most one deferral; a second makes the row `{:malformed, …}`.

## Example (r000020 / 105 replay)

```markdown
- **Result**: partial
- **Reassess**: no

| Check | Command / Action | Result | Notes |
|-------|------------------|--------|-------|
| Reproduction (post-fix) | replayed the steps | pass | |
| New / updated tests | `pytest tests/test_retry.py` | fail | asserts wrong backoff [fix-test: tests/test_retry.py] |
| Regression suite | `pytest` | pass | 412 passed |
```

⇒ `test_only?` true; routing 10a when `tests/test_retry.py` is in this attempt's changes.

## Example (r000021 / 106 replay, `accept_deferred = true`)

```markdown
- **Result**: partial
- **Reassess**: no

| Check | Command / Action | Result | Notes |
|-------|------------------|--------|-------|
| Reproduction (post-fix) | ran the job locally | pass | |
| New / updated tests | `make test-ci-config` | pass | |
| Regression suite | `make test` | pass | |
| CI leg duration under 10 min | — | not-run | [deferred: ci: only observable on the CI runner] |
```

⇒ 10b: `done` + verify-after-merge `[CI leg duration under 10 min — ci: only observable on the CI runner]`.

## Fixtures (new under `test/fixtures/bug_reports/`)

`test_only_new_test.md`, `test_only_no_reassess_field.md`, `test_only_reassess_yes.md`,
`test_only_regression_failed.md`, `test_only_unmarked_extra.md`, `test_only_missing_regression.md`
(no regression row ⇒ `test_only?` false), `test_deferred_ci.md`,
`test_deferred_environment_docker.md` (subject `docker compose`, multi-word alias),
`test_deferred_environment_postgres.md` (subject `postgres`; refused with `docker = true`, accepted with it off and
no dependency hit — the r000021 database case), `test_deferred_environment_lockfile.md`,
`test_deferred_unknown_category.md`, `test_deferred_malformed.md`, `test_deferred_reproduction.md`,
`test_only_and_deferred.md`. Every 070 fixture keeps parsing to the same 070 fields.
