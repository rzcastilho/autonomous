defmodule Autonomous.Bugfix do
  @moduledoc """
  Pure transition table of the bugfix workflow (feature 070,
  contracts/bugfix-transitions.md):

      assess → review → fix → test → done

  `next/3` applies the session gates shared with the spec-driven loop
  (`Pipeline.session_gate/3`), then the bugfix gates over the parsed report
  (`signals.bug`, see `Autonomous.BugReport`). Besides the usual transitions it
  can answer `{:reassess, cause}`: start another attempt at assess, within the
  run's attempt limit — the runner's decision, not this table's.

  Only a verified test report with confirmed evidence is ever `{:done, :done}`.
  """

  alias Autonomous.Pipeline

  @phases [:assess, :review, :fix, :test]

  @type cause ::
          {:rejected, String.t()}
          | {:reassess, String.t()}
          | {:test, :partial | :failed, [String.t()]}
  @type transition :: Pipeline.transition() | {:reassess, cause()}

  @doc "How many attempts a bug fix gets unless the run says otherwise (FR-014)."
  @spec default_max_attempts() :: pos_integer()
  def default_max_attempts, do: 2

  @doc "Whether `value` is an attempt limit a run may set (data-model.md: 1 to 5)."
  @spec valid_max_attempts?(term()) :: boolean()
  def valid_max_attempts?(value), do: is_integer(value) and value in 1..5

  @doc "The transition after `phase`, given its outcome and signals."
  @spec next(Pipeline.phase(), Pipeline.outcome(), map()) :: transition()
  def next(phase, outcome, signals) when phase in @phases do
    Pipeline.session_gate(phase, outcome, signals) || gate(phase, signals)
  end

  # Assess and review read; a change outside the report directory means the
  # session did not do what it was asked, whatever it reported.
  defp gate(phase, %{out_of_scope: [_ | _] = paths}) when phase in [:assess, :review],
    do: {:failed, {:bugfix_scope, phase, paths}}

  defp gate(:assess, %{bug: %{verdict: :invalid, invalid_reason: why}}),
    do: {:escalated, {:bugfix_invalid, why}}

  defp gate(:assess, %{bug: %{open_questions: [_ | _] = questions}}),
    do: {:escalated, {:needs_human, {:bugfix_questions, questions}}}

  defp gate(:assess, %{bug: %{verdict: _}}), do: {:cont, :review}

  defp gate(:review, %{bug: %{decision: :reject, reasons: reasons}}),
    do: {:reassess, {:rejected, reasons}}

  defp gate(:review, %{bug: %{decision: :approve}}), do: {:cont, :fix}

  defp gate(:fix, %{bug: %{reassess?: true, deviations: deviations}}),
    do: {:reassess, {:reassess, deviations}}

  defp gate(:fix, %{bug: %{status: status}}) when status in [:partial, :not_applied],
    do: {:escalated, {:bugfix_fix_status, status}}

  defp gate(:fix, %{bug: %{status: :applied}}), do: {:cont, :test}

  defp gate(:test, %{bug: %{result: :verified, unconfirmed: []}}), do: {:done, :done}

  defp gate(:test, %{bug: %{result: result, unconfirmed: unconfirmed}}) do
    effective = if result == :verified, do: :partial, else: result
    {:reassess, {:test, effective, unconfirmed}}
  end
end
