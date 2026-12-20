defmodule Autonomous.BugfixOutcomeTest do
  # Feature 070 (T034): the plain-words rendering of each bugfix reason (data-model.md).
  use ExUnit.Case, async: true

  alias Autonomous.{BugfixOutcome, Report}

  @cases [
    {{:bugfix_invalid, "The field is optional."},
     "bug report assessed invalid: The field is optional."},
    {{:bugfix_invalid, nil}, "bug report assessed invalid"},
    {{:needs_human, {:bugfix_questions, ["which user?", "which time zone?"]}},
     "needs human — open questions in the assessment: which user?; which time zone?"},
    {{:bugfix_fix_status, :partial}, "fix reported partial"},
    {{:bugfix_fix_status, :not_applied}, "fix reported not applied"},
    {{:bugfix_exhausted, 2, {:rejected, "cause not in the cited code"}},
     "no fix held after 2 attempts; last: review rejected the assessment: cause not in the cited code"},
    {{:bugfix_exhausted, 1, {:reassess, "wrong module"}},
     "no fix held after 1 attempt; last: fix asked for a new assessment: wrong module"},
    {{:bugfix_exhausted, 2, {:test, :failed, []}},
     "no fix held after 2 attempts; last: test result failed"},
    {{:bugfix_exhausted, 2, {:test, :partial, ["Regression suite"]}},
     "no fix held after 2 attempts; last: test result partial (unconfirmed: Regression suite)"},
    {{:bugfix_revert_failed, "git checkout exited 1: x"},
     "could not revert the failed attempt: git checkout exited 1: x"},
    {{:bugfix_scope, :assess, ["lib/a.ex", "lib/b.ex"]},
     "assess changed files outside the bug report: lib/a.ex, lib/b.ex"},
    {{:bugfix_skills_missing, "claude", ".claude/skills", ["speckit-bug-fix"]},
     "harness Claude Code: .claude/skills lacks speckit-bug-fix; " <>
       "install with: specify extension add bug"},
    {{:invalid_workflow, "bug"}, ~s|unknown workflow "bug" (expected sdd or bugfix)|}
  ]

  test "every reason term has a plain-words rendering, also through the report" do
    for {term, text} <- @cases do
      assert BugfixOutcome.describe(term) == text
      assert Report.format_reason(term) == text
    end
  end

  test "anything else is not a bugfix reason" do
    for term <- [:done, :needs_human, {:needs_human, :restart}, {:failed, "x"}, nil] do
      assert BugfixOutcome.describe(term) == nil
    end
  end

  describe "cause_text/1 (feature 072)" do
    test "a 070 cause renders as before" do
      assert BugfixOutcome.cause_text({:rejected, "no"}) == "review rejected the assessment: no"

      assert BugfixOutcome.cause_text({:reassess, "wrong"}) ==
               "fix asked for a new assessment: wrong"

      assert BugfixOutcome.cause_text({:test, :failed, []}) == "test result failed"

      assert BugfixOutcome.cause_text({:test, :partial, ["Regression suite", "Lint"]}) ==
               "test result partial (unconfirmed: Regression suite, Lint)"
    end

    test "a test failure confined to the fix's own tests" do
      assert BugfixOutcome.cause_text({:test_only, ["New / updated tests"]}) ==
               "test failure confined to the fix's own tests: New / updated tests"

      assert BugfixOutcome.cause_text({:test_only, ["A", "B"]}) ==
               "test failure confined to the fix's own tests: A, B"
    end

    test "a 4-tuple joins its notes with a semicolon, in the documented order" do
      base = "test result partial (unconfirmed: New / updated tests)"

      assert BugfixOutcome.cause_text({:test, :partial, ["New / updated tests"], []}) == base

      assert BugfixOutcome.cause_text(
               {:test, :partial, ["New / updated tests"],
                refix_spent: true,
                refused: [{"CI leg", {:declared_capability, :docker}}],
                not_owned: ["tests/a.py", "tests/b.py"]}
             ) ==
               base <>
                 "; fix-test not in this attempt's changes: tests/a.py, tests/b.py" <>
                 "; deferral refused: CI leg (declared capability docker)" <>
                 "; re-fix bound spent"
    end

    test "every refusal has a reason" do
      for {why, text} <- [
            {:unknown_category, "unknown category"},
            {:no_subject, "no subject named"},
            {:malformed, "malformed marker"},
            {{:project_dependency, "poetry.lock"}, "project dependency in poetry.lock"},
            {:reproduction_or_regression, "reproduction and regression are never deferred"}
          ] do
        assert BugfixOutcome.cause_text({:test, :partial, [], refused: [{"X", why}]}) ==
                 "test result partial; deferral refused: X (#{text})"
      end
    end

    test "an exhausted record renders the new causes through describe/1" do
      assert BugfixOutcome.describe(
               {:bugfix_exhausted, 2, {:test, :partial, ["Regression suite"], refix_spent: true}}
             ) ==
               "no fix held after 2 attempts; last: test result partial " <>
                 "(unconfirmed: Regression suite); re-fix bound spent"
    end
  end

  describe "verify_after_merge_text/1" do
    test "names each check with its category and subject" do
      assert BugfixOutcome.verify_after_merge_text([
               %{check: "CI leg duration", category: :ci, subject: nil},
               %{check: "Migration", category: :environment, subject: "postgres"}
             ]) == "CI leg duration (ci); Migration (environment postgres)"
    end
  end
end
