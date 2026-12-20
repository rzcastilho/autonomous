defmodule Autonomous.BugfixNote do
  @moduledoc """
  What a bug fix adds to its pull request and to the run report (feature 070,
  contracts/operator-interface.md). Pure.
  """

  alias Autonomous.{BugDir, BugfixOutcome, Feature}

  @type context :: %{
          required(:feature) => Feature.t(),
          required(:attempt) => pos_integer(),
          required(:limit) => pos_integer(),
          required(:severity) => atom() | nil,
          optional(:outcomes) => [map()],
          optional(:verify_after_merge) => map() | nil
        }

  @reports [Assessment: :assessment, Review: :review, Fix: :fix, Test: :test]

  @doc """
  The `## Bug fix` section (starting with a newline pair), or `""` for a spec-driven feature.
  """
  @spec pr_note(context() | nil) :: String.t()
  def pr_note(%{feature: %Feature{workflow: :bugfix} = feature} = context) do
    reports =
      Enum.map_join(@reports, "\n", fn {name, kind} ->
        "- #{name}: `#{BugDir.file(feature, context.attempt, kind)}`"
      end)

    "\n\n## Bug fix\n\nSeverity: #{context.severity || "unknown"} · " <>
      "attempts used: #{context.attempt} of #{context.limit}\n\n" <>
      reports <>
      earlier_attempts(Map.get(context, :outcomes)) <>
      verify_after_merge(Map.get(context, :verify_after_merge))
  end

  def pr_note(_context), do: ""

  # 072: why each earlier attempt (and re-fix) ended; nothing before one has.
  defp earlier_attempts(outcomes) when outcomes in [nil, []], do: ""

  defp earlier_attempts(outcomes) do
    "\n\nEarlier attempts:\n" <>
      Enum.map_join(outcomes, "\n", &("- " <> BugfixOutcome.outcome_text(&1, :pr)))
  end

  # 072 (FR-019): the checks the run accepted as post-merge, as a checklist for the reviewer.
  defp verify_after_merge(%{checks: [_ | _] = checks}) do
    "\n\n### Verify after merge\n\n" <>
      "These checks could not run before merge. Confirm each, then tick it:\n\n" <>
      Enum.map_join(checks, "\n", &checklist_item/1)
  end

  defp verify_after_merge(_none), do: ""

  defp checklist_item(%{check: check, category: category, reason: reason} = deferred) do
    kind =
      case Map.get(deferred, :subject) do
        subject when subject in [nil, ""] -> category_label(category)
        subject -> "#{category_label(category)} #{subject}"
      end

    "- [ ] #{check} — `#{kind}`: #{reason}"
  end

  defp category_label(category), do: category |> to_string() |> String.replace("_", "-")

  @doc """
  `014 attempts=2` for a bug fix's recorded attempts, `nil` when none is one. With `outcomes`
  (072) each follows after ` · `, in order: `014 attempts=2 · attempt 1 ended: …`; a
  verify-after-merge annotation ends the line: ` · done, verify after merge: <checks>`.
  """
  @spec report_line(String.t(), [map()], [map()] | nil, map() | nil) :: String.t() | nil
  def report_line(feature_id, attempts, outcomes \\ [], verify \\ nil) do
    case for(%{bugfix_attempt: n} <- attempts, is_integer(n), do: n) do
      [] ->
        nil

      numbers ->
        outcomes
        |> Kernel.||([])
        |> Enum.reduce(
          "#{feature_id} attempts=#{Enum.max(numbers)}",
          &(&2 <> " · " <> BugfixOutcome.outcome_text(&1, :report))
        )
        |> verify_suffix(verify)
    end
  end

  defp verify_suffix(line, %{checks: [_ | _] = checks}),
    do: line <> " · done, verify after merge: " <> BugfixOutcome.verify_after_merge_text(checks)

  defp verify_suffix(line, _none), do: line
end
