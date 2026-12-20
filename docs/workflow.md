# Autonomous workflow

End-to-end flow of the `autonomous` autonomous, spec-driven build
pipeline: operator → control plane (Coordinator, with the Ledger as a cost accumulator) → per-feature data
plane (the 7-phase Spec Kit pipeline) → terminals → human-resolve loop, or the
park/continue/end loop when the chain itself breaks.

Every run is a **stacked sequential run** — there is no other shape. One
feature builds at a time, in ascending numeric order (the `NNN` in its
filename), each branching from the previous completed feature's branch and
published as a PR against that base. There is no concurrency setting and no
dependency declaration to configure; a `## Prerequisites` section in a
breakdown file is inert prose.

```mermaid
flowchart TB
  OP([Operator · iex]) -->|Autonomous.run/1| PF[Preflight<br/>TargetPreflight.verify/2 · publishing credentials<br/>instance started from .autonomous.toml]
  PF --> BL[Load backlog<br/>specs/autonomous/breakdown/&lt;pkg&gt;/NNN-*.md<br/>order by NNN ascending · raises only on<br/>numerically duplicate numbers]
  BL --> CO{{Coordinator · per-run GenServer}}

  subgraph CTRL[Control plane]
    direction TB
    CO -->|release next| REL[Release.next/3<br/>anything running or awaiting answers ⇒ none<br/>store unwritable ⇒ none<br/>lowest-ordered pending ⇒ release<br/>any non-done terminal ⇒ stopped]
    LED[(Ledger · cost accumulator<br/>record / spent · never gates)]
    REL -->|release one at a time| RUN[FeatureRunner<br/>Task under RunnerSup]
  end

  RUN -->|allocate/reuse spec_number<br/>022: highest-plus-one on base ref<br/>refuses loud on a fresh collision| ALLOC{spec dir<br/>already exists?}
  ALLOC -->|yes, fresh allocation| SNFAIL(((failed · spec_number)))
  ALLOC -->|no, or reused on resume| WT[[git worktree add<br/>feature/spec_number-slug<br/>assert scaffold]]
  WT --> PIPE

  subgraph PIPE[Data plane · per-feature pipeline · claude CLI via jido_harness]
    direction TB
    SP[specify<br/>create-new-feature.sh → spec.md<br/>022: empty-checkpoint net armed] --> CL[clarify<br/>Opus reviewer]
    CL -->|emits NEEDS HUMAN| GESC{material<br/>ambiguity?}
    GESC -->|yes · interactive clarify off| ESC(((escalated)))
    GESC -->|yes · interactive clarify on| AW[awaiting_answers<br/>operator answers via answer/4]
    AW -->|answered · next round| CL
    AW -->|timeout or max rounds| ESC
    GESC -->|no · defaults applied| PL[plan<br/>setup-plan.sh + plan_stack → plan.md<br/>022: empty-checkpoint net armed]
    PL --> TK[tasks<br/>→ tasks.md<br/>022: empty-checkpoint net armed]
    TK --> AN[analyze<br/>vs constitution MUSTs]
    AN -->|finding ≥ threshold · attempts left| REM[auto-remediation<br/>corrective session]
    REM --> AN
    AN --> GHALT{gate}
    GHALT -->|Critical| HALT(((halted)))
    GHALT -->|High · threshold ≤ High| ESC
    GHALT -->|clean, below threshold,<br/>or exhausted + :proceed| IM[implement<br/>task chunks, writes src + tests]
    IM --> CV[converge] --> DONE(((done)))
    PIPE_FAIL[any phase: missing artifact · incomplete session ·<br/>branch drift · session died · converge not ready ·<br/>empty checkpoint] --> FAIL(((failed)))
    IM -->|missing dependency| ESC
  end

  PIPE -.each phase records cost.-> LED
  PIPE -.transcript per phase.-> TR[(Durable transcripts<br/>transcript_root NNN NN-phase)]
  PIPE -.every session: tap, mask, record.-> CV40[(Conversation file<br/>transcript_root conversations)]

  DONE -->|Worktree.commit → REMOVE| BR[Reviewable branch<br/>plan/tasks/contracts + src + tests<br/>pushed · PR opened against previous base]
  BR -->|next feature stacks here| RUN
  ESC -->|Worktree.commit → KEEP| KEPT[[Kept worktree<br/>for human]]
  HALT -->|Worktree.commit → KEEP| KEPT
  FAIL -->|Worktree.commit → KEEP| KEPT

  KEPT -->|human answers in<br/>breakdown Decisions<br/>commit on branch| RES[Autonomous.resolve/2<br/>frees worktree · keeps branch<br/>decision: :continue or :end]
  RES -->|re-run reuses branch| CO

  ESC -->|nothing left in flight| PARK[[Run parked<br/>stopped_by = feature, status, reason]]
  HALT --> PARK
  FAIL --> PARK
  SNFAIL -->|no worktree ever created| PARK
  PARK -->|new run/1, run_spec/2 refused<br/>for this repo until resolved| PARK
  PARK -->|operator decides| DEC{continue<br/>or end?}
  DEC -->|:continue| CO
  DEC -->|:end| ENDR[[Run completed<br/>outcome: ended_by_operator<br/>remaining pending → never_started]]

  DONE --> REP[[Final report<br/>done · escalated · halted · failed<br/>not_started · stopped_by · spend]]
  ESC --> REP
  HALT --> REP
  ENDR --> REP
  SNFAIL --> REP

  classDef term fill:#1f6feb,stroke:#0b3d91,color:#fff;
  classDef gate fill:#b45309,stroke:#7c2d12,color:#fff;
  classDef sink fill:#166534,stroke:#052e16,color:#fff;
  classDef park fill:#7c3aed,stroke:#4c1d95,color:#fff;
  class ESC,HALT,DONE,FAIL,SNFAIL term;
  class GESC,GHALT,DEC,ALLOC gate;
  class AW,REM park;
  class BR,REP sink;
  class PARK,ENDR park;
```

