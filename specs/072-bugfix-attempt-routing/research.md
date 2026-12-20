# Research: Bugfix Attempt Outcome Routing (072)

Every decision below is grounded in the code as of `main` @ 36aa506 (features 070, 071 merged).
No NEEDS CLARIFICATION remained after the spec's clarify session (2026-12-19); the items here are
the implementation choices the spec left open.

## R1 — Where the new routes are decided

- **Decision**: Extend the pure table `Bugfix.next/3` with two rows between row 10 (clean `verified`)
  and row 11 (reassess): **10a** re-fix → `{:refix, {:test_only, checks}}`, **10b** verify after
  merge → `{:done, {:verify_after_merge, deferred}}`. The bound and the setting reach the table as
  signals (`signals.bugfix_route = %{refix_left: n, accept_deferred: bool}`), extracted by the runner
  from `step_opts`, so the decision is fully pure (Principle I).
- **Rationale**: Today the attempt *limit* is applied by the runner (`reassess/6` → `within_limit/3`)
  because exhaustion is a terminal the table cannot see. The re-fix bound is different: when it is
  spent the answer is simply row 11, a table outcome. Putting it in the table keeps "bound 0 ⇒ 070
  routing" (FR-010, SC-005) provable by a pure parity sweep with no runner.
- **Alternatives**: runner converts `{:refix, _}` into a reassess when the bound is spent (rejected:
  splits one decision across two modules and makes the parity sweep need the runner).

## R2 — Test report markers (no upstream support)

- **Decision**: Markers are bracket tokens in the `Notes` cell of a `## Checks Performed` row, plus
  one new bullet field. Grammar in `contracts/test-report-markers.md`:
  - `- **Reassess**: no | yes` — explicit statement on reopening the assessment. Absent ⇒ unknown ⇒
    no re-fix (FR-008 (d) requires an explicit "no").
  - `[fix-test: <path>]` — this failing check is a test the fix added or changed, in `<path>`
    (repeatable in one cell).
  - `[deferred: <category>: <reason>]`, and for `environment` `[deferred: environment <subject>: <reason>]`.
- **Rationale**: The upstream `speckit.bug.test` template has a 4-column table with a free `Notes`
  cell; brackets survive the existing cell splitter (`BugReport.cells/1` masks code spans, not
  brackets) and cannot be produced by accident in prose. One explicit field for reassessment avoids
  reading intent from free text (Principle II: never invent an outcome).
- **Alternatives**: a separate `## Deferred Checks` section (rejected: duplicates the check rows and
  invites disagreement between two places); free-text detection (rejected by the spec's Assumptions).

## R3 — Confirming the fix owns the failing tests (FR-008a)

- **Decision**: After the `test` boundary commit, compute
  `Worktree.changed_paths(repo, branch, fork_point)` minus the kept prefixes (`.specify/bugs/`, the
  bug report file, the attachments dir). Every `[fix-test: path]` named by a failing/not-run check
  must be in that set. Edge module `BugfixRoute.Scan`; the pure comparison is `BugfixRoute.owned/2`.
- **Rationale**: `revert_attempt/4` restores every non-kept path to the fork point at each reassess,
  so the net diff from the fork point *is* this attempt's source change set — no new stored
  "attempt base" commit is needed. Rows 1 (scope gate) already guarantee assess/review changed
  nothing outside the report dir.
- **Alternatives**: record HEAD at each attempt start in the checkpoint (rejected: new field, same
  answer); trust the marker (rejected in clarify Q2).

## R4 — Deferral guard (FR-017)

- **Decision**: Pure `DeferralGuard.accept(deferral, caps, dependencies)`:
  - category not in `ci production repeated-runs external-service environment` ⇒ refused (`:unknown_category`);
  - `ci | production | repeated-runs | external-service` ⇒ accepted;
  - `environment <subject>` with the `docker` capability on ⇒ refused `{:declared_capability, :docker}`
    whatever the subject (checked first: any service — a database, a queue — can be brought up through
    the engine; this is the r000021 case, where `postgres` is no alias of any capability). "On" is read
    through the 067 `Capabilities` struct, not a second list;
  - otherwise `environment <subject>` ⇒ refused `{:declared_capability, cap}` when `Capability.match(subject, caps)`
    returns `{:ok, cap}` (the 067 registry, no second list); refused `{:project_dependency, file}` when
    the subject names a dependency in a committed manifest/lockfile; otherwise accepted. A missing
    subject ⇒ refused (`:no_subject`).
  The edge (`DeferralGuard.Scan.dependencies/2`) reads only tracked files: the declared manager `files`
  (`DeclaredEnvironment.Manager.files`, feature 054) plus a fixed list of well-known manifest names at the
  worktree root (`package.json`, `package-lock.json`, `yarn.lock`, `pnpm-lock.yaml`, `mix.exs`,
  `mix.lock`, `requirements*.txt`, `pyproject.toml`, `poetry.lock`, `Pipfile.lock`, `go.mod`, `go.sum`,
  `Cargo.toml`, `Cargo.lock`, `Gemfile.lock`, `composer.lock`), and does a case-insensitive whole-word
  match of the subject.
- **Rationale**: SC-004 (0% acceptance when the environment provides it). The capability side reuses
  067 exactly (FR-017). The dependency side is a conservative refusal: a false refusal only costs the
  070 route; a false acceptance would ship an unverified fix.
- **Alternatives**: no dependency check, prompt only (rejected: the 106 run skipped a lockfile install);
  a fixed list of "containerizable services" matched against the subject when `docker` is on (rejected: a
  second list, and it misses whatever it does not name); docker-on refusal only when the subject is a docker
  alias (rejected: misses the r000021 database, SC-004);
  parse each ecosystem's manifest (rejected: per-ecosystem parsers for a refusal heuristic).

## R5 — Keeping the test report the re-fix must address

- **Decision**: On a re-fix the runner, after the boundary commit, renames the attempt's `fix.md` and
  `test.md` to `fix.refix-<k>.md` / `test.refix-<k>.md` in the same attempt dir and commits
  (`speckit: <id> archive reports for re-fix <k>`). The `fix` session gets a new evidence block
  (`priv/prompts/bug_refix.md`) naming `test.refix-<k>.md`. `BugDir.clear_from/3` is unchanged (it only
  removes the canonical names).
- **Rationale**: `RunFeaturePhase.clear_reports/3` deletes `fix.md` and `test.md` before a `fix`
  session (070 R6a); without archiving, the re-fix session could not read what to address. Archived
  files live under `.specify/bugs/` (keep prefix), so a later reassess never reverts them and the
  attempt's history stays reviewable in the PR.
- **Alternatives**: skip `clear_reports` for re-fix (rejected: upstream command then finds an existing
  report — the very bug R6a fixed).

## R6 — Recording the attempt cause durably (FR-001, FR-025)

- **Decision**: Store schema **v14**: `speckit_feature_run` gains `bugfix_outcomes` (list, default `[]`
  read from `nil`) and `verify_after_merge` (map or `nil`); `speckit_checkpoint` gains `bugfix_refix`
  (non-negative integer or `nil`). Written in the same boundary transaction as the attempt row and
  checkpoint, through `Writer.record_phase_attempt/2`'s payload (optional `:bugfix_outcome`,
  `:verify_after_merge`), exactly as 021's `:advanced_with_findings`.
