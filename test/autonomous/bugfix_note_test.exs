defmodule Autonomous.BugfixNoteTest do
  # Feature 070 (T034): the pull-request section and the run-report line of a bug fix.
  use ExUnit.Case, async: true

  alias Autonomous.{BugfixNote, Feature}

  defp feature(workflow),
    do: %Feature{
      id: "014",
      number: 14,
      spec_number: 14,
      slug: "login-timeout",
      path: "p.md",
      workflow: workflow
    }

  test "nothing for a spec-driven feature or no context" do
    assert BugfixNote.pr_note(nil) == ""

    assert BugfixNote.pr_note(%{feature: feature(:sdd), attempt: 1, limit: 2, severity: nil}) ==
             ""
  end

  test "names severity, attempts and the final attempt's four reports" do
    note =
      BugfixNote.pr_note(%{feature: feature(:bugfix), attempt: 2, limit: 2, severity: :high})

    assert note == """


           ## Bug fix

           Severity: high · attempts used: 2 of 2

           - Assessment: `.specify/bugs/014-login-timeout-2/assessment.md`
           - Review: `.specify/bugs/014-login-timeout-2/review.md`
           - Fix: `.specify/bugs/014-login-timeout-2/fix.md`
           - Test: `.specify/bugs/014-login-timeout-2/test.md`\
           """
  end

  test "an unread severity says unknown" do
    note = BugfixNote.pr_note(%{feature: feature(:bugfix), attempt: 1, limit: 2, severity: nil})
    assert note =~ "Severity: unknown · attempts used: 1 of 2"
  end

  test "report_line/2 counts the attempts of a bug fix, nil otherwise" do
    attempts = [%{bugfix_attempt: 1}, %{bugfix_attempt: 2}, %{bugfix_attempt: nil}]

    assert BugfixNote.report_line("014", attempts) == "014 attempts=2"
    assert BugfixNote.report_line("001", [%{bugfix_attempt: nil}, %{}]) == nil
    assert BugfixNote.report_line("001", []) == nil
  end

  describe "attempt outcomes (feature 072)" do
    @outcomes [
      %{
        attempt: 1,
        refix: 0,
        route: :reassess,
        cause: {:rejected, "root cause not in cited code"},
        at: ~U[2026-12-19 10:00:00Z]
      },
      %{
        attempt: 2,
        refix: 1,
        route: :refix,
        cause: {:test_only, ["New / updated tests"]},
        at: ~U[2026-12-19 10:30:00Z]
      }
    ]

    test "the PR lists every earlier attempt and re-fix after the reports" do
      note =
        BugfixNote.pr_note(%{
          feature: feature(:bugfix),
          attempt: 2,
          limit: 2,
          severity: :high,
          outcomes: @outcomes
        })

      assert note =~ "- Test: `.specify/bugs/014-login-timeout-2/test.md`\n\nEarlier attempts:\n"

      assert String.ends_with?(
               note,
               "- attempt 1 ended: review rejected the assessment: root cause not in cited code\n" <>
                 "- attempt 2 re-fix 1: test failure confined to the fix's own tests: New / updated tests"
             )
    end

    test "no outcome, no list: the pre-072 text byte for byte" do
      base = %{feature: feature(:bugfix), attempt: 2, limit: 2, severity: :high}
      assert BugfixNote.pr_note(Map.put(base, :outcomes, [])) == BugfixNote.pr_note(base)
      refute BugfixNote.pr_note(Map.put(base, :outcomes, [])) =~ "Earlier attempts"
    end

    test "report_line/3 appends each outcome after a middle dot, in order" do
      attempts = [%{bugfix_attempt: 1}, %{bugfix_attempt: 2}]

      assert BugfixNote.report_line("014", attempts, @outcomes) ==
               "014 attempts=2 · attempt 1 ended: review rejected the assessment: " <>
                 "root cause not in cited code · re-fix 1: test failure confined to the " <>
                 "fix's own tests: New / updated tests"

      assert BugfixNote.report_line("014", attempts, []) == "014 attempts=2"
      assert BugfixNote.report_line("001", [%{bugfix_attempt: nil}], @outcomes) == nil
    end
  end

  describe "verify after merge (072, FR-019)" do
    @annotation %{
      attempt: 1,
      checks: [
        %{
          check: "CI leg duration under 10 min",
          category: :ci,
          subject: nil,
          reason: "only observable on the CI runner"
        },
        %{
          check: "Migration against a database",
          category: :environment,
          subject: "postgres",
          reason: "needs a database server"
        },
        %{check: "Soak", category: :repeated_runs, subject: nil, reason: "needs 50 runs"}
      ],
      at: nil
    }

    test "the pull request carries a checklist, one unticked item per accepted check" do
      note =
        BugfixNote.pr_note(%{
          feature: feature(:bugfix),
          attempt: 1,
          limit: 2,
          severity: :high,
          verify_after_merge: @annotation
        })

      assert note =~ "### Verify after merge"
      assert note =~ "These checks could not run before merge. Confirm each, then tick it:"
      assert note =~ "- [ ] CI leg duration under 10 min — `ci`: only observable on the CI runner"

      assert note =~
               "- [ ] Migration against a database — `environment postgres`: needs a database server"

      assert note =~ "- [ ] Soak — `repeated-runs`: needs 50 runs"
    end

    test "after the earlier-attempts list when both are present" do
      note =
        BugfixNote.pr_note(%{
          feature: feature(:bugfix),
          attempt: 2,
          limit: 2,
          severity: nil,
          outcomes: [
            %{
              attempt: 1,
              refix: 0,
              route: :reassess,
              cause: {:rejected, "no"},
              at: nil
            }
          ],
          verify_after_merge: @annotation
        })

      {earlier, _} = :binary.match(note, "Earlier attempts:")
      {verify, _} = :binary.match(note, "### Verify after merge")
      assert earlier < verify
    end

    test "no annotation, nothing: the 070 section is byte-identical" do
      base = %{feature: feature(:bugfix), attempt: 1, limit: 2, severity: :high}

      assert BugfixNote.pr_note(Map.put(base, :verify_after_merge, nil)) ==
               BugfixNote.pr_note(base)

      assert BugfixNote.pr_note(Map.put(base, :verify_after_merge, %{checks: []})) ==
               BugfixNote.pr_note(base)
    end

    test "the run report line ends with the accepted checks" do
      assert BugfixNote.report_line("016", [%{bugfix_attempt: 1}], [], @annotation) ==
               "016 attempts=1 · done, verify after merge: " <>
                 "CI leg duration under 10 min (ci); Migration against a database (environment postgres); " <>
                 "Soak (repeated_runs)"

      assert BugfixNote.report_line("016", [%{bugfix_attempt: 1}], []) == "016 attempts=1"
    end
  end
end
