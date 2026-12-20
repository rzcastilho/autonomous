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
    "no fix held after #{attempts} #{plural}; last: #{cause_text(cause)}"
  end

  # 072: a decoration on `done` (FR-019); the checks themselves are on the annotation.
  def describe({:done, :verify_after_merge}), do: "done — verify after merge"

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

  @doc """
  The one wording of why an attempt ended (feature 072, FR-002): the console, the status report, the
  log and the pull request all render a cause through this function. A cause recorded by 070
  (the 3-tuple) renders byte-identically.
  """
  @spec cause_text(Autonomous.Bugfix.cause()) :: String.t()
  def cause_text({:rejected, reasons}), do: join("review rejected the assessment", reasons)
  def cause_text({:reassess, deviations}), do: join("fix asked for a new assessment", deviations)

  def cause_text({:test, result, unconfirmed}) do
    case unconfirmed do
      [] -> "test result #{result}"
      names -> "test result #{result} (unconfirmed: #{Enum.join(names, ", ")})"
    end
  end

  def cause_text({:test, result, unconfirmed, notes}) when is_list(notes) do
    Enum.join([cause_text({:test, result, unconfirmed}) | note_texts(notes)], "; ")
  end

  def cause_text({:test_only, checks}),
    do: "test failure confined to the fix's own tests: #{Enum.join(checks, ", ")}"

  @doc """
  One recorded attempt outcome as a line (feature 072, FR-002/FR-004): `:detail` for the console
  and the log, `:report` for the status report's `bugfix:` line, `:pr` for the pull-request
  list. The cause is always `cause_text/1`.
  """
  @spec outcome_text(map(), :detail | :report | :pr) :: String.t()
  def outcome_text(%{refix: 0, attempt: n, route: route, cause: cause}, :detail),
    do: "attempt #{n} ended (#{route}): #{cause_text(cause)}"

  def outcome_text(%{refix: 0, attempt: n, cause: cause}, style) when style in [:report, :pr],
    do: "attempt #{n} ended: #{cause_text(cause)}"

  def outcome_text(%{refix: k, attempt: n, cause: cause}, style) when style in [:detail, :pr],
    do: "attempt #{n} re-fix #{k}: #{cause_text(cause)}"

  def outcome_text(%{refix: k, cause: cause}, :report),
    do: "re-fix #{k}: #{cause_text(cause)}"

  @doc """
  The checks a bug fix was accepted with under verify-after-merge, one line (feature 072,
  FR-019): `CI leg duration (ci); Migration (environment postgres)`. Each check is a map with
  `check`, `category` and an optional `subject`.
  """
  @spec verify_after_merge_text([map()]) :: String.t()
  def verify_after_merge_text(checks) do
    Enum.map_join(checks, "; ", fn %{check: check, category: category} = deferred ->
      case Map.get(deferred, :subject) do
        subject when subject in [nil, ""] -> "#{check} (#{category})"
        subject -> "#{check} (#{category} #{subject})"
      end
    end)
  end

  # Notes follow the data-model.md order: ownership, refused deferrals, the spent bound.
  defp note_texts(notes) do
    List.flatten([
      case Keyword.get(notes, :not_owned) do
        [_ | _] = paths -> ["fix-test not in this attempt's changes: #{Enum.join(paths, ", ")}"]
        _ -> []
      end,
      for {check, why} <- Keyword.get(notes, :refused, []) do
        "deferral refused: #{check} (#{refusal_text(why)})"
      end,
      if(Keyword.get(notes, :refix_spent), do: ["re-fix bound spent"], else: [])
    ])
  end

  defp refusal_text(:unknown_category), do: "unknown category"
  defp refusal_text(:no_subject), do: "no subject named"
  defp refusal_text(:malformed), do: "malformed marker"
  defp refusal_text({:declared_capability, cap}), do: "declared capability #{cap}"
  defp refusal_text({:project_dependency, file}), do: "project dependency in #{file}"

  defp refusal_text(:reproduction_or_regression),
    do: "reproduction and regression are never deferred"

  defp refusal_text(other), do: inspect(other)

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
