defmodule Autonomous.DeadlineOutcome do
  @moduledoc """
  The one human-facing renderer of the deadline end reason (feature 071,
  `contracts/deadline-reason.md` §3). Pure; `nil` for any other term, so every surface can
  chain it as it does `BugfixOutcome` and `PublishOutcome`.

  The reason is `{:deadline_exceeded, where, d}` with
  `d :: %{deadline_ms: pos_integer(), running: RunningCalls.running() | nil,
  optional(:no_progress) => pos_integer()}`. `where` is a phase atom, a chunk's
  `TaskPhaseRef`, or `{:remediation, attempt}`, rendered as `session_died` is.
  """

  alias Autonomous.TaskPhaseRef

  @max_command 120

  @doc "The plain-words rendering of a deadline reason, or `nil` when `reason` is not one."
  @spec describe(term()) :: String.t() | nil
  def describe({:deadline_exceeded, where, %{deadline_ms: ms} = d}) when is_integer(ms) do
    "#{where(where)} #{phrase(ms, Map.get(d, :running))}" <> no_progress(Map.get(d, :no_progress))
  end

  def describe(_other), do: nil

  @doc "`deadline exceeded after N min`, with the running command when one is known."
  @spec phrase(non_neg_integer(), map() | nil) :: String.t()
  def phrase(deadline_ms, nil), do: "deadline exceeded after #{minutes(deadline_ms)}"

  def phrase(deadline_ms, %{command: command, running_ms: running_ms}) do
    "deadline exceeded after #{minutes(deadline_ms)} " <>
      "(last command still running for #{minutes(running_ms)}: #{shorten(command)})"
  end

  def phrase(deadline_ms, _other), do: phrase(deadline_ms, nil)

  @doc "Whole minutes; `<1 min` under a minute."
  @spec minutes(number()) :: String.t()
  def minutes(ms) when ms < 60_000, do: "<1 min"
  def minutes(ms), do: "#{div(trunc(ms), 60_000)} min"

  @doc "First line of `command`, at most 120 characters; `…` is appended when anything was cut."
  @spec shorten(String.t()) :: String.t()
  def shorten(command) when is_binary(command) do
    {line, more?} =
      case String.split(command, ~r/\R/, parts: 2) do
        [line] -> {line, false}
        [line, _rest] -> {line, true}
      end

    cond do
      String.length(line) > @max_command -> String.slice(line, 0, @max_command) <> "…"
      more? -> line <> "…"
      true -> line
    end
  end

  defp no_progress(nil), do: ""

  defp no_progress(limit),
    do: "; no progress in #{limit} consecutive sessions"

  defp where({:remediation, n}), do: "remediation attempt #{n}"

  defp where(%TaskPhaseRef{} = ref),
    do: ~s(task-phase #{ref.number || ref.ordinal} "#{ref.title}")

  defp where(where), do: to_string(where)
end