- **Rationale**: One transaction per boundary (009 R7) — a crash can never leave a checkpoint naming
  attempt 2 with no cause for attempt 1. Feature-run level (not phase-attempt level) because surfaces
  read per feature and causes are keyed by attempt, not by phase row.
- **Alternatives**: derive causes from committed report files at render time (rejected: that is the
  #96 problem); put the cause on the `test` phase-attempt row (rejected: a review reject ends at the
  `review` row; surfaces would need to scan every row).

## R7 — Guidance scoping across attempts (FR-022)

- **Decision**: Agent state gains `resume_attempt` (set by `feature.init` from the resumed checkpoint's
  `bugfix_attempt`; `nil` for sdd). `RunFeaturePhase.resume_prompt_for/3` delivers guidance iff
  `attempt == resume_attempt` and (`phase == resume_phase`, or `resume_phase == :test` and
  `phase == :fix` with `bugfix_refix > 0`). The sdd branch (`resume_attempt == nil`) is unchanged.
- **Rationale**: Guidance was written about that attempt's state; a new attempt starts from a reverted
  tree. Including the re-fix `fix` when resumed at `test` matches the spec ("that phase's re-fix loop").
- **Alternatives**: deliver to every session of the attempt (rejected: assess of the same attempt was
  already done); deliver to the next attempt's assess as evidence (rejected: not asked; the reports
  already carry the evidence).

## R8 — Settings

- **Decision**: `run.bugfix.max_refixes` (integer 0–3, default 1) and `run.bugfix.accept_deferred`
  (boolean, default `false`) in `.autonomous.toml`; run options `bugfix_max_refixes`,
  `bugfix_accept_deferred`; same precedence and recording as `bugfix_max_attempts` (run option >
  checkpoint/record > file > default; `SettingSource` keys; recorded only for a run holding a bugfix
  feature). Both validators (`scripts/target_file.py`, `RunDefaults`) gain the keys;
  `run_defaults_parity_test` covers them.
- **Rationale**: FR-010/FR-014; identical shape to the existing bugfix key keeps the 059 machinery.

## R9 — Constitution amendment

- **Decision**: **19.0.0 (MAJOR)**. Principle V's bugfix paragraph currently says "a bugfix feature
  MUST NOT reach `:done` without a confirmed `verified` result" and "a test result that is not a
  `verified` … start[s] a reassessment". US2 changes the second (a confined failure re-fixes without
  revert); US3 relaxes the first behind an opt-in, recorded, surfaced setting — the same class as 3.0.0 /
  4.0.0 (exhaustion policy `proceed`), which were MAJOR. Development Workflow's gate bullet names the
  re-fix as below the verification gate, not a retry past it.
- **Rationale**: Governance: weakening a MUST is backward-incompatible governance.

## R10 — Prompts

- **Decision**: New fragments `priv/prompts/bug_test_markers.md` (Reassess field, `[fix-test: …]`;
  appended to `test` when `max_refixes > 0`), `bug_test_deferred.md` (categories, `[deferred: …]`, use
  declared capabilities first; appended to `test` only when `accept_deferred` is on), `bug_fix_tests.md`
  (name every test file added or changed in `fix.md`'s changes list; appended to `fix` when
  `max_refixes > 0`), `bug_refix.md` (re-fix evidence block for `fix`). Placed before
  `session_budget.md` (071 keeps it last). With `max_refixes = 0` and `accept_deferred = false` every
  bugfix prompt is byte-identical to 071.

## R11 — Log line (FR-005)

- **Decision**: `Logger.info("bugfix #{id}: attempt #{n} ended (#{route}): #{BugfixOutcome.cause_text(cause)}")`
  at the runner's re-fix / reassess / exhausted boundary, after the store write. `BugfixOutcome` gains a
  public `cause_text/1` (today private `cause/1`) so the log uses the single wording (FR-002).
