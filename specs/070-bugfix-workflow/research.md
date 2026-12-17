# Research: Bugfix workflow (070)

Every decision below was checked against the code (file references are to the tree at the start
of this feature) and against Spec Kit `main` (1.5.2.dev0, `extensions/bug`, `workflows/bugfix`).

## R1. Upstream contract: the `bug` extension

- **Decision**: Treat the three command files of the bundled `bug` extension (version 1.0.2,
  bundled since Spec Kit 0.9.5) as an external contract. One pure module, `Autonomous.BugReport`,
  is the only code that knows their report wording. It parses `assessment.md`, `fix.md`, `test.md`
  and our own `review.md` (see `contracts/bug-reports.md`).
- **Rationale**: Principle I requires fast-moving external contracts to sit behind one boundary.
  The fields we read are explicit in the upstream templates: `Verdict`, `Severity`, the
  `[NEEDS CLARIFICATION: …]` marker, `Status`, `## Deviations from Assessment`, `Result`, and the
  `## Checks Performed` table.
- **Alternatives**: Reading the session's final text instead of the files was rejected: the files
  are the upstream contract and are committed, so a resume can re-read them.

## R2. Skill names in the target

- **Decision**: In skills mode Spec Kit registers extension command `speckit.<ext>.<cmd>` as skill
  `speckit-<ext>-<cmd>` (`src/specify_cli/extensions/__init__.py:1411`, `_commands.py:128`). The
  bugfix phases invoke `speckit-bug-assess`, `speckit-bug-fix` and `speckit-bug-test`. The skill
  folder is `<integration dir>/speckit-bug-<cmd>/`.
- **Harness description**: `claude.json` today has `invocation: "/speckit-{command}"` and an
  integration dir, but no skill-folder template. Feature 066 requires every Claude literal to be a
  field read, so we add one field, `skill_dir: "speckit-{command}"`, to the harness description
  (Elixir `HarnessDescription` + Python reader, parity test `harness_catalog_parity_test`). The
  `invoke` call becomes `invoke(harness, "bug-assess")`.
- **Alternatives**: Deriving the folder by stripping `/` from the invocation would encode a Claude
  guess outside the description (066 guard).

## R3. Where the phase sequence lives

- **Decision**: `Pipeline` keeps its sdd table byte-identical. It gains workflow-aware arities
  (`phases/1`, `first/1`, `phase?/2`, `parse/2`, `step_of/2`), and the arity-0/1 forms stay
  as the sdd defaults so no existing caller changes. The shared session gates (missing
  dependencies, branch drift, session death, backgrounded, outstanding work, error, missing
  artifact) are extracted into `Pipeline.session_gate/3`, which `Pipeline.next/3` calls first
  (pure refactor, the sdd table tests pin it). Bugfix decisions live in a new pure module,
  `Autonomous.Bugfix`, whose `next/3` calls `Pipeline.session_gate/3` and then applies the
  bugfix gates (`contracts/bugfix-transitions.md`).
- **Rationale**: The bugfix loop is not linear (test → assess), so it needs a transition the sdd
  table has no vocabulary for: `{:reassess, cause}`. Keeping it in its own table mirrors
  `Remediation.next/2` (017), which sits beside `Pipeline` for the same reason.
- **Alternatives**: (a) Make `Pipeline.next/3` take a workflow and grow bugfix clauses: rejected,
  it mixes two tables and every sdd test would have to thread a workflow. (b) Read
  `.specify/workflows/bugfix/workflow.yml`: rejected (out of scope in the spec; the orchestrator's
  gates are not expressible there).

## R4. The re-assess loop in `FeatureRunner`

- **Decision**: `FeatureRunner.loop/12` picks the transition function by `feature.workflow`
  (`Pipeline.next/3` or `Bugfix.next/3`). A `{:reassess, cause}` transition is handled in the
  runner:
  1. checkpoint commit of the ending phase (as for `:cont`), recording the attempt;
  2. if `attempt == limit`: `{:escalated, {:bugfix_exhausted, attempt, cause}}`;
  3. otherwise, when the attempt changed source (`cause` is a test result or a fix reassessment),
     revert (R5); a rejected review changed no source and skips the revert;
  4. checkpoint `%{phase: :assess, bugfix_attempt: n + 1}`;
  5. drain check (069): a pending drain halts as superseded here, so resume starts at assess of
     attempt n + 1 on already-reverted code;
  6. continue at `:assess` with `attempt + 1` and the evidence paths.
