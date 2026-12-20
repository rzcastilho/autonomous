defmodule Autonomous.ConsoleHydration do
  @moduledoc """
  Pure hydration of one console row from a durable run record
  (`specs/023-console-restart-hydration/contracts/console-hydration.md`). No
  Mnesia, Phoenix, Coordinator, or `:telemetry` dependency — `now` is always
  an injected parameter (Principle I, FR-012).

  `from_record/3` turns one recorded feature + the run's cost entries into a
  `recorded_slice()`; `layer/3` combines that with a live slice (Coordinator
  status ∪ `ConsoleReadModel` projection, or `nil`) under the seed/reconcile
  precedence table (§3); `apply_update/2` applies the same table's update
  column to an already-hydrated row for a `:feature_updated` broadcast — the
  one that must never blank a hydrated row (FR-011, SC-004). `elapsed_ms`
  is `Autonomous.ExecutionTime.elapsed_ms/2` over the union of
  recorded and live windows (`specs/024-elapsed-execution-time`); `now` is
  the one clock read this module needs, injected by every caller.
  """

  alias Autonomous.{ExecutionTime, Pipeline}

  @type phase_cell :: %{
          state: :active | :completed,
          outcome: term(),
          cost: number() | nil,
          model: String.t() | nil
        }

  @type chunk_cell :: map()

  @type recorded_slice :: %{
          status: atom(),
          slug: String.t() | nil,
          group: atom() | nil,
          spec_number: pos_integer() | nil,
          current_phase: atom() | nil,
          phases: %{atom() => phase_cell()},
          spend: float(),
          windows: [ExecutionTime.window()],
          elapsed_ms: non_neg_integer() | nil,
          chunk: chunk_cell() | nil,
          remediation: nil,
          pr_url: String.t() | nil
        }

  @type row :: map()

  @diverted [:escalated, :halted, :failed]
  # 070: what a bug fix's row carries on top of a spec-driven one.
  @bugfix_keys [
    :workflow,
    :bugfix_attempt,
    :bugfix_max_attempts,
    :bugfix_outcomes,
    :bugfix_refix,
    :verify_after_merge
  ]

  @default_row %{
    status: :pending,
    windows: [],
    elapsed_ms: nil,
    slug: nil,
    group: nil,
    spec_number: nil,
    current_phase: nil,
    phases: %{},
    spend: 0.0,
    chunk: nil,
    remediation: nil,
    pr_url: nil
  }

  # ---- 1. from_record/3 -----------------------------------------------------

  @doc """
  Builds one feature's recorded contribution to a console row
  (contracts/console-hydration.md §1). `recorded_feature` is one element of
  `Autonomous.run_detail/1`'s `:features` list; `cost_entries` is
  that run detail's `:cost_entries`. Every field is read with `Map.get` —
  a record missing any of them never raises (FR-013).
  """
  @spec from_record(map(), [map()], DateTime.t()) :: recorded_slice()
  def from_record(recorded_feature, cost_entries, now) do
    phase_attempts = Map.get(recorded_feature, :phase_attempts) || []
    checkpoint = Map.get(recorded_feature, :checkpoint)
    status = Map.get(recorded_feature, :status)
    current_phase = checkpoint_phase(checkpoint)

    phases =
      phase_attempts
      |> last_attempt_per_phase()
      |> trim_after_phase(current_phase)
      |> mark_diverted(status, current_phase)

    windows = ExecutionTime.from_attempts(phase_attempts)

    %{
      status: status,
      slug: Map.get(recorded_feature, :slug),
      group: Map.get(recorded_feature, :group),
      spec_number: Map.get(recorded_feature, :spec_number),
      current_phase: current_phase,
      phases: phases,
      spend: spend_for(phase_attempts, cost_entries || []),
      windows: windows,
      elapsed_ms: ExecutionTime.elapsed_ms(windows, now),
      chunk: checkpoint_chunk(checkpoint),
      remediation: nil,
      pr_url: Map.get(recorded_feature, :pr_url)
    }
    |> Map.merge(bugfix_keys(recorded_feature, checkpoint, phase_attempts))
  end

  # 070: present only for a bug fix, so a spec-driven row is unchanged.
  defp bugfix_keys(%{workflow: :bugfix} = feature, checkpoint, phase_attempts) do
    attempts = for %{bugfix_attempt: n} <- phase_attempts, is_integer(n), do: n

    attempt =
      (is_map(checkpoint) && Map.get(checkpoint, :bugfix_attempt)) ||
        Enum.max(attempts, fn -> 1 end)

    %{workflow: :bugfix, bugfix_attempt: attempt}
    |> Map.merge(Map.take(feature, [:bugfix_max_attempts]))
    |> put_recorded_outcomes(feature)
    |> put_refix(checkpoint)
    |> put_annotation(feature)
  end

  defp bugfix_keys(_feature, _checkpoint, _attempts), do: %{}

  # 072: present only once there is something to show, so a v13 or outcome-less row is unchanged.
  defp put_recorded_outcomes(row, feature) do
    case Map.get(feature, :bugfix_outcomes) do
      [_ | _] = outcomes -> Map.put(row, :bugfix_outcomes, outcomes)
      _ -> row
    end
  end

  defp put_refix(row, %{bugfix_refix: k}) when is_integer(k) and k > 0,
    do: Map.put(row, :bugfix_refix, k)

  defp put_refix(row, _checkpoint), do: row

  defp put_annotation(row, %{verify_after_merge: %{} = annotation}),
    do: Map.put(row, :verify_after_merge, annotation)

  defp put_annotation(row, _feature), do: row

  defp last_attempt_per_phase(phase_attempts) do
    ordered = MapSet.new(Pipeline.phases(:sdd) ++ Pipeline.phases(:bugfix))

    Enum.reduce(phase_attempts, %{}, fn attempt, acc ->
      phase = Map.get(attempt, :phase)

      if MapSet.member?(ordered, phase) do
        Map.put(acc, phase, %{
          state: :completed,
          outcome: Map.get(attempt, :outcome),
          cost: Map.get(attempt, :cost_usd),
          model: Map.get(attempt, :model)
        })
      else
        acc
      end
    end)
  end

  defp trim_after_phase(phases, nil), do: phases
  defp trim_after_phase(phases, current_phase), do: Map.drop(phases, later_phases(current_phase))

  defp mark_diverted(phases, status, current_phase)
       when status in @diverted and not is_nil(current_phase) do
    existing = Map.get(phases, current_phase, %{})

    Map.put(phases, current_phase, %{
      state: :active,
      outcome: status,
      cost: Map.get(existing, :cost),
      model: Map.get(existing, :model)
    })
  end

  defp mark_diverted(phases, _status, _current_phase), do: phases

  defp spend_for(phase_attempts, cost_entries) do
    attempt_ids = MapSet.new(phase_attempts, &Map.get(&1, :attempt_id))

    cost_entries
    |> Enum.filter(&MapSet.member?(attempt_ids, Map.get(&1, :id)))
    |> Enum.reduce(0.0, &(Map.get(&1, :amount_usd) + &2))
  end

  defp checkpoint_phase(nil), do: nil
  defp checkpoint_phase(checkpoint), do: Map.get(checkpoint, :last_completed_phase)

  # Attempt fixed at 1: not part of the durable record (meaningless at rest
  # between sessions), so no "(attempt N)" suffix on a resumed/dead run.
  defp checkpoint_chunk(%{implement_chunk: %{} = chunk}) do
    %{
      ordinal: Map.get(chunk, :ordinal),
      total: Map.get(chunk, :total),
      title: Map.get(chunk, :title),
      attempt: 1,
      scope: Map.get(chunk, :scope),
      sessions_used: Map.get(chunk, :sessions_used),
      ceiling: Map.get(chunk, :ceiling),
      remaining: nil,
      outcome: nil
    }
  end

  defp checkpoint_chunk(_checkpoint), do: nil

  # ---- 2-3. layer/2 + precedence table --------------------------------------

  @doc """
  Layers a live slice (a Coordinator/projection row, or `nil`) over a
  recorded slice (`from_record/3`'s output, or `nil`), per the seed/reconcile
  column of contracts/console-hydration.md §3. At least one argument is
  expected non-`nil`; either may be `nil` without raising. `windows` is the
  normalized union of both sides' windows; `elapsed_ms` is derived from it
  (contracts/execution-time.md §5.2) — the Coordinator's own `elapsed_ms`
  never reaches this function (`ConsoleReadModel.merge_per_feature/2` drops
  it first, FR-009).
  """
  @spec layer(recorded_slice() | nil, map() | nil, DateTime.t()) :: row()
  def layer(recorded, live, now) do
    recorded = recorded || %{}
    live = live || %{}

    live_phases = Map.get(live, :phases) || %{}
    record_phases = Map.get(recorded, :phases) || %{}
    merged_phases = trim_after_active(Map.merge(record_phases, live_phases), live_phases)

    current_phase =
      active_phase_in(live_phases) || Map.get(live, :current_phase) ||
        Map.get(recorded, :current_phase)

    windows =
      ExecutionTime.normalize(
        (Map.get(recorded, :windows) || []) ++ (Map.get(live, :windows) || [])
      )

    %{
      status: Map.get(live, :status) || Map.get(recorded, :status),
      slug: not_nil_or(Map.get(live, :slug), Map.get(recorded, :slug)),
      group: not_nil_or(Map.get(live, :group), Map.get(recorded, :group)),
      spec_number: not_nil_or(Map.get(live, :spec_number), Map.get(recorded, :spec_number)),
      current_phase: current_phase,
      phases: merged_phases,
      spend: max(Map.get(recorded, :spend) || 0.0, Map.get(live, :spend) || 0.0),
      windows: windows,
      elapsed_ms: ExecutionTime.elapsed_ms(windows, now),
      pr_url: not_nil_or(Map.get(live, :pr_url), Map.get(recorded, :pr_url)),
      chunk: not_nil_or(Map.get(live, :chunk), Map.get(recorded, :chunk)),
      remediation: Map.get(live, :remediation)
    }
    |> Map.merge(Map.take(recorded, @bugfix_keys))
    |> Map.merge(Map.take(live, @bugfix_keys))
    |> put_outcomes(
      union_outcomes(Map.get(recorded, :bugfix_outcomes), Map.get(live, :bugfix_outcomes))
    )
  end

  # ---- 4. apply_update/2 -----------------------------------------------------

  @doc """
  Applies a `:feature_updated` live slice to an already-hydrated row, per the
  update column of contracts/console-hydration.md §3-4. `update == nil`
  returns `row` unchanged; a `nil` row (a feature id not seen yet) starts
  from the documented default shape. `windows` is the normalized union of
  the row's and update's windows; `elapsed_ms` never drops below the row's
  own value (`max_nil/2`, contracts/execution-time.md §5.3, FR-011).
  """
  @spec apply_update(row() | nil, map() | nil, DateTime.t()) :: row()
  def apply_update(row, nil, _now), do: row

  def apply_update(nil, update, now), do: apply_update(@default_row, update, now)

  def apply_update(row, update, now) do
    update_phases = Map.get(update, :phases) || %{}
    row_phases = Map.get(row, :phases) || %{}
    merged_phases = trim_after_active(Map.merge(row_phases, update_phases), update_phases)

    windows =
      ExecutionTime.normalize((Map.get(row, :windows) || []) ++ (Map.get(update, :windows) || []))

    elapsed_ms = max_nil(Map.get(row, :elapsed_ms), ExecutionTime.elapsed_ms(windows, now))

    Map.merge(row, %{
      status: Map.get(update, :status, Map.get(row, :status)),
      phases: merged_phases,
      current_phase: pick_present(update, :current_phase, row),
      spend: max(Map.get(row, :spend) || 0.0, Map.get(update, :spend) || 0.0),
      windows: windows,
      elapsed_ms: elapsed_ms,
      pr_url: not_nil_or(Map.get(update, :pr_url), Map.get(row, :pr_url)),
      chunk: pick_present(update, :chunk, row),
      remediation: pick_present(update, :remediation, row)
    })
    |> Map.merge(Map.take(update, @bugfix_keys))
    |> put_outcomes(
      union_outcomes(Map.get(row, :bugfix_outcomes), Map.get(update, :bugfix_outcomes))
    )
  end

  # 072: recorded and live outcome lists describe the same attempts; neither may drop the other's.
  defp put_outcomes(row, []), do: row
  defp put_outcomes(row, outcomes), do: Map.put(row, :bugfix_outcomes, outcomes)

  @doc """
  The union of two outcome lists (`nil` reads as none), one entry per `{attempt, refix}` — the
  later list wins a collision — in attempt order (072).
  """
  @spec union_outcomes([map()] | nil, [map()] | nil) :: [map()]
  def union_outcomes(first, second) do
    (List.wrap(first) ++ List.wrap(second))
    |> Enum.reduce(%{}, fn o, acc -> Map.put(acc, {o.attempt, o.refix}, o) end)
    |> Enum.sort_by(fn {key, _outcome} -> key end)
    |> Enum.map(fn {_key, outcome} -> outcome end)
  end

  # ---- shared helpers ---------------------------------------------------

  defp pick_present(map, key, fallback_map) do
    if Map.has_key?(map, key), do: Map.get(map, key), else: Map.get(fallback_map, key)
  end

  defp not_nil_or(nil, fallback), do: fallback
  defp not_nil_or(value, _fallback), do: value

  defp max_nil(nil, x), do: x
  defp max_nil(x, nil), do: x
  defp max_nil(a, b), do: max(a, b)

  defp trim_after_active(phases, source_phases) do
    case active_phase_in(source_phases) do
      nil -> phases
      active -> Map.drop(phases, later_phases(active))
    end
  end

  defp active_phase_in(phases) do
    Enum.find_value(phases, fn {phase, cell} -> if cell[:state] == :active, do: phase end)
  end

  defp later_phases(phase) do
    ordered = Pipeline.phases(Pipeline.workflow_of(phase))

    case Enum.find_index(ordered, &(&1 == phase)) do
      nil -> []
      idx -> Enum.drop(ordered, idx + 1)
    end
  end
end
