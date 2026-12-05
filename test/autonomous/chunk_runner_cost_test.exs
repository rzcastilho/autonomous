defmodule Autonomous.ChunkRunnerCostTest do
  @moduledoc """
  Feature 065, US6: the implement roll-up records the weakest cost kind among the chunk
  sessions of the step (`:estimate` < `:tokens` < `:actual`), so a roll-up with an estimated
  chunk never reads as reported (`data-model.md` "Cost kind").
  """
  use ExUnit.Case, async: true

  alias Autonomous.{ChunkRunner, Cost, PhaseResult}

  defp entry(kind), do: %{phase: :implement, outcome: :ok, cost: 0.1, cost_kind: kind}

  test "all reported chunks roll up as :actual" do
    history = [entry(:actual), entry(:actual), entry(:actual)]
    assert ChunkRunner.weakest_step_kind(history, 0) == :actual
  end

  test "one from-tokens chunk makes the roll-up :tokens" do
    history = [entry(:actual), entry(:tokens), entry(:actual)]
    assert ChunkRunner.weakest_step_kind(history, 0) == :tokens
  end

  test "one estimated chunk makes the roll-up :estimate" do
    history = [entry(:actual), entry(:tokens), entry(:estimate)]
    assert ChunkRunner.weakest_step_kind(history, 0) == :estimate
  end

  test "only entries this step added count (history is newest-first)" do
    # an earlier, estimated phase sits at the tail; the step added the first two
    history = [entry(:actual), entry(:actual), entry(:estimate)]
    assert ChunkRunner.weakest_step_kind(history, 1) == :actual
  end

  test "no entry added, or none carrying a kind, gives nil" do
    assert ChunkRunner.weakest_step_kind([], 0) == nil
    assert ChunkRunner.weakest_step_kind([entry(:actual)], 1) == nil
    assert ChunkRunner.weakest_step_kind([%{phase: :implement, cost: 0.1}], 0) == nil
  end

  test "a pre-065 history entry without cost_kind is ignored, not read as estimated" do
    history = [entry(:actual), %{phase: :implement, cost: 0.1}]
    assert ChunkRunner.weakest_step_kind(history, 0) == :actual
  end

  test "the roll-up kind is what Cost.for_phase/2 records for the step" do
    kind = ChunkRunner.weakest_step_kind([entry(:actual), entry(:estimate)], 0)
    rollup = %PhaseResult{cost_usd: 0.2, cost_kind: kind}

    assert Cost.for_phase(:implement, rollup) == {0.2, :estimate}
  end
end