## Reading it

- **Control plane** (`Coordinator` + `Ledger`) is pure orchestration:
  `Release.next/3` releases exactly one feature at a time, in ascending
  numeric order. The `Ledger` only accumulates cost per phase (actual when the
  CLI reports it, estimate otherwise); spend is shown as a plain figure and
  never stops a run (the budget and circuit breaker were removed in 039).
  One-feature-at-a-time is a structural property of
  `Release.next/3` (rule: anything `:running` ⇒ release nothing), not a
  configured cap — there is no concurrency setting anywhere.
- **Data plane** is the Spec Kit loop run through the `claude` CLI, one phase
  per fresh `claude -p` session, in an isolated **git worktree** per feature.
- **Preflight first.** The instance was started from the target's
  `.autonomous.toml` (a start without it exits 83). Every run, resume and
  continue runs `TargetPreflight.verify/2` (skills, committed constitution, push
  remote) and the publishing-credential check before anything else.
- **Two gates** divert the linear pipeline: `clarify` escalates on a *material*
  `## NEEDS HUMAN` (→ `escalated`) — no run setting can wave that one through;
  with interactive clarify on (feature 029) the feature first waits in
  `:awaiting_answers` for operator answers, and escalates on timeout or after
  the last round;
  `analyze` halts on a Critical constitution violation (→ `halted`) and
  escalates on a High finding (→ `escalated`) when the run's severity threshold
  is High or lower.
- **Auto-remediation loop, and what happens when it runs out.** Before the
  analyze gate decides, a bounded corrective loop (feature 017) may retry
  findings at or above the threshold, up to a per-run attempt limit (default
  2). On exhaustion the gate reads the run's **exhaustion policy** (feature
  021, `auto_remediation_exhaustion_policy`, default `:escalate`): `:escalate`
  reproduces today's outcome exactly; `:proceed` advances the feature past a
  residual finding instead of diverting, and records what it advanced past on
  the run's report, the console, and the feature's PR body, so the PR reviewer
  sees it. Constitution 4.0.0 governs Critical by that same policy: no
  threshold reaches a Critical (it is the ceiling of the severity order), and
  only an exhausted loop plus an explicit `:proceed` advances past one — the
  default (`:escalate`), a loop that is off, and a loop with attempts left all
  still halt.
- **Failure gates.** A phase that reports success but produced nothing fails
  the feature: missing or untouched artifact, tool calls left unreturned
  (incomplete session), a session that ended off the feature branch (branch
  drift, never retried), a session that died at startup or ended without a
  result, converge reporting "not ready", or the empty-checkpoint net below.
  An untouched template artifact, an incomplete session and a session death
  are retried once; a plainly missing artifact is not.
  A session that lacks a tool writes `## NEEDS HUMAN` and the feature escalates
  with the missing dependency names (063).
- **Spec number allocation, before the worktree exists (022).** A breakdown
  package's `number` is local to that package, so it can repeat a number an
  earlier package or ad-hoc run already used. Before the worktree is
  created, the run allocates (or, on resume, reuses) a repo-monotonic
  `spec_number` — one past the highest conforming `specs/NNN-slug/` directory
  on the base ref — and composes the spec directory and branch from *that*,
  never the package-local `number`. A fresh allocation that collides with an
  existing directory refuses loud, before any phase runs: the base moved, or
  the numbering is damaged, and nothing legitimately fixes that but the
  operator.
- **Two independent nets against a phase that reports success and does
  nothing (022).** Neither knows the other exists, by design (SC-007: each
  catches the observed failure alone). *Net one* — every artifact lookup
  (`SpecDir`) inside `specify`/`plan`/`tasks`/`clarify`/`implement` is
  constrained to **this** feature's own spec id; a stacked worktree carries
  every earlier feature's `specs/` directory too, and an ambiguous or
  cross-feature match now resolves "not found," never another feature's file.
  *Net two* — the empty-checkpoint check: `specify`, `plan`, and `tasks` (the
  three phases whose whole contract is "produce a named file") fail right
  there, named, if the phase's artifact was absent when it started **and**
  the boundary commit is a no-op — before `analyze`/`implement` ever run on
  nothing. A phase re-running over output that already exists (an ordinary
  resume) is exempt; `clarify`/`analyze`/`implement`/`converge` are never
  checked by this net at all.