- **Attempt state**: the loop carries `bugfix_attempt` (1-based) next to `step`. It is recorded on
  every phase attempt and on the checkpoint (store v13, R7), and passed to `PhaseRequest` so
  prompts get the slug and evidence for that attempt.
- **Limit**: `RunContext.bugfix_max_attempts` (R8), default 2.

## R5. Reverting a failed attempt

- **Decision**: New `Worktree.revert_attempt(wt, base, keep_prefix, message)`, called right
  after the boundary commit (which stages everything, so the tree is clean):
  - lists `git diff --name-only base HEAD` outside `keep_prefix` (`.specify/bugs/`);
  - restores each path present at `base` (`git checkout base -- <paths>`) and removes each path
    absent at `base` (`git rm -q -- <paths>`);
  - commits `speckit: <id> revert bugfix attempt <n>` (`:noop` when nothing changed).
  `base` is `Worktree.fork_point(wt, stack_base || Config.pr_base())`, the same base the `:done`
  squash uses (`feature_runner.ex:1208`): a single-spec branch is forked fresh, so the fork point
  is the code before attempt 1. Any failing git command (diff, checkout, rm, commit) ⇒
  `{:failed, {:bugfix_revert_failed, detail}}` with that command's stderr. Tests provoke it with a
  path that cannot be restored (e.g. a directory replaced by a file under a read-only parent) or
  through an injected git runner.
- **Correction (implementation)**: the fork point is *older* than the bug report file and the
  attachments, both committed on the feature branch. Reverting to it with only `.specify/bugs/`
  kept would delete the report the next attempt reads, so `keep_prefix` is a list: the reports
  directory, the seed file the prompts name (`PhaseRequest.report_ref/2`) and
  `Attachment.directory/1`.
- **Rationale**: Matches the clarified FR-014 (one revert commit, reports kept). On `:done` the
  existing squash collapses everything, so the pull request carries only the verified change
  (SC-008) with no extra code.
- **Alternatives**: `git revert <sha>…` per boundary commit: rejected, the fix and test boundary
  commits also carry the report files, which must stay. `reset --hard base`: rejected, it deletes
  the reports.

## R6. Gate signals

- **Decision**: `RunFeaturePhase.classify_gate/4` gains clauses for the four bugfix phases. Each
  resolves the attempt's report directory (`BugDir.path(feature, attempt)`), reads the file and
  calls `BugReport.parse_*`. Results become signals: `%{bug: %{...}}` (shape in
  `data-model.md`). A missing file is `missing_artifact` (not retried, as today); a file still
  equal to its upstream skeleton or with no outcome field sets `unfilled_artifact?` (PhaseStep
  retries once) and `missing_artifact: "<file> (unfilled template)"`, exactly as
  `run_feature_phase.ex:408` does for plan/tasks today. This matches existing PhaseStep semantics; FR-008 is worded accordingly.
- **Missing dependencies**: for bugfix sessions the fixed-environment note points at
  `.specify/bugs/<slug>/needs-human.md` (prompt variant `fixed_environment_bugfix.md`), and
  `NeedsHuman.Scan.missing_dependencies/2` takes the file to scan. Scan runs after assess, fix and
  test (review never runs code).

## R6a. Same-attempt re-runs and the upstream no-overwrite rule

- **Finding**: In automated mode each upstream command refuses an existing report and switches
  to a new unique slug. A retry (unfilled report, session death), or a resume that re-runs a
  phase of the same attempt, would then write to another directory and our gate would see a
  missing artifact.
- **Decision**: Before every session of a bugfix phase, the edge removes from the working tree
  the attempt's report for that phase and for every later phase (`BugDir.clear_from/3`), in
  `RunFeaturePhase` just before the session starts (so PhaseStep retries are covered too).
  Removal of a committed file is picked up by the next boundary commit. The prompts also pin the
  slug and forbid choosing another one.
