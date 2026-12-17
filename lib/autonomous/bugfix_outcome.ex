defmodule Autonomous.BugfixOutcome do
  @moduledoc """
  The one human-facing renderer of the bugfix reason terms (feature 070, data-model.md
  "Reason terms"). Pure; `nil` for any other term, so `Report.format_reason/1` can chain it.
  """

  alias Autonomous.HarnessCatalog

  @doc "The plain-words rendering of a bugfix reason, or `nil` when `reason` is not one."
  @spec describe(term()) :: String.t() | nil
  def describe({:bugfix_invalid, why}), do: join("bug report assessed invalid", why)

  def describe({:needs_human, {:bugfix_questions, questions}}),
    do: join("needs human — open questions in the assessment", Enum.join(questions, "; "))

  def describe({:bugfix_fix_status, :partial}), do: "fix reported partial"
  def describe({:bugfix_fix_status, :not_applied}), do: "fix reported not applied"

  def describe({:bugfix_exhausted, attempts, cause}) do
    plural = if attempts == 1, do: "attempt", else: "attempts"
    "no fix held after #{attempts} #{plural}; last: #{cause(cause)}"
  end

  def describe({:bugfix_revert_failed, detail}),
    do: "could not revert the failed attempt: #{detail}"

  def describe({:bugfix_scope, phase, paths}),
    do: "#{phase} changed files outside the bug report: #{Enum.join(paths, ", ")}"

  def describe({:bugfix_skills_missing, harness, dir, names}) do
    "harness #{label(harness)}: #{dir} lacks #{Enum.join(names, ", ")}; " <>
      "install with: specify extension add bug"
  end

  def describe({:invalid_workflow, value}),
    do: "unknown workflow #{inspect(value)} (expected sdd or bugfix)"

  def describe(_other), do: nil

  defp cause({:rejected, reasons}), do: join("review rejected the assessment", reasons)
  defp cause({:reassess, deviations}), do: join("fix asked for a new assessment", deviations)

  defp cause({:test, result, unconfirmed}) do
    case unconfirmed do
      [] -> "test result #{result}"
      names -> "test result #{result} (unconfirmed: #{Enum.join(names, ", ")})"
    end
  end

  # Report sections are multi-line; a reason is one line.
  defp join(head, detail) when detail in [nil, ""], do: head
  defp join(head, detail), do: head <> ": " <> String.replace(detail, ~r/\s*\n\s*/, " ")

  # A harness this build no longer ships keeps its recorded name.
  defp label(name) do
    case HarnessCatalog.fetch(name) do
      {:ok, description} -> description.label
      _ -> name
    end
  end
end
