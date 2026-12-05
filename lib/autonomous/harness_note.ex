defmodule Autonomous.HarnessNote do
  @moduledoc """
  Which harness ran each phase of a feature, for the run report and the pull-request body
  (feature 066, FR-010, research R13). Pure.

  The note exists only when some attempt ran on a harness other than the built-in default:
  a run that never left `claude` renders `""` / `nil`, so its report and PR body stay
  byte-identical to feature 065 (FR-012). An attempt with no recorded harness (a row written
  before 066) ran on the default.

  `attempt` is any map with `:phase` and an optional `:harness`. Implement chunk attempts
  (`:implement_chunk`) fold into `:implement`.
  """

  alias Autonomous.HarnessCatalog

  @type attempt :: %{required(:phase) => atom(), optional(:harness) => String.t() | nil}

  @doc "True when any attempt ran on a harness other than the built-in default."
  @spec any_non_default?([attempt()]) :: boolean()
  def any_non_default?(attempts), do: Enum.any?(attempts, &(harness(&1) != default()))

  @doc """
  The harnesses each phase ran on, in order of first appearance: `[{phase, [name]}]`, names
  sorted and distinct (a phase that was retried on another route lists both).
  """
  @spec per_phase([attempt()]) :: [{atom(), [String.t()]}]
  def per_phase(attempts) do
    attempts
    |> Enum.map(&{phase(&1), harness(&1)})
    |> Enum.reduce({[], %{}}, fn {phase, name}, {order, seen} ->
      order = if Map.has_key?(seen, phase), do: order, else: [phase | order]
      {order, Map.update(seen, phase, [name], &Enum.uniq([name | &1]))}
    end)
    |> then(fn {order, seen} ->
      for phase <- Enum.reverse(order), do: {phase, seen |> Map.fetch!(phase) |> Enum.sort()}
    end)
  end

  @doc """
  One line for the run report: `001 specify=claude plan=claude implement=stub`, or `nil` when
  every attempt ran on the default harness.
  """
  @spec report_line(String.t(), [attempt()]) :: String.t() | nil
  def report_line(feature_id, attempts) do
    if any_non_default?(attempts) do
      parts = for {phase, names} <- per_phase(attempts), do: "#{phase}=#{Enum.join(names, "+")}"
      "#{feature_id} " <> Enum.join(parts, " ")
    end
  end

  @doc """
  The section appended to a pull-request body (ends with a newline pair at its start, none at
  its end), or `""` when every attempt ran on the default harness.
  """
  @spec pr_note([attempt()]) :: String.t()
  def pr_note(attempts) do
    if any_non_default?(attempts) do
      lines =
        for {phase, names} <- per_phase(attempts),
            do: "- #{phase}: " <> Enum.map_join(names, ", ", &label/1)

      "\n\n## Harnesses\n\n" <> Enum.join(lines, "\n")
    else
      ""
    end
  end

  # ---- helpers -----------------------------------------------------------------------

  defp default, do: HarnessCatalog.default_name()

  defp harness(attempt), do: Map.get(attempt, :harness) || default()

  defp phase(%{phase: :implement_chunk}), do: :implement
  defp phase(%{phase: phase}), do: phase

  # A harness this build no longer ships keeps its recorded name.
  defp label(name) do
    case HarnessCatalog.fetch(name) do
      {:ok, description} -> description.label
      _ -> name
    end
  end
end
