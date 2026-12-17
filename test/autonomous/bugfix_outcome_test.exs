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
end
