# Quickstart: validating 072

All commands through mise (`mise exec -- …`). Hermetic scenarios use `Autonomous.FakeAcp`
(`test/support/fake_acp.ex`) with `write_file` steps that drop the report fixtures of
`contracts/test-report-markers.md` into the attempt dir. Contracts: `contracts/bugfix-transitions.md`
(routing), `contracts/test-report-markers.md` (report grammar), `contracts/operator-interface.md`
(surfaces), `data-model.md` (records).

## 1. Pure routing

```bash
mise exec -- mix test test/autonomous/bugfix_test.exs test/autonomous/bug_report_test.exs \
  test/autonomous/deferral_guard_test.exs test/autonomous/bugfix_route_test.exs
```

Expect: rows 10a/10b per contract; parity sweep — with `refix_left: 0, accept_deferred: false` every 070
fixture routes exactly as 070 (SC-005); every 070 fixture parses to the same 070 fields.

## 2. Re-fix replay (SC-002, US2)

`test/autonomous/feature_runner_bugfix_refix_test.exs`: FakeAcp sessions
`assess(valid) → review(approve) → fix(applied, adds tests/test_retry.py) → test(test_only_new_test) →
fix(applied) → test(verified)`.

Expect: the 5th session is `fix` (not `assess`); no `revert bugfix attempt` commit on the branch;
`test.refix-1.md` and `fix.refix-1.md` committed in the attempt-1 dir; the 5th prompt contains the
`bug_refix.md` block; feature `:done` with `bugfix_attempt == 1`; `bugfix_outcomes` has one
`route: :refix` entry. Variants: the test file not in the changes ⇒ 070 routing with a `not_owned` note;
`max_refixes: 0` ⇒ 070 routing; a second test-only report with bound 1 ⇒ reassess with `refix_spent`.

## 3. Verify-after-merge replay (SC-003, SC-004, US3)

`test/autonomous/feature_runner_bugfix_deferred_test.exs` with `test_deferred_ci.md`:

- `bugfix_accept_deferred: true` ⇒ `:done`, reason `{:done, :verify_after_merge}`, annotation lists the
  CI check; PR body has `### Verify after merge`.
- default ⇒ exactly the 070 outcome (reassess, then exhausted).
- `test_deferred_environment_docker.md` with declared `docker = true` (test seam `:capabilities`) ⇒ refused
  `{:declared_capability, :docker}`, routed as not run.
- `test_deferred_environment_lockfile.md` naming a package in a committed `poetry.lock` ⇒ refused
  `{:project_dependency, "poetry.lock"}`.

## 4. Cause visible everywhere, survives restart (US1, SC-001)

`test/autonomous/web/run_detail_bugfix_outcomes_test.exs`, `mission_control_bugfix_test.exs`,
`report_test.exs`, `bugfix_note_test.exs`: a run whose attempt 1 review rejects. Expect the
`attempt 1 ended: review rejected the assessment: …` text on Run Detail, drawer, Mission Control, the
`bugfix:` report line and the PR body; restart the store-backed console (`ConsoleHydration` rebuild) and the
same text renders. A v13 record (fixture) renders byte-identically to 071.

## 5. Migration

`test/autonomous/store/migration_v14_test.exs` (new, after `migration_v13_test.exs`): a v13 store migrates to v14; every feature run reads
`bugfix_outcomes: nil → []`, `verify_after_merge: nil`; checkpoints read `bugfix_refix: nil`.

## 6. Guidance scoping (US4)

`test/autonomous/actions/run_feature_phase_test.exs`: resume at `test` of attempt 1 with `:prompt` ⇒
guidance in attempt-1 `test` and re-fix `fix`; not in attempt-2 `assess|review|fix|test`. sdd resume
behaviour unchanged (existing tests).

## 7. Settings parity

```bash
mise exec -- mix test test/autonomous/run_defaults_parity_test.exs test/autonomous/target_file_py_test.exs
```

`run.bugfix.max_refixes = 4` and `accept_deferred = "yes"` are refused by both validators with the same
key-named reason.

## 8. Full suite and sdd byte-identity (SC-006)

```bash
mise exec -- mix test
```

The existing sdd prompt/golden tests (`prompts_test`, `conversation_golden_071_test`, pipeline parity)
pass unchanged.

## 9. Opt-in real run

`mise exec -- mix test --include integration test/integration/bugfix_contract_test.exs` against the
LedgerLite fixture, with a bug whose new test is seeded to assert the wrong value: confirm the real
`test` session writes `Reassess` and `[fix-test: …]` in the parseable form.
