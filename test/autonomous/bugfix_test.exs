defmodule Autonomous.BugfixTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Bugfix, Pipeline}

  @valid %{verdict: :valid, severity: :high, open_questions: [], invalid_reason: nil}
  @approve %{decision: :approve, reasons: "fine"}
  @applied %{status: :applied, reassess?: false, deviations: ""}
  @verified %{result: :verified, checks: [], unconfirmed: []}

  defp bug(report, extra \\ %{}), do: Map.merge(%{bug: report}, extra)

  describe "row 0 — the shared session gates" do
    test "every terminal of Pipeline.session_gate/3 is returned unchanged" do
      cases = [
        {:ok, %{missing_dependencies: ["libfoo"]}},
        {:error, %{branch_drift: %{expected: "a", actual: "b"}}},
        {:error, %{session_died: %{kind: :ended_early, excerpt: "x"}}},
        {:error, %{deadline: %{deadline_ms: 1_000, running: nil}}},
        {:error, %{backgrounded: ["npm test"], outstanding_work?: true}},
        {:error, %{outstanding_work?: true}},
        {:error, %{}},
        {:ok, %{missing_artifact: "fix.md (unfilled template)", unfilled_artifact?: true}}
      ]

      for phase <- Pipeline.phases(:bugfix), {outcome, signals} <- cases do
        expected = Pipeline.session_gate(phase, outcome, signals)
        assert expected != nil
        assert Bugfix.next(phase, outcome, signals) == expected
      end
    end
  end

  test "row 1 — assess and review must not change source" do
    for {phase, report} <- [assess: @valid, review: @approve] do
      signals = bug(report, %{out_of_scope: ["lib/a.ex"]})

      assert Bugfix.next(phase, :ok, signals) ==
               {:failed, {:bugfix_scope, phase, ["lib/a.ex"]}}
    end

    assert Bugfix.next(:assess, :ok, bug(@valid, %{out_of_scope: []})) == {:cont, :review}
    assert Bugfix.next(:fix, :ok, bug(@applied, %{out_of_scope: ["lib/a.ex"]})) == {:cont, :test}
  end

  test "row 1 wins over every assess and review verdict" do
    signals = bug(%{@valid | verdict: :invalid}, %{out_of_scope: ["a"]})
    assert {:failed, {:bugfix_scope, :assess, ["a"]}} = Bugfix.next(:assess, :ok, signals)
  end

  test "row 2 — an invalid assessment escalates" do
    report = %{@valid | verdict: :invalid, invalid_reason: "documented", open_questions: ["q"]}

    assert Bugfix.next(:assess, :ok, bug(report)) ==
             {:escalated, {:bugfix_invalid, "documented"}}
  end

  test "row 3 — open questions need a human" do
    report = %{@valid | open_questions: ["which provider?"]}

    assert Bugfix.next(:assess, :ok, bug(report)) ==
             {:escalated, {:needs_human, {:bugfix_questions, ["which provider?"]}}}
  end

  test "row 4 — otherwise assess goes to review, also when reproduction is still needed" do
    for verdict <- [:valid, :needs_reproduction] do
      assert Bugfix.next(:assess, :ok, bug(%{@valid | verdict: verdict})) == {:cont, :review}
    end
  end

  test "row 5 — a rejected review starts another attempt" do
    report = %{decision: :reject, reasons: "not in the cited code"}

    assert Bugfix.next(:review, :ok, bug(report)) ==
             {:reassess, {:rejected, "not in the cited code"}}
  end

  test "row 6 — an approved review goes to fix" do
    assert Bugfix.next(:review, :ok, bug(@approve)) == {:cont, :fix}
  end

  test "row 7 — a fix recommending reassessment starts another attempt, whatever its status" do
    for status <- [:applied, :partial, :not_applied] do
      report = %{status: status, reassess?: true, deviations: "re-run assess"}

      assert Bugfix.next(:fix, :ok, bug(report)) ==
               {:reassess, {:reassess, "re-run assess"}}
    end
  end

  test "row 8 — a partial or unapplied fix escalates" do
    for status <- [:partial, :not_applied] do
      assert Bugfix.next(:fix, :ok, bug(%{@applied | status: status})) ==
               {:escalated, {:bugfix_fix_status, status}}
    end
  end

  test "row 9 — an applied fix goes to test" do
    assert Bugfix.next(:fix, :ok, bug(@applied)) == {:cont, :test}
  end

  test "row 10 — verified and confirmed is done" do
    assert Bugfix.next(:test, :ok, bug(@verified)) == {:done, :done}
  end

  test "row 11 — anything else starts another attempt" do
    for result <- [:partial, :failed] do
      report = %{@verified | result: result, unconfirmed: ["Regression suite"]}

      assert Bugfix.next(:test, :ok, bug(report)) ==
               {:reassess, {:test, result, ["Regression suite"]}}
    end

    report = %{@verified | unconfirmed: ["Regression suite"]}

    assert Bugfix.next(:test, :ok, bug(report)) ==
             {:reassess, {:test, :partial, ["Regression suite"]}}
  end

  test "invariant: only a verified, confirmed test report is ever done" do
    reports =
      for verdict <- [:valid, :needs_reproduction, :invalid], questions <- [[], ["q"]] do
        {:assess, %{@valid | verdict: verdict, open_questions: questions}}
      end ++
        for(d <- [:approve, :reject], do: {:review, %{@approve | decision: d}}) ++
        for status <- [:applied, :partial, :not_applied], reassess? <- [true, false] do
          {:fix, %{@applied | status: status, reassess?: reassess?}}
        end ++
        for result <- [:verified, :partial, :failed], unconfirmed <- [[], ["x"]] do
          {:test, %{@verified | result: result, unconfirmed: unconfirmed}}
        end

    done =
      for {phase, report} <- reports,
          outcome <- [:ok, :error],
          Bugfix.next(phase, outcome, bug(report)) == {:done, :done},
          do: {phase, outcome, report}

    assert done == [{:test, :ok, @verified}]
  end

  test "knows only the bugfix phases" do
    phase = String.to_existing_atom("plan")
    assert_raise FunctionClauseError, fn -> Bugfix.next(phase, :ok, %{}) end
  end
end
