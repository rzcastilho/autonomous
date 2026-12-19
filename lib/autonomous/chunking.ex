defmodule Autonomous.ChunkScope do
  @moduledoc """
  The unit dispatched to one chunk session (data-model.md §4): a single
  task-phase, the end-of-run sweep of leftover tasks, or the unstructured-plan
  fallback that hands the whole list to one bare `/speckit-implement` session.
  """

  alias Autonomous.TaskPlan.{Task, TaskPhase}

  @type t :: {:task_phase, TaskPhase.t()} | {:sweep, [Task.t()]} | :whole_list
end

defmodule Autonomous.ChunkAttempt do
  @moduledoc """
  One dispatched chunk session (data-model.md §6) — the spec's *Chunk Attempt*
  entity. Carried through the loop by the caller (`ChunkRunner`) and rendered
  into transcripts, telemetry, and the roll-up. `Chunking.next/2` itself does
  not append to a `ChunkState`'s history; that bookkeeping belongs to the edge
  module that actually runs sessions.
  """

  alias Autonomous.ChunkScope

  defstruct scope: nil,
            attempt: 1,
            outcome: nil,
            completed_before: 0,
            completed_after: 0,
            cost: 0.0,
            transcript: nil

  @type t :: %__MODULE__{
          scope: ChunkScope.t(),
          attempt: pos_integer(),
          outcome: :ok | :exhausted | :error | nil,
          completed_before: non_neg_integer(),
          completed_after: non_neg_integer(),
          cost: float(),
          transcript: String.t() | nil
        }

  @doc "True when the attempt completed at least one task — the FR-011 vs FR-012 discriminator."
  @spec progress?(t()) :: boolean()
  def progress?(%__MODULE__{completed_before: before, completed_after: aft}), do: aft > before
end

defmodule Autonomous.ChunkState do
  @moduledoc """
  `Chunking.next/2`'s whole loop state (data-model.md §7). Holds no process
  state and no IO handles — `plan` is re-read and threaded back in via
  `signals.plan` before every decision (FR-006), never trusted stale.
  """

  alias Autonomous.{ChunkAttempt, TaskPlan}

  defstruct plan: nil,
            cursor: 1,
            attempt: 1,
            no_progress: 0,
            sessions_used: 0,
            ceiling: 0,
            swept?: false,
            # 032: set when a scope was re-dispatched because its session ended
            # on a backgrounded command; a second backgrounding fails the scope.
            # Reset whenever a fresh scope is dispatched or the cursor advances.
            background_retried?: false,
            # 034: set when a scope was re-dispatched because its session died
            # (CLI exited before or without a result); a second death fails the
            # scope. Same lifecycle as `background_retried?`.
            session_died_retried?: false,
            history: []

  @type t :: %__MODULE__{
          plan: TaskPlan.t(),
          cursor: pos_integer(),
          attempt: pos_integer(),
          no_progress: non_neg_integer(),
          sessions_used: non_neg_integer(),
          ceiling: non_neg_integer(),
          swept?: boolean(),
          background_retried?: boolean(),
          session_died_retried?: boolean(),
          history: [ChunkAttempt.t()]
        }
end

