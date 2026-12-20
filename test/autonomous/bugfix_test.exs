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

  # ---- feature 072: rows 10a and 10b ---------------------------------------------------------

  describe "rows 10a/10b and the 072 notes" do
    alias Autonomous.BugReport

    @fixtures Path.expand("../fixtures/bug_reports", __DIR__)
    @off %{refix_left: 0, max_refixes: 0, accept_deferred: false}
    @one %{refix_left: 1, max_refixes: 1, accept_deferred: false}
    @verify %{refix_left: 0, max_refixes: 0, accept_deferred: true}

    defp fixture(name) do
      {:ok, report} =
        @fixtures |> Path.join(name <> ".md") |> File.read!() |> BugReport.parse_test()

      report
    end

    defp test_signals(name, extra), do: bug(fixture(name), extra)

    defp deferral(check, accepted?, refusal \\ nil),
      do: %{
        check: check,
        category: :ci,
        subject: nil,
        reason: "only on CI",
        accepted?: accepted?,
        refusal: refusal
      }

    test "row 10a — a confined failure, owned, with a re-fix left, goes back to fix" do
      signals =
        test_signals("test_only_new_test", %{
          bugfix_route: @one,
          owned: {:ok, ["tests/test_retry.py"]}
        })

      assert Bugfix.next(:test, :ok, signals) == {:refix, {:test_only, ["New / updated tests"]}}
    end

    test "row 10a — a spent bound is row 11 with the re-fix-spent note" do
      signals =
        test_signals("test_only_new_test", %{
          bugfix_route: %{@one | refix_left: 0},
          owned: {:ok, ["tests/test_retry.py"]}
        })

      assert {:reassess, {:test, :partial, ["New / updated tests"], [refix_spent: true]}} =
               Bugfix.next(:test, :ok, signals)
    end

    test "row 10a — files the attempt did not change are row 11 with the not-owned note" do
      signals =
        test_signals("test_only_new_test", %{
          bugfix_route: @one,
          owned: {:not_owned, ["tests/test_retry.py"]}
        })

      assert {:reassess,
              {:test, :partial, ["New / updated tests"], [not_owned: ["tests/test_retry.py"]]}} =
               Bugfix.next(:test, :ok, signals)
    end

    test "row 10a — no ownership signal is no re-fix" do
      signals = test_signals("test_only_new_test", %{bugfix_route: @one})

      assert Bugfix.next(:test, :ok, signals) ==
               {:reassess, {:test, :partial, ["New / updated tests"]}}
    end

    test "a bound of 0 is 070: the 3-tuple with no note, even when ownership is signalled" do
      signals =
        test_signals("test_only_new_test", %{
          bugfix_route: @off,
          owned: {:not_owned, ["tests/test_retry.py"]}
        })

      assert Bugfix.next(:test, :ok, signals) ==
               {:reassess, {:test, :partial, ["New / updated tests"]}}
    end

    test "row 10b — only accepted deferrals: done, carrying what was accepted" do
      signals =
        test_signals("test_deferred_ci", %{
          bugfix_route: @verify,
          deferred: [deferral("CI leg duration under 10 min", true)]
        })

      assert {:done, {:verify_after_merge, [accepted]}} = Bugfix.next(:test, :ok, signals)
      assert accepted.check == "CI leg duration under 10 min"
      assert accepted.category == :ci
      refute Map.has_key?(accepted, :accepted?)
    end

    test "row 10b — off by default: the same report is a reassessment" do
      signals =
        test_signals("test_deferred_ci", %{
          bugfix_route: @off,
          deferred: [deferral("CI leg duration under 10 min", true)]
        })

      assert Bugfix.next(:test, :ok, signals) ==
               {:reassess, {:test, :partial, []}}
    end

    test "row 10b — a refused deferral is row 11 with the refusal noted" do
      signals =
        test_signals("test_deferred_ci", %{
          bugfix_route: @verify,
          deferred: [
            deferral("CI leg duration under 10 min", false, {:declared_capability, :docker})
          ]
        })

      assert {:reassess,
              {:test, :partial, [],
               [refused: [{"CI leg duration under 10 min", {:declared_capability, :docker}}]]}} =
               Bugfix.next(:test, :ok, signals)
    end

    test "row 10a before 10b: a confined failure plus an accepted deferral re-fixes first" do
      signals =
        test_signals("test_only_and_deferred", %{
          bugfix_route: %{@one | accept_deferred: true},
          owned: {:ok, ["tests/test_retry.py"]},
          deferred: [deferral("CI leg duration under 10 min", true)]
        })

      assert Bugfix.next(:test, :ok, signals) == {:refix, {:test_only, ["New / updated tests"]}}
    end

    test "only rows 10 and 10b ever return done" do
      for name <- fixture_names(), route <- [@off, @one, @verify] do
        signals = test_signals(name, %{bugfix_route: route, owned: {:ok, []}, deferred: []})

        case Bugfix.next(:test, :ok, signals) do
          {:done, :done} -> assert fixture(name).result == :verified
          {:done, {:verify_after_merge, _}} -> assert route.accept_deferred
          _other -> :ok
        end
      end
    end

    test "parity sweep (SC-005): both settings off is 070's table for every report" do
      for name <- fixture_names() do
        report = fixture(name)

        legacy =
          if report.result == :verified and report.unconfirmed == [],
            do: {:done, :done},
            else:
              {:reassess,
               {:test, if(report.result == :verified, do: :partial, else: report.result),
                report.unconfirmed}}

        for signals <- [
              bug(report),
              bug(report, %{bugfix_route: @off}),
              bug(report, %{bugfix_route: @off, owned: {:ok, ["tests/test_retry.py"]}}),
              bug(report, %{bugfix_route: @off, owned: {:not_owned, ["x"]}, deferred: []})
            ] do
          assert Bugfix.next(:test, :ok, signals) == legacy, name
        end
      end
    end

    test "property: the re-fixes of one attempt never exceed the bound" do
      for max <- 0..3, name <- fixture_names() do
        {count, _} =
          Enum.reduce(1..8, {0, 0}, fn _step, {refixes, used} ->
            route = %{refix_left: max(max - used, 0), max_refixes: max, accept_deferred: false}

            signals =
              test_signals(name, %{bugfix_route: route, owned: {:ok, ["tests/test_retry.py"]}})

            case Bugfix.next(:test, :ok, signals) do
              {:refix, _} -> {refixes + 1, used + 1}
              _other -> {refixes, used}
            end
          end)

        assert count <= max
      end
    end

    defp fixture_names do
      @fixtures
      |> File.ls!()
      |> Enum.filter(&String.starts_with?(&1, "test_"))
      |> Enum.map(&Path.rootname/1)
      |> Enum.reject(&(&1 in ["test_skeleton", "test_bom", "test_missing_field"]))
    end
  end
end
