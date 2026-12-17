defmodule Autonomous.PipelineParity do
  @moduledoc """
  The input space of the `Pipeline.next/3` parity sweep (feature 070): every
  phase, both outcomes and every subset of the gate signals. The expected
  transitions in `test/fixtures/pipeline_parity.etf` were captured from the
  table as it was before `session_gate/3` was extracted.
  """

  @signals [
    needs_human?: true,
    critical?: true,
    high?: true,
    gate_threshold: :critical,
    exhausted?: true,
    exhaustion_policy: :proceed,
    not_ready?: true,
    missing_artifact: "plan.md",
    outstanding_work?: true,
    backgrounded: ["npm test"],
    branch_drift: %{expected: "feature/001-a", actual: "main"},
    session_died: %{kind: :ended_early, excerpt: "boom"},
    missing_dependencies: ["libfoo"]
  ]

  @phases [:specify, :clarify, :plan, :tasks, :analyze, :implement, :converge]

  @fixture "test/fixtures/pipeline_parity.etf"

  def fixture_path, do: @fixture

  def inputs do
    signal_sets =
      Enum.reduce(@signals, [%{}], fn {key, value}, sets ->
        sets ++ Enum.map(sets, &Map.put(&1, key, value))
      end)

    for phase <- @phases, outcome <- [:ok, :error], signals <- signal_sets do
      {phase, outcome, signals}
    end
  end

  @doc "Each input with the transition captured for it."
  def expected do
    Enum.zip(inputs(), :erlang.binary_to_term(File.read!(@fixture)))
  end
end