- **Alternatives**: Pre-authorizing overwrite in the prompt: rejected, the upstream text refuses
  in automated mode whatever the prompt says, and we cannot test the model's compliance.

## R6b. Assess and review must not change source

- **Decision**: After an assess or review session, `RunFeaturePhase` lists paths changed since
  the phase started (`Worktree.changed_paths/3` against the pre-session HEAD, plus untracked
  files) outside `.specify/bugs/`; a non-empty list becomes the signal `out_of_scope: paths`, and
  `Bugfix.next/3` fails `{:bugfix_scope, phase, paths}` (contract row 1). Fix and test are not
  checked (fix is meant to change source; test's upstream guard is advisory and its changes are
  caught by the reviewer of the next attempt or the PR).

## R7. Store schema v13

- **Decision**: three appended attributes, each `nil` on old rows:
  - `speckit_feature_run.workflow` (`nil` reads `:sdd`);
  - `speckit_phase_attempt.bugfix_attempt` (`nil` for sdd and old rows);
  - `speckit_checkpoint.bugfix_attempt`.
  One migration `{13, "append feature workflow and bugfix attempt", &add_bugfix_fields/1}`
  following `add_issue`/`add_attempt_harness` (`store/migrations.ex:264-290`).
- **Rationale**: Phase attempts already key on `phase` atom + `ordinal`, so new phases fit; only
  the workflow and the attempt number need storage. A resume without a store checkpoint (git-trail
  recovery, `recovery/evidence.ex`) recovers the attempt as the highest report directory of the
  feature that holds an `assessment.md` (pure `BugDir.latest_attempt/2`).

## R8. Configuration and routing

- **Decision**:
  - Harness description `models.defaults` gains `assess: opus`, `review: opus`, `fix: sonnet`,
    `test: sonnet` (assess and review are diagnosis/judgement, fix and test mirror implement).
    Updated together: `priv/harnesses/claude.json`, `test/support/harnesses/stub.json`,
    `HarnessDescription @default_keys/@default_atoms`, Python `HARNESS_DEFAULT_KEYS`.
  - `Config @routed_phases`, `HarnessRoute @routable`, Python `HARNESS_ROUTE_KEYS`, `RunDefaults
    @phases` and Python `RUN_PHASES` gain the four phases.
  - New `[run.bugfix]` group, one key `max_attempts` (integer 1–5, default 2, same range and
    wording as `analyze.auto_remediation_attempt_limit`): `RunDefaults @groups`, the
    `group in ~w(...)` guard, `app_env/2` → `:bugfix_max_attempts`; Python `RUN_KEYS` (+ `RUN_BUGFIX`)
    and `priv/prompts/init_schema.md` (parity test); `RunContext` key `bugfix_max_attempts`;
    `SettingSource @file_keys`; run option `bugfix_max_attempts:`.
- **Configuration page**: the model rows iterate `Pipeline.phases/0`; they gain a separate
  "bugfix phases" group from `Pipeline.phases(:bugfix)`. This is a run-level page, not a feature
  surface, so FR-003's byte-identity (feature surfaces) is unaffected; recorded as a deliberate
  change in `quickstart.md`.

## R8a. Spec numbers of bugfix features

- **Finding**: `Worktree.spec_dirs/2` (`worktree.ex:487`) lists only `specs/` on the base, and
  `SpecNumber.allocate/2` takes highest + 1. A merged bugfix creates no `specs/NNN-*`, so its
  number would be allocated again.
- **Decision**: `Worktree.spec_dirs/2` also lists the entries of `.specify/bugs/` on the base.
  Their names start with the spec id (`BugDir.slug/2`), so `SpecNumber.parse/1` counts them;
  attempt suffixes (`-2`) do not change the prefix. The `{:spec_dir_exists, entry}` refusal now
  covers both trees.

## R9. Starting a bugfix run

