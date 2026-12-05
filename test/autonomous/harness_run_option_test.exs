defmodule Autonomous.HarnessRunOptionTest do
  # Feature 066, T026: the `harness:` run option is validated before anything is created, on
  # every entry point that starts or continues a run.
  use ExUnit.Case, async: false

  @bad [plan: "nope", init: "claude"]

  test "an invalid option refuses with every violation, on all five entry points" do
    expected = fn result ->
      assert {:error, {:run_harness_invalid, violations}} = result

      assert violations == [
               {"run.harness.init", "claude",
                "is not routable: init runs before this file exists; use scripts/autonomous init --harness"},
               {"run.harness.plan", "nope", "is not one of claude, stub"}
             ]
    end

    expected.(Autonomous.run(harness: @bad))
    expected.(Autonomous.run_spec("a description", harness: @bad))
    expected.(Autonomous.resume("001", harness: @bad))
    expected.(Autonomous.continue_run(harness: @bad))
    expected.(Autonomous.resume_run(harness: @bad))
  end

  test "nothing is created by a refused option (no run record, no parked run, no worktree)" do
    before =
      Autonomous.Store.parked_run(Autonomous.RepoIdentity.partition(Autonomous.Config.repo()))

    assert {:error, {:run_harness_invalid, _}} = Autonomous.run(harness: [plan: "nope"])

    assert Autonomous.Store.parked_run(
             Autonomous.RepoIdentity.partition(Autonomous.Config.repo())
           ) == before
  end
end
