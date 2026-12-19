defmodule Autonomous.Pipeline do
  @moduledoc """
  Pure phase transition table for a single feature.

  Ordered phases:

      specify → clarify → plan → tasks → analyze → implement → converge → done

  `next/3` is the whole decision surface — it advances a feature one phase, or
  diverts it to a terminal outcome via one of these gates:

  * **clarify gate** — the Opus reviewer wrote `## NEEDS HUMAN` into the spec.
    `signals.needs_human? == true` at the `:clarify` phase → `:escalated`.
  * **analyze gate** — the deterministic analyze pass found a finding at or
    above the run's severity threshold (`signals.gate_threshold`, default
    `:high`). A Critical finding (`signals.critical? == true`) → `:halted`;
    a High one (`signals.high? == true`) → `:escalated`. The threshold is an
    inclusive floor over `Severity`'s ordering, so raising it to `:critical`
    lets a High finding advance instead of diverting, and lowering it below
    `:high` creates no new terminal state (Low and Medium have none). Critical
    sits at the top of that ordering, so no threshold lets a Critical through
    — only the exhaustion policy below can, and only after the loop has spent
    its attempts on it.
  * **exhaustion policy** (feature 021, extended to Critical in constitution
    4.0.0) — when auto-remediation exhausted its attempts
    (`signals.exhausted? == true`) on a finding the run's threshold would
    otherwise divert, the run's `signals.exhaustion_policy` decides:
    `:escalate` (default, absent ⇒ this) reproduces the rows above
    byte-for-byte; `:proceed` advances instead. It never applies before the
    attempt limit is reached, and never applies to a finding the threshold
    would have let through anyway. Critical is governed by the same rule as
    High: `:escalate` halts it exactly as before, and only an explicit,
    recorded `:proceed` on an exhausted loop advances past it — annotated on
    the run's report, the console, and the PR body, never as a new status.
  * **artifact gate** — a phase returned a successful transcript but wrote none
    of the files it exists to produce, or left the Spec Kit template where its
    output belongs. `signals.missing_artifact` at `:plan`, `:tasks`, or
    `:implement` → `:failed`.
  * **incomplete-session gate** — a session reported success while tool calls it
    made were still unreturned, which in a headless one-shot means work that
    will never finish. `signals.outstanding_work? == true` → `:failed` with
    `{:incomplete_session, phase}`.
  * **converge gate** — converge itself reported the branch is not ready for
    human review. `signals.not_ready? == true` at `:converge` → `:failed`.

  The artifact, incomplete-session, and converge gates close a **false-green**
  class found in a live run: a phase can refuse, ask an unanswerable question, or no-op because an
  earlier artifact is missing, and still return a perfectly successful
  transcript. Every downstream phase then reports the problem in prose while the
  pipeline marches to `:done` and opens a PR for an unbuilt feature. Only a
  deterministic "did the file actually appear?" check catches this regardless of
  *why* the phase produced nothing.

  Gate signals are extracted upstream (in `RunPhase`) from the phase output and
  passed in; this module stays pure and side-effect free.
  """

  alias Autonomous.NeedsHuman
  alias Autonomous.Severity

  @ordered [:specify, :clarify, :plan, :tasks, :analyze, :implement, :converge]
  # Feature 070 — the bugfix workflow's phases. Their transition table is
  # `Autonomous.Bugfix`; only the session gates below are shared with it.
  @bugfix [:assess, :review, :fix, :test]
  @session_phases @ordered ++ @bugfix
  # The phases that scan for a missing-dependency section (063, 070).
  @dependency_phases [:implement, :converge] ++ @bugfix

  @typedoc "The kind of work a feature does (070), fixed at creation."
  @type workflow :: :sdd | :bugfix

  @typedoc "A pipeline phase. `:done` is the terminal marker, not in the run order."
  @type phase ::
          :specify
          | :clarify
          | :plan
          | :tasks
          | :analyze
          | :implement
          | :converge
          | :assess
          | :review
          | :fix
          | :test
          | :done

  @typedoc "Whether the phase itself succeeded or errored."
  @type outcome :: :ok | :error

  @typedoc "Gate signals extracted from the phase result by the caller."
  @type signals :: %{
          optional(:needs_human?) => boolean(),
          optional(:critical?) => boolean(),
          optional(:high?) => boolean(),
          optional(:gate_threshold) => Severity.severity(),
          optional(:exhausted?) => boolean(),
          optional(:exhaustion_policy) => :escalate | :proceed,
          optional(:not_ready?) => boolean(),
          optional(:missing_artifact) => String.t(),
          optional(:unfilled_artifact?) => boolean(),
          optional(:outstanding_work?) => boolean(),
          optional(:backgrounded) => [String.t()],
          optional(:branch_drift) => Autonomous.BranchGuard.drift(),
          optional(:session_died) => %{kind: :start_failed | :ended_early, excerpt: String.t()},
          # 071 — the session was cut at its deadline; `PhaseResult.put_deadline/2`.
          optional(:deadline) => Autonomous.PhaseResult.deadline(),
          # 063 — dependency names from an unresolved `## NEEDS HUMAN` section left
          # in this feature's `spec.md` by an implement/converge session.
          optional(:missing_dependencies) => [String.t()],
          # 067 — listed names that are aliases of a capability the image declares.
          optional(:declared_capabilities) => [{String.t(), atom()}, ...]
        }

  @typedoc "Result of a transition."
  @type transition ::
          {:cont, phase()}
          | {:done, :done}
          | {:escalated, term()}
          | {:halted, term()}
          | {:failed, term()}

  @doc "The ordered run phases (excludes the `:done` terminal marker)."
  @spec phases() :: [phase()]
  def phases, do: @ordered

  @doc "The workflow a phase atom belongs to (070; phase names are distinct between the two)."
  @spec workflow_of(atom()) :: workflow()
  def workflow_of(phase) when phase in @bugfix, do: :bugfix
  def workflow_of(_phase), do: :sdd

  @doc "The ordered phases of `workflow` (070)."
  @spec phases(workflow()) :: [phase()]
  def phases(:sdd), do: @ordered
  def phases(:bugfix), do: @bugfix

  @doc "The first phase of the pipeline."
  @spec first() :: phase()
  def first, do: hd(@ordered)

  @doc "The first phase of `workflow` (070)."
  @spec first(workflow()) :: phase()
  def first(workflow), do: hd(phases(workflow))

  @doc "Whether `phase` is a member of the ordered run phases of `workflow`."
  @spec phase?(atom(), workflow()) :: boolean()
  def phase?(phase, workflow \\ :sdd), do: phase in phases(workflow)

  @doc """
  Safely parse a phase name string (e.g. from a checkpoint/manifest file) into
  its atom — never `String.to_atom/1` on file-sourced content (atom-table
  safety). `:error` for anything not naming a real ordered phase of `workflow`,
  including a garbled or unrecognized value.
  """
  @spec parse(String.t(), workflow()) :: {:ok, phase()} | :error
  def parse(phase, workflow \\ :sdd)

  def parse(phase, workflow) when is_binary(phase) do
    atom = String.to_existing_atom(phase)
    if phase?(atom, workflow), do: {:ok, atom}, else: :error
  rescue
    ArgumentError -> :error
  end

  def parse(_phase, _workflow), do: :error

  @doc "The 1-indexed step number of `phase` in the run order of `workflow`."
  @spec step_of(phase(), workflow()) :: pos_integer()
  def step_of(phase, workflow \\ :sdd),
    do: Enum.find_index(phases(workflow), &(&1 == phase)) + 1

  @doc """
  The session gates every workflow shares: what can go wrong with the session
  itself, whatever the phase was meant to produce. Returns the terminal
  transition, or `nil` when the session passed and the phase's own gates decide.

  Precedence: missing dependencies, branch drift, session death, deadline,
  backgrounded command, outstanding work, any other error, missing artifact.
  """
  @spec session_gate(phase(), outcome(), signals()) :: transition() | nil
  def session_gate(phase, outcome, signals) when phase in @session_phases,
    do: gate(phase, outcome, signals)

  # Missing-dependency escalation (063, FR-010) — a session that cannot proceed
  # without something the fixed environment lacks says so in `spec.md` (070: in
  # the bug report directory's `needs-human.md`). Whatever the session's own
  # outcome was, the feature escalates naming the dependencies; the action
  # classifier only sets this signal after the drift and session-death gates, so
  # it never coexists with them.
  defp gate(phase, _outcome, %{missing_dependencies: names} = signals)
       when phase in @dependency_phases and is_list(names) do
    {:escalated, NeedsHuman.missing_dependencies_reason(signals)}
  end

  # Branch-drift gate (027, US2) — ahead of the incomplete-session clause and
  # every other error clause. A session that ended off the orchestrator's
  # branch is never a candidate for any other diagnosis: whatever it wrote
  # landed on the wrong branch, so the phase fails by naming the drift.
  defp gate(phase, :error, %{branch_drift: d}), do: {:failed, {:branch_drift, phase, d}}

  # Session-death gate (034) — right after branch drift, ahead of the
  # background-wait and incomplete-session gates. A session that died (the CLI
  # exited before or without a result) names the CLI's own message instead of a
  # generic error; `signals.session_died` is `%{kind:, excerpt:}`.
  defp gate(phase, :error, %{session_died: d}) when is_map(d),
    do: {:failed, {:session_died, phase, d}}

  # Deadline gate (071) — after session death (a dead session is not a deadline) and ahead of
  # the background-wait, incomplete-session and generic error clauses: a session the
  # orchestrator cut at its wall clock names the deadline and the command it was still
  # running. Terminal status, retry and escalation are unchanged (FR-011): this cell was
  # already `{:failed, {phase, :error}}`; only its reason term differs.
  defp gate(phase, :error, %{deadline: %{} = d}),
    do: {:failed, {:deadline_exceeded, phase, d}}

  # Background-wait gate (032, US1) — ahead of the plain incomplete-session
  # clause, which it also sets `outstanding_work?: true` alongside. A session that
  # ended its turn while a command the CLI had moved to the background was still
  # running names the command instead of the generic "incomplete session".
  defp gate(phase, :error, %{backgrounded: [_ | _] = cmds}),
    do: {:failed, {:backgrounded_command, phase, cmds}}

  # Incomplete-session gate — ahead of the generic error clause so the reason
  # names what actually happened. The upstream classifier reports this when a
  # session that *claimed* success ended with tool calls still unreturned: in a
  # headless one-shot, ending the turn ends the session, so work left in flight
  # is work that will never be finished or collected.
  defp gate(phase, :error, %{outstanding_work?: true}),
    do: {:failed, {:incomplete_session, phase}}

  defp gate(phase, :error, _signals), do: {:failed, {phase, :error}}

  # Artifact gate — a phase that wrote nothing has no meaningful output to gate on.
  defp gate(phase, :ok, %{missing_artifact: artifact}),
    do: {:failed, {:missing_artifact, phase, artifact}}

  defp gate(_phase, :ok, _signals), do: nil

  @doc """
  Decide the transition out of `phase` given the phase `outcome` and gate
  `signals`.

  Precedence: the session gates (`session_gate/3`) first; then the
  phase-specific gate; otherwise the feature advances (and advancing past
  `:converge` reaches `:done`). Spec-driven phases only — the bugfix table is
  `Autonomous.Bugfix.next/3`.
  """
  @spec next(phase(), outcome(), signals()) :: transition()
  def next(phase, outcome, signals \\ %{}) when phase in @ordered do
    session_gate(phase, outcome, signals) || phase_gate(phase, signals)
  end

  # The phase-specific gates, reached only by a session that passed.
  defp phase_gate(:clarify, %{needs_human?: true}), do: {:escalated, :needs_human}

  # Critical sits at the top of `Severity`'s ordering, so no threshold can let
  # it through — `Severity.at_or_above?(:critical, threshold)` is true for
  # every threshold a run can hold, and the High branch's threshold row has no
  # Critical counterpart to evaluate. The exhaustion policy is the one thing
  # that governs it (constitution 4.0.0): attempts spent on this very finding,
  # and an explicit `:proceed`.
  defp phase_gate(:analyze, %{critical?: true} = signals) do
    if exhausted?(signals) and exhaustion_policy(signals) == :proceed do
      advance_transition(:analyze)
    else
      {:halted, :critical_finding}
    end
  end

  defp phase_gate(:analyze, %{high?: true} = signals) do
    cond do
      not Severity.at_or_above?(:high, gate_threshold(signals)) ->
        advance_transition(:analyze)

      exhausted?(signals) and exhaustion_policy(signals) == :proceed ->
        advance_transition(:analyze)

      true ->
        {:escalated, :high_findings}
    end
  end

  defp phase_gate(:converge, %{not_ready?: true}), do: {:failed, :converge_not_ready}

  defp phase_gate(phase, _signals), do: advance_transition(phase)

  # The run's severity threshold, as an inclusive floor. Absent means `:high`,
  # the default — which reproduces the pre-threshold gate exactly.
  defp gate_threshold(signals), do: Map.get(signals, :gate_threshold) || :high

  # Whether auto-remediation exhausted its attempts on the final analyze run.
  # Absent means false, reproducing the pre-021 gate (feature 021 FR-002/SC-002).
  defp exhausted?(signals), do: Map.get(signals, :exhausted?, false)

  # The run's exhaustion policy. Absent means :escalate, the default — which
  # reproduces the pre-021 gate exactly (feature 021 FR-002/SC-002).
  defp exhaustion_policy(signals), do: Map.get(signals, :exhaustion_policy) || :escalate

  @spec advance_transition(phase()) :: transition()
  defp advance_transition(phase) do
    case advance(phase) do
      :done -> {:done, :done}
      next_phase -> {:cont, next_phase}
    end
  end

  @spec advance(phase()) :: phase()
  defp advance(phase) do
    case Enum.drop_while(@ordered, &(&1 != phase)) do
      [^phase, next | _] -> next
      [^phase] -> :done
    end
  end
end