- **Terminals commit before teardown.** `:done` commits the generated branch,
  pushes it, and opens a PR against the previous feature's branch (or
  `pr_base` for the first), then removes the worktree; `escalated`/`halted`/
  `failed` commit then **keep** the worktree. Transcripts are written to a
  **durable** root that survives teardown. Every agent session (phase, implement
  chunk, remediation, describe) is also recorded in full — tool calls and
  results included — to a per-session conversation file there (feature 040),
  tapped from the SDK stream without ever touching the session's outcome, and
  watchable live from the console.
- **A broken link stops the chain.** As soon as a feature reaches a
  non-`:done` terminal state and nothing else is in flight, `Release.next/3`
  reports `{:stopped, id, status}`, distinct from "backlog exhausted". The Coordinator **parks** the run
  (`Store.Writer.park_run/2`), records `stopped_by`, and refuses any new
  `run/1`/`run_spec/2` for that repository until the operator resolves it.
- **Human-resolve loop** (fixing the stopping feature itself). Answer the
  escalation in the breakdown's `## Decisions` (specify regenerates the spec
  from it), commit on the branch, then resolve with an explicit decision.
- **Park/continue/end loop** (deciding what the *run* does next).
  `continue_run/0`, or `resolve(id, decision: :continue)`, flips the run back to `:in_flight`,
  resets the stopping feature to `:pending`, and resumes the chain in order
  from there. `end_run/0`, or `resolve(id, decision: :end)`, closes the run out —
  `outcome: :ended_by_operator`, every still-`:pending` feature recorded
  `:never_started` — and releases nothing further. Absent a decision, both
  `resolve/2` refuses to guess (`{:error, :decision_required}`).

## Bugfix workflow (070)

`run_spec(..., workflow: :bugfix)` walks four phases instead of the seven above. Publishing,
stacking and parking are unchanged.

```mermaid
flowchart TD
    A[assess] -->|valid| R[review]
    A -->|invalid / open questions| E((escalated))
    R -->|approve| F[fix]
    R -->|reject| N{attempts left?}
    F -->|applied| T[test]
    F -->|asks to reassess| N
    F -->|partial / not applied| E
    T -->|verified and confirmed| D((done))
    T -->|only the fix's own new tests fail, re-fix left, 072 row 10a| F
    T -->|deferred checks accepted, 072 row 10b| V((done, verify after merge))
    T -->|anything else| N
    N -->|yes: revert failed source, keep reports| A
    N -->|no| E
```

The shared session gates (missing dependencies, branch drift, session death, deadline,
backgrounded command, outstanding work, session error, missing report) apply to every bugfix
phase. Feature 072 inserts two `test` rows ahead of the reassess row (11):

| Row | Condition | Transition |
|---|---|---|
| 10 | `verified`, nothing unconfirmed | done |
| 10a | only tests the fix added/changed fail, reproduction and regression pass, `Reassess: no`, paths owned by this attempt, `max_refixes` not spent | back to `fix`, same attempt, no revert |
| 10b | `accept_deferred` and every non-passing check is an accepted deferral | done, verify after merge |
| 11 | otherwise | reassess (or exhausted) |

`max_refixes = 0` and `accept_deferred = false` reproduce 070 exactly. See `docs/runbook.md` →
"Bug fix from a report or an issue (070)" and its 072 subsections.

## Retired settings are refused, not ignored

There is no `pr_workflow` toggle and no `max_concurrency` setting — this
*is* the only run shape. Since 039 there is also no `budget_usd` (cost is
informational; runs never stop on spend) and no `containment_profile` (one
containment behaviour; run in the container). All four are refused loudly at
three independent edges, because each is read at a different time
(`AUTONOMOUS_PLAN_STACK` is refused at config load too since 059: declare
`run.plan_stack` in `.autonomous.toml`):

- `config/runtime.exs` raises at config load if `AUTONOMOUS_PR_WORKFLOW`,
  `AUTONOMOUS_MAX_CONCURRENCY`, `AUTONOMOUS_BUDGET_USD` or
  `AUTONOMOUS_CONTAINMENT_PROFILE` is set at all.
- `Application.start/2` aborts boot if any of the app-env keys is present.
- `run/1`, `run_spec/2`, `resume/2`, `resume_run/1`, `continue_run/1` refuse
  any of them as a run-start option with `{:error, {:preflight, [{:retired_option, key}]}}`,
  before any side effect.

See `docs/runbook.md` → "Parked runs" for the operator step-by-step.

## Attachments (047)

Single-spec runs may carry attachments (images, PDFs, text) supplied at start. The
orchestrator commits them to `specs/<id>-<slug>/attachments/` before the seed; `specify` and
`clarify` prompts name them and sessions open them with `Read`. No new phase or gate: an
unreadable attachment surfaces through the existing `## NEEDS HUMAN` clarify gate; a changed
file fails the feature at `FeatureRunner` entry. See `docs/runbook.md` → "Attachments (047)".
