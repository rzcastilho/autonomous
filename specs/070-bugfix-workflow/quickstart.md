# Quickstart: validating the bugfix workflow (070)

## Prerequisites

- Toolchain: `mise exec -- mix compile` passes with `warnings_as_errors`.
- A scratch target for the end-to-end checks: a copy of `test/fixtures/ci_target` (or the
  LedgerLite target) with `specify extension add bug` run and committed, so
  `.claude/skills/speckit-bug-{assess,fix,test}/` exist.

## 1. Default suite (hermetic)

```bash
mise exec -- mix test
```

Covers, on `FakeAcp` (`phase_artifacts`/`write_file` steps write the report files):

| Scenario | Expected |
|---|---|
| sdd parity sweep (`Pipeline.next/3` before/after `session_gate/3`) | identical transitions |
| existing sdd runner, report, console, PR, export tests | unchanged (SC-001) |
| `Bugfix.next/3` table, every row + invariants | `contracts/bugfix-transitions.md` |
| `BugReport` parsers on `test/fixtures/bug_reports/` | `contracts/bug-reports.md` |
| bugfix run: verified on attempt 1 | `:done`, one squash commit, PR note lists 4 reports (US1, SC-002) |
| invalid / open questions / reject ×limit | `:escalated`, `git diff base` only under `.specify/bugs/` (US2, SC-003) |
| test failed on attempt 1, verified on 2 | `:done`, revert commit between attempts, squashed diff = attempt 2's change (US3, SC-008) |
| failed on every attempt, limit 1..5 | exactly limit attempts, then `{:bugfix_exhausted, …}` (SC-004) |
| `verified` with regression `skipped` | treated as partial, next attempt (FR-013a) |
| drain during fix of attempt 2 | `{:halted, :superseded}`, resume at fix/2 (US5, SC-006) |
| drain at a reassess boundary | halted after the revert; resume at assess/(n+1) |
| missing bug skills | preflight refusal, nothing created (SC-007) |
| migration v12 → v13 | old rows read `:sdd`/`nil` |
| run-defaults parity incl. `run.bugfix.max_attempts`, `run.models.assess…` | both validators agree |
| design contract guard | passes (no new literals) |

Targeted runs:

```bash
mise exec -- mix test test/autonomous/bugfix_test.exs test/autonomous/bug_report_test.exs
mise exec -- mix test test/autonomous/feature_runner_bugfix_test.exs
mise exec -- mix test test/autonomous/run_defaults_parity_test.exs test/autonomous/store/migration_v13_test.exs
```

## 2. Opt-in, real harness

```bash
mise exec -- mix test --include integration test/integration/bugfix_contract_test.exs
```

Runs `speckit-bug-assess`, `-fix`, `-test` once on the scratch target with a seeded bug, checks
the files parse, and records the observed fields in `docs/harness-contract.md`.

## 3. End to end in the container

```bash
scripts/autonomous console --target <scratch-target>
```

In the console: Trigger → Single spec → *Bug fix*, paste a report of the seeded bug, start.
Expected: Mission Control shows assess · review · fix · test with `attempt 1/2`; the feature ends
done; the pull request body has a `## Bug fix` section with four report links; the branch holds a
single commit with the fix and the reports.

Then start a bugfix run from a report of documented behaviour: the feature escalates with
"bug report assessed invalid", and Escalations offers resume at the bugfix phases only.

## Deliberate surface change

The Configuration page gains a "bugfix phases" model group (assess, review, fix, test) for every
run. It shows run settings, not a feature, so it is outside FR-003's per-feature byte-identity.
