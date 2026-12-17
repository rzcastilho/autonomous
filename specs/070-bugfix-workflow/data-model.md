# Data Model: Bugfix workflow (070)

## Feature (`lib/autonomous/feature.ex`)

| Field | Type | Default | Notes |
|---|---|---|---|
| `workflow` | `:sdd \| :bugfix` | `:sdd` | Fixed at creation (`SingleSpec.build/3`); backlog features are always `:sdd`. Persisted on `speckit_feature_run.workflow`; `nil` reads `:sdd` (`Recovery.to_feature/1`, `checkpoint_identity/2`). |

## Workflow phase lists (`Pipeline`)

| Workflow | `phases/1` | Resumable boundaries (`Reconcile`) |
|---|---|---|
| `:sdd` | specify, clarify, plan, tasks, analyze, implement, converge (unchanged) | unchanged |
| `:bugfix` | assess, review, fix, test | assess, review, fix (a test boundary is the done signal, like converge) |

`phases/0`, `first/0`, `phase?/1`, `parse/1`, `step_of/1` keep meaning `:sdd`.

## Bugfix attempt (runner state, recorded)

| Field | Where | Notes |
|---|---|---|
| `bugfix_attempt` | `FeatureRunner.loop` state | 1-based; starts at 1, +1 on each `{:reassess, cause}` |
| `bugfix_attempt` | `speckit_phase_attempt` (v13) | every bugfix phase attempt; `nil` for sdd |
| `bugfix_attempt` | `speckit_checkpoint` (v13) | resume restarts at `{phase, bugfix_attempt}` |
| limit | `RunContext.bugfix_max_attempts` | 1–5, default 2; run option > checkpoint > `run.bugfix.max_attempts` > default |

State transitions of one attempt (full table in `contracts/bugfix-transitions.md`):

```text
assess ──checks ok──▶ review ──approve──▶ fix ──applied──▶ test ──verified+confirmed──▶ done
  │ invalid ⇒ escalated        │ reject ⇒ reassess     │ deviation ⇒ reassess   │ partial/failed/unconfirmed ⇒ reassess
  │ open questions ⇒ escalated │                        │ partial|not-applied ⇒ escalated
reassess: attempt < limit ⇒ [revert if source changed] → assess(attempt+1); attempt = limit ⇒ escalated (exhausted)
```

## Bug report directory (`Autonomous.BugDir`, pure)

| Function | Result |
|---|---|
| `slug(feature, attempt)` | `"<spec_id>-<slug>"` for 1, `"<spec_id>-<slug>-<n>"` for n > 1 |
| `path(feature, attempt)` | `".specify/bugs/" <> slug` (relative to the worktree) |
| `file(feature, attempt, kind)` | kind ∈ `:assessment \| :review \| :fix \| :test \| :needs_human` → `assessment.md`, `review.md`, `fix.md`, `test.md`, `needs-human.md` |
| `evidence(feature, attempt)` | paths of attempt n−1's existing files (for the n-th assess prompt) |
| `latest_attempt(feature, dir_names)` | highest n whose directory holds `assessment.md`; recovery fallback |
| `keep_prefix/0` | `".specify/bugs/"` (never reverted) |
| `clear_from(feature, attempt, phase)` | report files of `phase` and every later phase of the attempt (removed before each session, FR-020a) |

## Parsed reports (`Autonomous.BugReport`, pure; contract in `contracts/bug-reports.md`)

```elixir
%{verdict: :valid | :needs_reproduction | :invalid, severity: :critical | :high | :medium | :low | nil,
  open_questions: [String.t()], invalid_reason: String.t() | nil}          # assessment
%{decision: :approve | :reject, reasons: String.t()}                       # review
%{status: :applied | :partial | :not_applied, reassess?: boolean(), deviations: String.t()}  # fix
%{result: :verified | :partial | :failed, checks: [%{check: String.t(), result: atom()}],
  unconfirmed: [String.t()]}                                               # test
```

Each parser returns `{:ok, map} | :unfilled` (no outcome field, or the upstream skeleton).

## Gate signals (`RunFeaturePhase.classify_gate/4` → `Bugfix.next/3`)

`last_signals` gains `bug: parsed_report` for bugfix phases and `out_of_scope: [path]` for assess
and review, plus the existing
cross-cutting keys (`branch_drift`, `session_died`, `missing_dependencies`, `backgrounded`,
`outstanding_work?`, `missing_artifact`, `unfilled_artifact?`). sdd signals are unchanged.

## Reason terms (rendered by `BugfixOutcome.describe/1`)

| Term | Status | Rendering (plain words) |
|---|---|---|
| `{:bugfix_invalid, why}` | escalated | "bug report assessed invalid: why" |
| `{:needs_human, {:bugfix_questions, [q]}}` | escalated | "needs human — open questions in the assessment: q1; q2" |
| `{:bugfix_fix_status, :partial \| :not_applied}` | escalated | "fix reported partial / not applied" |
| `{:bugfix_exhausted, n, cause}` | escalated | "no fix held after n attempts; last: …" (cause below) |
| `{:bugfix_revert_failed, detail}` | failed | "could not revert the failed attempt: detail" |
| `{:bugfix_scope, phase, paths}` | failed | "phase changed files outside the bug report: paths" |
| `{:bugfix_skills_missing, harness, dir, names}` | preflight refusal | "harness h: dir lacks names; install with: specify extension add bug" |
| `{:invalid_workflow, v}` | start refusal | "unknown workflow v (expected sdd or bugfix)" |

`cause` ∈ `{:rejected, reasons}` · `{:reassess, deviations}` · `{:test, result, unconfirmed}`.
`{:unsupported_option, :workflow}` uses the existing unsupported-option refusal (rendering added).

## Store schema v13 (`Store.Migrations`)

| Table | Appended attribute | Old rows |
|---|---|---|
| `speckit_feature_run` | `workflow` | `nil` ⇒ `:sdd` |
| `speckit_phase_attempt` | `bugfix_attempt` | `nil` |
| `speckit_checkpoint` | `bugfix_attempt` | `nil` |

Export: `"workflow"` only when `:bugfix`; `"bugfix_attempt"` only when non-nil (051 pattern), so
an sdd export is byte-identical.

## Run defaults (`[run]` in `.autonomous.toml`)

| Key | Type | Default |
|---|---|---|
| `run.models.assess` / `review` / `fix` / `test` | model name accepted by the routed harness | harness default (`opus`, `opus`, `sonnet`, `sonnet` for Claude) |
| `run.bugfix.max_attempts` | integer 1–5 | 2 |
| `run.harness.assess` / `review` / `fix` / `test` | harness name | `run.harness.default` |
