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

  Only a verified test report with confirmed evidence is ever `{:done, :done}` — and, when the run
  opted into verify-after-merge (feature 072), a report whose only gaps are accepted deferrals,
  `{:done, {:verify_after_merge, accepted}}`. Feature 072 also adds `{:refix, {:test_only, checks}}`:
  a failure confined to the fix's own tests runs `fix` again in the same attempt.
  """

  alias Autonomous.{BugfixRoute, Pipeline}

  @phases [:assess, :review, :fix, :test]

  @type cause ::
          {:rejected, String.t()}
          | {:reassess, String.t()}
          | {:test, :partial | :failed, [String.t()]}
          | {:test, :partial | :failed, [String.t()], keyword()}
          | {:test_only, [String.t()]}
  @type transition ::
          Pipeline.transition()
          | {:reassess, cause()}
          | {:refix, {:test_only, [String.t()]}}
          | {:done, {:verify_after_merge, [map()]}}

  @doc "How many attempts a bug fix gets unless the run says otherwise (FR-014)."
  @spec default_max_attempts() :: pos_integer()
  def default_max_attempts, do: 2

  @doc "Whether `value` is an attempt limit a run may set (data-model.md: 1 to 5)."
  @spec valid_max_attempts?(term()) :: boolean()
  def valid_max_attempts?(value), do: is_integer(value) and value in 1..5

  @doc "How many re-fixes one attempt gets unless the run says otherwise (072, FR-010)."
  @spec default_max_refixes() :: non_neg_integer()
  def default_max_refixes, do: 1

  @doc "Whether `value` is a re-fix bound a run may set (data-model.md: 0 to 3; 0 disables)."
  @spec valid_max_refixes?(term()) :: boolean()
  def valid_max_refixes?(value), do: is_integer(value) and value in 0..3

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

  # Row 10.
  defp gate(:test, %{bug: %{result: :verified, unconfirmed: []}}), do: {:done, :done}

  defp gate(:test, %{bug: bug} = signals), do: test_route(bug, signals)

  # Rows 10a, 10b and 11 (contracts/bugfix-transitions.md). An absent `bugfix_route` is a run with
  # both settings off, which is 070's table exactly.
  defp test_route(bug, signals) do
    route =
      Map.merge(
        %{refix_left: 0, max_refixes: 0, accept_deferred: false},
        Map.get(signals, :bugfix_route) || %{}
      )

    deferred = if route.accept_deferred, do: Map.get(signals, :deferred) || [], else: []
    owned = Map.get(signals, :owned)
    test_only? = BugfixRoute.test_only?(bug, deferred)

    cond do
      test_only? and route.refix_left > 0 and match?({:ok, _}, owned) ->
        {:refix, {:test_only, BugfixRoute.failing_checks(bug, deferred)}}

      route.accept_deferred and BugfixRoute.deferrable?(bug, deferred) ->
        {:done, {:verify_after_merge, accepted(deferred)}}

      true ->
        {:reassess, test_cause(bug, notes(route, deferred, test_only?, owned))}
    end
  end

  # What a verify-after-merge `done` carries: the checks it accepted, as the report named them.
  defp accepted(deferred) do
    for %{accepted?: true} = d <- deferred,
        do: Map.take(d, [:check, :category, :subject, :reason])
  end

  defp test_cause(%{result: result, unconfirmed: unconfirmed}, notes) do
    effective = if result == :verified, do: :partial, else: result

    case notes do
      [] -> {:test, effective, unconfirmed}
      notes -> {:test, effective, unconfirmed, notes}
    end
  end

  # Recorded and rendered; never change routing. A bound of 0 means the re-fix is off, so it
  # notes nothing about ownership or the bound (the 070 3-tuple stays byte-identical).
  defp notes(route, deferred, test_only?, owned) do
    refix_notes =
      case {test_only?, owned, route} do
        {true, {:not_owned, paths}, %{max_refixes: max}} when max > 0 ->
          [not_owned: paths]

        {true, {:ok, _}, %{max_refixes: max, refix_left: 0}} when max > 0 ->
          [refix_spent: true]

        _ ->
          []
      end

    refused =
      if route.accept_deferred do
        for %{accepted?: false, check: check} = d <- deferred,
            do: {check, Map.get(d, :refusal)}
      else
        []
      end

    refix_notes ++ if(refused == [], do: [], else: [refused: refused])
  end
end
