defmodule Autonomous.BugfixRouteTest do
  @moduledoc """
  Feature 072 (T026, T045): the pure reading of a test report for rows 10a/10b — `test_only?/2`
  (contract conditions 1-4), `deferrable?/2`, `failing_checks/2` and `owned/2`.
  """
  use ExUnit.Case, async: true

  alias Autonomous.{BugfixRoute, BugReport}

  @fixtures Path.expand("../fixtures/bug_reports", __DIR__)

  defp bug(name) do
    {:ok, bug} = @fixtures |> Path.join(name <> ".md") |> File.read!() |> BugReport.parse_test()
    bug
  end

  defp accepted(check), do: %{check: check, accepted?: true, category: :ci, subject: nil}
  defp refused(check), do: %{check: check, accepted?: false, refusal: :unknown_category}

  describe "test_only?/2" do
    test "the r000020 report: only the fix's own new test fails, reproduction and regression pass" do
      assert BugfixRoute.test_only?(bug("test_only_new_test"), [])
    end

    test "an absent or yes Reassess field is not a re-fix (condition 4)" do
      refute BugfixRoute.test_only?(bug("test_only_no_reassess_field"), [])
      refute BugfixRoute.test_only?(bug("test_only_reassess_yes"), [])
    end

    test "a failed regression, or a missing regression row, is not test-only (condition 2)" do
      refute BugfixRoute.test_only?(bug("test_only_regression_failed"), [])
      refute BugfixRoute.test_only?(bug("test_only_missing_regression"), [])
    end

    test "an unmarked failing check disqualifies the report (condition 3)" do
      refute BugfixRoute.test_only?(bug("test_only_unmarked_extra"), [])
    end

    test "a verified, confirmed report is never test-only (condition 1)" do
      refute BugfixRoute.test_only?(bug("test_verified"), [])
    end

    test "an accepted deferral is set aside; a refused one is not" do
      report = bug("test_only_and_deferred")

      refute BugfixRoute.test_only?(report, [refused("CI leg duration under 10 min")])
      assert BugfixRoute.test_only?(report, [accepted("CI leg duration under 10 min")])
    end

    test "a report with no deferral list given treats the deferral row as failing and unmarked" do
      refute BugfixRoute.test_only?(bug("test_only_and_deferred"), [])
    end

    test "a non-report is not test-only" do
      refute BugfixRoute.test_only?(%{}, [])
    end
  end

  describe "failing_checks/2" do
    test "names the non-passing rows" do
      assert BugfixRoute.failing_checks(bug("test_only_new_test")) == ["New / updated tests"]
    end

    test "leaves out the rows an accepted deferral covers" do
      report = bug("test_only_and_deferred")

      assert BugfixRoute.failing_checks(report, [accepted("CI leg duration under 10 min")]) ==
               ["New / updated tests"]

      assert BugfixRoute.failing_checks(report, []) ==
               ["New / updated tests", "CI leg duration under 10 min"]
    end
  end

  describe "owned/2" do
    test "every named test file is in the attempt's changes" do
      assert {:ok, ["tests/test_retry.py"]} =
               BugfixRoute.owned(
                 bug("test_only_new_test"),
                 {:ok, ["tests/test_retry.py", "a.py"]}
               )
    end

    test "a named file the attempt did not change is not owned" do
      assert {:not_owned, ["tests/test_retry.py"]} =
               BugfixRoute.owned(bug("test_only_new_test"), {:ok, ["lib/login.ex"]})
    end

    test "a leading ./ is not a difference" do
      report =
        update_in(bug("test_only_new_test").checks, fn rows ->
          Enum.map(rows, &%{&1 | fix_tests: Enum.map(&1.fix_tests, fn p -> "./" <> p end)})
        end)

      assert {:ok, ["tests/test_retry.py"]} =
               BugfixRoute.owned(report, {:ok, ["tests/test_retry.py"]})
    end

    test "an unreadable change set proves nothing" do
      assert {:not_owned, ["tests/test_retry.py"]} =
               BugfixRoute.owned(bug("test_only_new_test"), {:error, :no_worktree})
    end
  end

  describe "deferrable?/2" do
    test "reproduction and regression pass and the only gap is an accepted deferral" do
      assert BugfixRoute.deferrable?(bug("test_deferred_ci"), [
               accepted("CI leg duration under 10 min")
             ])
    end

    test "a refused deferral leaves a gap" do
      refute BugfixRoute.deferrable?(bug("test_deferred_ci"), [
               refused("CI leg duration under 10 min")
             ])

      refute BugfixRoute.deferrable?(bug("test_deferred_ci"), [])
    end

    test "a deferral on reproduction never counts, whatever the guard said" do
      refute BugfixRoute.deferrable?(bug("test_deferred_reproduction"), [
               accepted("Reproduction (post-fix)")
             ])
    end

    test "a failing row with no deferral blocks it" do
      refute BugfixRoute.deferrable?(bug("test_only_and_deferred"), [
               accepted("CI leg duration under 10 min")
             ])
    end

    test "nothing deferred is nothing to accept" do
      refute BugfixRoute.deferrable?(bug("test_verified"), [])
    end
  end
end
