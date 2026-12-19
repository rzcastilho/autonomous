defmodule Autonomous.DeadlineOutcomeTest do
  use ExUnit.Case, async: true

  alias Autonomous.{DeadlineOutcome, TaskPhaseRef}

  defp running(command, ms), do: %{name: "Bash", command: command, running_ms: ms}

  describe "minutes/1" do
    test "under a minute" do
      assert DeadlineOutcome.minutes(0) == "<1 min"
      assert DeadlineOutcome.minutes(59_999) == "<1 min"
    end

    test "an exact minute and whole minutes below the next" do
      assert DeadlineOutcome.minutes(60_000) == "1 min"
      assert DeadlineOutcome.minutes(119_999) == "1 min"
      assert DeadlineOutcome.minutes(3_000_000) == "50 min"
    end
  end

  describe "shorten/1" do
    test "a short single line is unchanged" do
      assert DeadlineOutcome.shorten("npx playwright test") == "npx playwright test"
    end

    test "a multi-line command keeps its first line and an ellipsis" do
      assert DeadlineOutcome.shorten("cd app\nnpm test") == "cd app…"
    end

    test "a command over 120 characters is cut with an ellipsis" do
      long = String.duplicate("a", 130)
      assert DeadlineOutcome.shorten(long) == String.duplicate("a", 120) <> "…"
    end

    test "exactly 120 characters is not cut" do
      exact = String.duplicate("b", 120)
      assert DeadlineOutcome.shorten(exact) == exact
    end
  end

  describe "describe/1" do
    test "a phase with a running command (the r000020 shape)" do
      cmd = "npx playwright test --project=chromium && npx playwright test --project=firefox"
      d = %{deadline_ms: 3_000_000, running: running(cmd, 2_400_000)}

      assert DeadlineOutcome.describe({:deadline_exceeded, :test, d}) ==
               "test deadline exceeded after 50 min " <>
                 "(last command still running for 40 min: #{cmd})"
    end

    test "running: nil gives no parenthetical" do
      d = %{deadline_ms: 1_800_000, running: nil}

      assert DeadlineOutcome.describe({:deadline_exceeded, :plan, d}) ==
               "plan deadline exceeded after 30 min"
    end

    test "under a minute reads <1 min" do
      d = %{deadline_ms: 1_000, running: running("sleep 5", 900)}

      assert DeadlineOutcome.describe({:deadline_exceeded, :test, d}) ==
               "test deadline exceeded after <1 min " <>
                 "(last command still running for <1 min: sleep 5)"
    end

    test "a chunk names the task-phase and the no-progress streak" do
      ref = %TaskPhaseRef{number: "3", ordinal: 3, title: "Foundational"}
      d = %{deadline_ms: 3_000_000, running: running("mix test", 120_000), no_progress: 2}

      assert DeadlineOutcome.describe({:deadline_exceeded, ref, d}) ==
               ~s(task-phase 3 "Foundational" deadline exceeded after 50 min ) <>
                 "(last command still running for 2 min: mix test); " <>
                 "no progress in 2 consecutive sessions"
    end

    test "a remediation names its attempt" do
      d = %{deadline_ms: 600_000, running: nil}

      assert DeadlineOutcome.describe({:deadline_exceeded, {:remediation, 2}, d}) ==
               "remediation attempt 2 deadline exceeded after 10 min"
    end

    test "a multi-line command shows its first line only" do
      d = %{deadline_ms: 600_000, running: running("cd x\nmake all", 60_000)}

      assert DeadlineOutcome.describe({:deadline_exceeded, :fix, d}) =~
               "(last command still running for 1 min: cd x…)"
    end

    test "any other term is nil" do
      assert DeadlineOutcome.describe({:implement, :error}) == nil
      assert DeadlineOutcome.describe(:deadline_exceeded) == nil
      assert DeadlineOutcome.describe({:stuck_task_phase, :x, 2}) == nil
      assert DeadlineOutcome.describe(nil) == nil
    end
  end
end