defmodule Autonomous.Chunking do
  @moduledoc """
  Pure decision surface for the implement step's chunk loop — the
  `Pipeline.next/3` analogue for one feature's task-phases. No IO, no process
  state, no `:telemetry` (Constitution I). See
  `specs/015-implement-phase-chunking/contracts/chunking.md` for the full
  decision table and failure-reason vocabulary this module implements.
  """

  alias Autonomous.ChunkState
  alias Autonomous.Config
  alias Autonomous.NeedsHuman
  alias Autonomous.TaskPhaseRef
  alias Autonomous.TaskPlan
  alias Autonomous.TaskPlan.{Task, TaskPhase}

  @type outcome :: :ok | :exhausted | :error

  @type signals :: %{
          optional(:outcome) => outcome(),
          optional(:progress?) => boolean(),
          optional(:plan) => TaskPlan.t(),
          optional(:drain?) => boolean(),
          optional(:transient?) => boolean(),
          # Not part of the documented contract signal set — plumbed through so
          # row 2's `{:session_error, term()}` reason carries the real failure,
          # rather than `nil`.
          optional(:error) => term(),
          # 027, US2 — set by `ChunkRunner` when the dispatched session's
          # branch drifted; unconditionally terminal (row 0).
          optional(:branch_drift) => Autonomous.BranchGuard.drift(),
          # 032, US1 — commands the session left backgrounded and never read back
          # (`PhaseResult.stranded_background/1`), lifted by `ChunkRunner`.
          optional(:backgrounded) => [String.t()],
          # 034 — the session died instead of finishing (`PhaseResult.session_died/1`).
          optional(:session_died) => %{kind: :start_failed | :ended_early, excerpt: String.t()},
          # 071 — the session was cut at its deadline (`PhaseResult.put_deadline/2`), lifted
          # by `ChunkRunner`; only row 4 reads it.
          optional(:deadline) => Autonomous.PhaseResult.deadline(),
          # 063 — the session left an unresolved `## NEEDS HUMAN` section in
          # `spec.md` (`NeedsHuman.Scan`), lifted by `ChunkRunner`.
          optional(:missing_dependencies) => [String.t()],
          # 067 — see `NeedsHuman.Scan.classify/3`.
          optional(:declared_capabilities) => [{String.t(), atom()}, ...]
        }

  @type reason ::
          {:stuck_task_phase, TaskPhaseRef.t(), non_neg_integer()}
          | {:session_ceiling, pos_integer()}
          | {:unchecked_tasks, [String.t()]}
          | {:session_error, term()}
          | {:branch_drift, :implement, Autonomous.BranchGuard.drift()}
          | {:backgrounded_command, TaskPhaseRef.t(), [String.t(), ...]}
          | {:session_died, TaskPhaseRef.t(), %{kind: atom(), excerpt: String.t()}}
          | {:deadline_exceeded, TaskPhaseRef.t(), map()}

  @type decision ::
          {:dispatch, Autonomous.ChunkScope.t(), ChunkState.t()}
          | {:skip, TaskPhase.t(), ChunkState.t()}
          | {:done, ChunkState.t()}
          | {:halted, :superseded, ChunkState.t()}
          | {:failed, reason(), ChunkState.t()}
          | {:escalated, {:needs_human, tuple()}, ChunkState.t()}

  @doc """
  Freeze the session ceiling (research R8) and build the initial loop state.

  `ceiling = per_task_phase * max(task_phase_count, 1) + headroom`, resolved
  once here and never recomputed — a session that appends task-phases must not
  raise its own budget.

  Options:
    * `:from_ordinal` — resume cursor (FR-021), default `1`.
    * `:sessions_used` — carried session count; `0` on operator resume (FR-013b).
  """
  @spec start(TaskPlan.t(), keyword()) :: ChunkState.t()
  def start(%TaskPlan{} = plan, opts \\ []) do
    task_phase_count = max(TaskPlan.task_phase_count(plan), 1)

    ceiling =
      Config.implement_sessions_per_task_phase() * task_phase_count +
        Config.implement_sessions_headroom()

    %ChunkState{
      plan: plan,
      cursor: Keyword.get(opts, :from_ordinal, 1),
      attempt: 1,
      no_progress: 0,
      sessions_used: Keyword.get(opts, :sessions_used, 0),
      ceiling: ceiling,
      swept?: false,
      history: []
    }
  end

  @doc """
  Decide the next thing to do given the loop `state` and the just-folded
  `signals` (empty on the very first call, before any session has run). See
  contracts/chunking.md §2 for the full table; row precedence is documented
  inline below where this implementation's evaluation order departs from the
  table's literal numbering.
  """
  @spec next(ChunkState.t(), signals()) :: decision()
  def next(%ChunkState{} = state, signals \\ %{}) do
    state = %{state | plan: Map.get(signals, :plan, state.plan)}
    outcome = Map.get(signals, :outcome)
    progress? = Map.get(signals, :progress?, false)
    drain? = Map.get(signals, :drain?, false)
    transient? = Map.get(signals, :transient?, false)
    limit = Config.implement_no_progress_limit()

    cond do
      # Row 0 (027, US2) — branch drift is unconditionally terminal, ahead of
      # every other row: the session already wrote (or half-wrote) to the
      # wrong branch, so outcome/progress no longer matter.
      Map.has_key?(signals, :branch_drift) ->
        {:failed, {:branch_drift, :implement, Map.get(signals, :branch_drift)}, state}

      # Row D (034) — the session died (CLI exited before or without a result).
      # Right after drift, ahead of every outcome row. One re-dispatch of the
      # same scope; a second death or a requested drain fails it by name. The re-dispatch consumes a session, so the ceiling
      # still bounds it.
      is_map(Map.get(signals, :session_died)) ->
        died_retry(state, Map.get(signals, :session_died), drain?)

      # Row M (063) — the session named a missing dependency of the fixed
      # environment in `spec.md`. Terminal and not retried: a fresh session would
      # meet the same environment. After drift and session death, ahead of the
      # background-wait and every outcome row.
      is_list(Map.get(signals, :missing_dependencies)) ->
        {:escalated, NeedsHuman.missing_dependencies_reason(signals), state}

      # Row B (032, US1) — the session ended on a command the CLI moved to the
      # background. Ahead of every outcome row: the session reported success (or
      # exhaustion), but its verification never ran to a result. One re-dispatch of
      # the same scope with a corrective note; a second backgrounding fails it by
      # name. A re-dispatch consumes a session, so the ceiling still bounds it.
      match?([_ | _], Map.get(signals, :backgrounded)) ->
        background_retry(state, Map.get(signals, :backgrounded), drain?)

      # Row 2 — a genuine (non-transient) session error always fails.
      outcome == :error and not transient? ->
        {:failed, {:session_error, Map.get(signals, :error)}, state}

      # Row 4 — checked ahead of the general exhaustion-continuation rows
      # (3/5) so a no-progress streak that just reached the limit fails as
      # stuck rather than continuing once more.
      #
      # 071: when the streak's last session was cut at its deadline, the reason names the
      # deadline and the command still running instead of "stuck". Same condition, same
      # moment, same retry behaviour (FR-011); a replay without the signal is unchanged.
      outcome == :exhausted and not progress? and state.no_progress + 1 >= limit ->
        {:failed, stuck_reason(current_ref(state), limit, Map.get(signals, :deadline)), state}

      # Rows 1/3/5 — redispatch the same scope: a transient error retry, an
      # exhausted-with-progress continuation, or an exhausted-without-progress
      # continuation (not yet at the limit). A requested drain (069) replaces the
      # re-dispatch with a superseded halt, after every failure check above. The session ceiling (row 6) is
      # checked here too, ahead of the redispatch itself — the contract's note
      # "the ceiling can never be exceeded, only reached" only holds if a
      # continuation streak stops being re-dispatched once `sessions_used`
      # reaches it, which the literal top-down table order alone would not
      # guarantee.
      continuing?(outcome, transient?) ->
        continue(state, outcome, progress?, drain?)

      # Every other outcome (:ok, or no outcome yet on the very first call)
      # is a boundary: the just-folded scope (if any) is done with its one
      # normal-budget session, whether or not it finished every task inside
      # it — leftovers past this point are reconciled by the sweep (rows
      # 12/13), not by re-dispatching the same task-phase.
      true ->
        state |> advance_cursor_on_success(outcome) |> decide_next(outcome, drain?)
    end
  end

  @doc """
  Wall-clock deadline (ms) for one session over `scope`:
  `max(Config.phase_timeout(), Config.implement_chunk_timeout_per_task() * n)`
  where `n` is the number of tasks the session is handed — the task-phase's
  tasks, the sweep's leftovers, or, for the unstructured `:whole_list`
  fallback, every task still unchecked in `plan`.

  A flat per-phase ceiling failed live (mod-player 003): a 6-task setup phase
  finished in 10 min, the 23-task foundational phase that followed needed 51
  and was cut at 50 — one minute short of its last task. The floor keeps
  small scopes generous; the per-task term lets a dense scope earn the time
  it needs instead of being judged by the flat number.
  """
  @spec deadline_ms(Autonomous.ChunkScope.t(), TaskPlan.t()) :: pos_integer()
  def deadline_ms(scope, %TaskPlan{} = plan) do
    n = scope_task_count(scope, plan)
    max(Config.phase_timeout(), Config.implement_chunk_timeout_per_task() * n)
  end

  defp scope_task_count({:task_phase, %TaskPhase{tasks: tasks}}, _plan), do: length(tasks)
  defp scope_task_count({:sweep, tasks}, _plan), do: length(tasks)
  defp scope_task_count(:whole_list, plan), do: length(TaskPlan.incomplete(plan))

  @doc """
  Operator-facing sentence for a terminal failure `reason()` (SC-002,
  contracts/chunking.md §3). The reasons are exhaustive by construction —
  `reason()`'s union has no other member, so there is no catch-all clause here
  (Constitution II: fail loud rather than paper over a fifth shape with a
  generic message). `{:branch_drift, :implement, d}` (027) is not rendered
  here — `PublishOutcome.describe/1` already covers it, phase-generically,
  and is what every operator surface calls first.
  """
  @spec failure_sentence(reason()) :: String.t()
  def failure_sentence({:branch_drift, :implement, %{expected: expected, observed: observed}}) do
    Autonomous.PublishOutcome.describe(
      {:branch_drift, :implement, %{expected: expected, observed: observed}}
    )
  end

  def failure_sentence({:backgrounded_command, %TaskPhaseRef{} = ref, cmds}) do
    ~s(task-phase #{ref.number || ref.ordinal} "#{ref.title}" ended waiting on backgrounded command: #{List.first(cmds)})
  end

  def failure_sentence({:session_died, %TaskPhaseRef{}, %{kind: _, excerpt: _}} = reason),
    do: Autonomous.Report.format_reason(reason)

  def failure_sentence({:deadline_exceeded, %TaskPhaseRef{}, %{deadline_ms: _}} = reason),
    do: Autonomous.DeadlineOutcome.describe(reason)

  def failure_sentence({:stuck_task_phase, %TaskPhaseRef{} = ref, limit}) do
    ~s(task-phase #{ref.number || ref.ordinal} "#{ref.title}" made no progress in #{limit} consecutive sessions)
  end

  def failure_sentence({:session_ceiling, n}) do
    "feature exhausted its implement session budget (#{n} sessions)"
  end

  def failure_sentence({:unchecked_tasks, ids}) do
    "tasks still unchecked after the sweep: #{Enum.join(ids, ", ")}"
  end

  def failure_sentence({:session_error, r}) do
    "implement session failed: #{inspect(r)}"
  end

  # ---- background-wait retry (row B) ----------------------------------------

  # Order: already retried, ceiling, drain (069), dispatch — a real failure
  # outranks the drain, which only replaces the re-dispatch.
  defp background_retry(%ChunkState{background_retried?: true} = state, cmds, _drain?),
    do: {:failed, {:backgrounded_command, current_ref(state), cmds}, state}

  defp background_retry(
         %ChunkState{sessions_used: used, ceiling: ceiling} = state,
         _cmds,
         _drain?
       )
       when used >= ceiling,
       do: {:failed, {:session_ceiling, ceiling}, state}

  defp background_retry(state, _cmds, true), do: {:halted, :superseded, state}

  defp background_retry(state, _cmds, false) do
    {:dispatch, scope, state1} = dispatch_same(state, current_scope(state))
    {:dispatch, scope, %{state1 | background_retried?: true}}
  end

  # ---- session-death retry (row D) -------------------------------------------

  defp stuck_reason(ref, limit, %{} = d),
    do: {:deadline_exceeded, ref, Map.put(d, :no_progress, limit)}

  defp stuck_reason(ref, limit, nil), do: {:stuck_task_phase, ref, limit}

  defp died_retry(%ChunkState{session_died_retried?: true} = state, d, _stop?),
    do: {:failed, {:session_died, current_ref(state), d}, state}

  defp died_retry(state, d, true), do: {:failed, {:session_died, current_ref(state), d}, state}

  defp died_retry(%ChunkState{sessions_used: used, ceiling: ceiling} = state, _d, _stop?)
       when used >= ceiling,
       do: {:failed, {:session_ceiling, ceiling}, state}

  defp died_retry(state, _d, _stop?) do
    {:dispatch, scope, state1} = dispatch_same(state, current_scope(state))
    {:dispatch, scope, %{state1 | session_died_retried?: true}}
  end

  # ---- continuation folding -------------------------------------------------

  defp continuing?(:error, true), do: true
  defp continuing?(:exhausted, _progress?), do: true
  defp continuing?(_outcome, _transient?), do: false

  defp continue(state, :exhausted, true, drain?),
    do: continue_dispatch(%{state | no_progress: 0}, drain?)

  defp continue(state, :exhausted, false, drain?),
    do: continue_dispatch(%{state | no_progress: state.no_progress + 1}, drain?)

  defp continue(state, :error, _progress?, drain?), do: continue_dispatch(state, drain?)

  # Order: ceiling, drain (069), dispatch. A drain halt consumes no session.
  defp continue_dispatch(state, drain?) do
    cond do
      state.sessions_used >= state.ceiling -> {:failed, {:session_ceiling, state.ceiling}, state}
      drain? -> {:halted, :superseded, state}
      true -> dispatch_same(state, current_scope(state))
    end
  end

  # ---- boundary advance + next-scope selection ------------------------------

  # A task-phase's cursor only ever moves forward on its own successful
  # (`:ok`) completion — never at dispatch time, or a continuation fold (rows
  # 1/3/5 above) would compute `current_scope/1` against the *next* task-phase
  # instead of the one actually being retried. A sweep/`:whole_list` boundary
  # needs no cursor (there is none to advance); `decide_next/3` below reaches
  # `:done` or the unchecked-tasks failure for those directly.
  defp advance_cursor_on_success(state, :ok) do
    case current_scope(state) do
      {:task_phase, tp} ->
        %{
          state
          | cursor: tp.ordinal + 1,
            attempt: 1,
            no_progress: 0,
            background_retried?: false,
            session_died_retried?: false
        }

      _ ->
        state
    end
  end

  defp advance_cursor_on_success(state, _outcome), do: state

  defp decide_next(state, outcome, drain?) do
    cond do
      # Row 6 — ceiling reached with no continuation in play (a fresh
      # task-phase/sweep/fallback dispatch would exceed it).
      state.sessions_used >= state.ceiling ->
        {:failed, {:session_ceiling, state.ceiling}, state}

      # Row 7 (026) — drain requested at a boundary (the just-folded session
      # succeeded). Mid-scope re-dispatches check the drain themselves (069:
      # `continue_dispatch/2`, `background_retry/3`).
      drain? and outcome == :ok ->
        {:halted, :superseded, state}

      # Row 8 — FR-004 fallback: unstructured plan, nothing dispatched yet.
      not state.plan.structured? and state.sessions_used == 0 ->
        dispatch_new(state, :whole_list)

      # Row 9 — pre-complete task-phase (e.g. an out-of-scope completion, or
      # never touched this run at all): skip without dispatching.
      state.cursor <= TaskPlan.task_phase_count(state.plan) and
          task_phase_complete_at_cursor?(state.plan, state.cursor) ->
        {:ok, tp} = TaskPlan.at(state.plan, state.cursor)

        {:skip, tp,
         %{
           state
           | cursor: state.cursor + 1,
             attempt: 1,
             no_progress: 0,
             background_retried?: false,
             session_died_retried?: false
         }}

      # Row 10 — normal task-phase dispatch.
      state.cursor <= TaskPlan.task_phase_count(state.plan) ->
        {:ok, tp} = TaskPlan.at(state.plan, state.cursor)
        dispatch_new(state, {:task_phase, tp})

      # Row 11 — every task-phase dispatched/skipped and the whole list is
      # checked off: done, before ever considering a sweep.
      TaskPlan.complete?(state.plan) ->
        {:done, state}

      # Row 12 — the one-time sweep of whatever is still unchecked.
      not state.swept? ->
        dispatch_new(%{state | swept?: true}, {:sweep, TaskPlan.incomplete(state.plan)})

      # Row 13 — swept already, still unchecked tasks remain: fail by name.
      true ->
        {:failed, {:unchecked_tasks, Enum.map(TaskPlan.incomplete(state.plan), &task_name/1)},
         state}
    end
  end

  # ---- scope derivation ------------------------------------------------------

  defp current_scope(%ChunkState{plan: %TaskPlan{structured?: false}}), do: :whole_list

  defp current_scope(%ChunkState{swept?: true} = state),
    do: {:sweep, TaskPlan.incomplete(state.plan)}

  defp current_scope(%ChunkState{cursor: cursor, plan: plan}) do
    case TaskPlan.at(plan, cursor) do
      {:ok, tp} -> {:task_phase, tp}
      :error -> :whole_list
    end
  end

  # The stuck-task-phase reason (row 4) needs a `TaskPhaseRef` identity even
  # when the exhausted scope is the sweep or the unstructured fallback, neither
  # of which is a real numbered task-phase — synthesize a sentinel ref so the
  # operator sentence (contracts/chunking.md §3) still names *something*.
  defp current_ref(state) do
    case current_scope(state) do
      {:task_phase, tp} -> TaskPlan.ref(tp)
      {:sweep, _tasks} -> sweep_ref(state)
      :whole_list -> whole_list_ref()
    end
  end

  defp sweep_ref(state) do
    %TaskPhaseRef{
      ordinal: TaskPlan.task_phase_count(state.plan) + 1,
      number: "sweep",
      title: "final sweep"
    }
  end

  defp whole_list_ref, do: %TaskPhaseRef{ordinal: 1, number: nil, title: "tasks.md"}

  # ---- dispatch helpers --------------------------------------------------

  defp dispatch_new(state, scope) do
    {:dispatch, scope,
     %{
       state
       | attempt: 1,
         sessions_used: state.sessions_used + 1,
         background_retried?: false,
         session_died_retried?: false
     }}
  end

  defp dispatch_same(state, scope) do
    {:dispatch, scope,
     %{state | attempt: state.attempt + 1, sessions_used: state.sessions_used + 1}}
  end

  # ---- misc ----------------------------------------------------------------

  defp task_phase_complete_at_cursor?(plan, cursor) do
    case TaskPlan.at(plan, cursor) do
      {:ok, tp} -> TaskPhase.complete?(tp)
      :error -> false
    end
  end

  defp task_name(%Task{id: id}) when is_binary(id), do: id
  defp task_name(%Task{line: line, text: text}), do: "line #{line}: #{String.slice(text, 0, 60)}"
end