- **Decision**: `run_spec/2` accepts `workflow: :sdd | :bugfix` (strings `"sdd"`/`"bugfix"` from
  the console). It is popped before `run/1` like `:issue`. `run/1`, `continue_run/1`, `resume/2`,
  `resume_run/1` refuse it with `{:error, {:unsupported_option, :workflow}}` (pattern of
  `reject_issue_opt/1`, `autonomous.ex:230`). Any other value ⇒ `{:error, {:invalid_workflow, v}}`.
  `SingleSpec.build/3` takes `workflow:`; `store_features/1`, `Writer.open_run/add_features`,
  `Recovery.to_feature/1`, `checkpoint_identity/2`, `Query.feature_detail/1` and `Export` carry it
  (the 051 `issue` path).
- **Bug report text**: the description; for an issue run the issue block already built by
  `PhaseRequest.append_issue` (051) is the report, so assess gets the same third-party-data
  framing.
- **Console**: `TriggerLive` single-spec form gets a two-option `fieldset.option-group`
  ("Feature (spec-driven)" / "Bug fix"), default feature, passing `workflow: :bugfix` only when
  chosen (the `issue` precedent at `trigger_live.ex:349`).

## R10. Preflight

- **Decision**: `TargetPreflight.verify/2` gains `workflow: :sdd` (default). For `:bugfix` it adds
  one check per harness routed for `assess|fix|test`: `<integration dir>/<skill_dir("bug-<cmd>")>/`
  exists, collecting missing names into one problem
  `{:bugfix_skills_missing, harness, dir, names}`; `Report.format_reason/1` renders it with the
  install hint `specify extension add bug`. `spec_run_opts/4` passes the workflow.
  The sdd path adds no call (byte-identical).

## R11. Operator surfaces and PR text

- **Decision**:
  - Reasons: one renderer module `Autonomous.BugfixOutcome.describe/1` (nil for others), chained
    into `Report.format_reason/1`'s catch-all next to `PublishOutcome.describe/1`, and used by
    `EscalationsLive.reason_text/1` (which today falls back to raw terms, `escalations_live.ex:841`).
  - Phase strip: `CoreComponents.phase_strip/1` gains optional `workflow` and `attempt` attrs;
    absent ⇒ unchanged. Cells from `Pipeline.phases(workflow)`; the assess cell sublabel reads
    `attempt k/n` (the analyze remediation sublabel pattern). `phase_position/1` and the
    `FeatureDrawer` timeline use the workflow's list. `ConsoleReadModel` feature slice gets
    `workflow` and `bugfix_attempt` (from phase telemetry metadata).
  - Escalations resume `<select>` and `default_phase/1` use `Pipeline.phases(workflow)`.
  - Run Detail card head: a `.run-context-chip` "bug fix · attempt k" when bugfix; phase-attempt
    rows show `assess #01 · attempt 2`.
  - Run report: `Coordinator.build_report/2` gains `bugfix: %{id => %{attempts: n}}` (only bugfix
    features); `Report.format_status/1` adds `bugfix: 003 attempts=2` lines, nil when empty.
  - PR body: `BugfixNote.pr_note/1` (`""` for sdd) inserted before `Issue.pr_note/2` in
    `PrText.build/3`; lists the four report paths of the final attempt, attempts used and
    severity.
- **Rationale**: Every addition is nil/`""`-when-absent, the established byte-identity pattern
  (`HarnessNote`, `Attachments.pr_note`, `harnesses_lines`).

## R12. Constitution

- **Decision**: MINOR amendment to 18.4.0 in the same change:
  - Principle V: bugfix gates (invalid ⇒ escalate; open questions ⇒ escalate; reviewer reject or
    an unverified fix ⇒ a bounded reassessment, exhaustion ⇒ escalate; a bugfix feature never ends
    done without a confirmed `verified`); for bugfix sessions the `## NEEDS HUMAN` rule reads the
    attempt's `needs-human.md`.
  - Development Workflow: name the bugfix workflow next to the sdd loop, and state that the
    reassessment loop sits below the review gate the way auto-remediation sits below the analyze
    gate (a reject on the last attempt is the diversion that is never retried past).
- **Rationale**: Without the amendment the reassessment after a reviewer reject would read as
  "retrying a gate diversion past the human stand-in" (Development Workflow bullet 2).
