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
end
