defmodule Autonomous.BugReportTest do
  use ExUnit.Case, async: true

  alias Autonomous.BugReport

  defp fixture(name), do: File.read!(Path.join("test/fixtures/bug_reports", name))

  describe "parse_assessment/1" do
    test "valid" do
      assert BugReport.parse_assessment(fixture("assessment_valid.md")) ==
               {:ok, %{verdict: :valid, severity: :high, open_questions: [], invalid_reason: nil}}
    end

    test "likely valid, needs reproduction" do
      assert {:ok, %{verdict: :needs_reproduction, severity: :medium, open_questions: []}} =
               BugReport.parse_assessment(fixture("assessment_needs_reproduction.md"))
    end

    test "invalid carries the paragraph naming why" do
      assert {:ok, %{verdict: :invalid, severity: :low, invalid_reason: why}} =
               BugReport.parse_assessment(fixture("assessment_invalid.md"))

      assert why =~ "This is documented behaviour"
    end

    test "each open clarification marker is one question, named once" do
      assert {:ok, %{open_questions: questions}} =
               BugReport.parse_assessment(fixture("assessment_open_questions.md"))

      assert questions == [
               "which identity provider is configured?",
               "does it happen for API tokens too?"
             ]
    end

    test "a bare marker names the line it sits on; the template placeholder is ignored" do
      text = """
      - **Verdict**: valid

      ## Reproduction

      1. Unknown browser [NEEDS CLARIFICATION]
      2. [NEEDS CLARIFICATION: …]
      """

      assert {:ok, %{open_questions: ["1. Unknown browser [NEEDS CLARIFICATION]"]}} =
               BugReport.parse_assessment(text)
    end

    test "matching ignores case, emphasis and trailing punctuation" do
      assert {:ok, %{verdict: :valid, severity: :critical}} =
               BugReport.parse_assessment(
                 "- **Verdict**: **Valid**.\n- **Severity**: `Critical`\n"
               )
    end

    test "CRLF line endings" do
      assert {:ok, %{verdict: :valid, severity: :high}} =
               BugReport.parse_assessment(fixture("assessment_crlf.md"))
    end

    test "the skeleton, a missing field and an unknown value are unfilled" do
      for name <-
            ~w(assessment_skeleton.md assessment_missing_field.md assessment_unknown_value.md) do
        assert BugReport.parse_assessment(fixture(name)) == :unfilled, name
      end

      assert BugReport.parse_assessment("") == :unfilled
    end
  end

  describe "parse_review/1" do
    test "approve" do
      assert {:ok, %{decision: :approve, reasons: reasons}} =
               BugReport.parse_review(fixture("review_approve.md"))

      assert reasons =~ "no timeout"
    end

    test "reject keeps every paragraph of the reasons" do
      assert {:ok, %{decision: :reject, reasons: reasons}} =
               BugReport.parse_review(fixture("review_reject.md"))

      assert reasons =~ "already passes a timeout"
      assert reasons =~ "proxy configuration"
    end

    test "the skeleton and an unknown decision are unfilled" do
      assert BugReport.parse_review(fixture("review_skeleton.md")) == :unfilled
      assert BugReport.parse_review(fixture("review_unknown_value.md")) == :unfilled
      assert BugReport.parse_review("# Bug Review\n") == :unfilled
    end
  end

  describe "parse_fix/1" do
    test "each status" do
      for {name, status} <- [
            {"fix_applied.md", :applied},
            {"fix_partial.md", :partial},
            {"fix_not_applied.md", :not_applied}
          ] do
        assert {:ok, %{status: ^status, reassess?: false, deviations: ""}} =
                 BugReport.parse_fix(fixture(name)),
               name
      end
    end

    test "a deviation recommending reassessment" do
      assert {:ok, %{reassess?: true, deviations: deviations}} =
               BugReport.parse_fix(fixture("fix_reassess.md"))

      assert deviations =~ "the hang is in the proxy"
    end

    test "a deviation that recommends nothing does not reassess" do
      text = """
      - **Status**: applied

      ## Deviations from Assessment

      Used a three second timeout instead of five.
      """

      assert {:ok, %{reassess?: false, deviations: "Used a three" <> _}} =
               BugReport.parse_fix(text)
    end

    test "the reassessment wordings" do
      for wording <- [
            "re-run the assessment",
            "rerun assess",
            "Reassess this bug.",
            "run /speckit.bug.assess again",
            "run /speckit-bug-assess again"
          ] do
        text = "- **Status**: partial\n\n## Deviations from Assessment\n\n#{wording}\n"
        assert {:ok, %{reassess?: true}} = BugReport.parse_fix(text), wording
      end
    end

    test "the skeleton and an unknown status are unfilled" do
      assert BugReport.parse_fix(fixture("fix_skeleton.md")) == :unfilled
      assert BugReport.parse_fix(fixture("fix_unknown_value.md")) == :unfilled
    end
  end

  describe "parse_test/1 and the confirmation rule (FR-013a)" do
    test "verified with every required check passing" do
      assert {:ok, %{result: :verified, unconfirmed: [], checks: checks}} =
               BugReport.parse_test(fixture("test_verified.md"))

      assert [
               %{check: "Reproduction (post-fix)", result: :pass},
               %{check: "New / updated tests", result: :pass},
               %{check: "Regression suite", result: :pass},
               %{check: "Lint / type-check", result: :skipped}
             ] = checks
    end

    test "partial and failed name the failing check" do
      assert {:ok, %{result: :partial, unconfirmed: ["Regression suite"]}} =
               BugReport.parse_test(fixture("test_partial.md"))

      assert {:ok, %{result: :failed, unconfirmed: ["Reproduction (post-fix)"]}} =
               BugReport.parse_test(fixture("test_failed.md"))
    end

    test "verified with a skipped regression suite is unconfirmed" do
      assert {:ok, %{result: :verified, unconfirmed: ["Regression suite"]}} =
               BugReport.parse_test(fixture("test_verified_skipped_regression.md"))
    end

    test "a missing required row is unconfirmed" do
      text = """
      - **Result**: verified

      ## Checks Performed

      | Check | Command / Action | Result | Notes |
      |-------|------------------|--------|-------|
      | Reproduction (post-fix) | manual | pass | |
      """

      assert {:ok, %{unconfirmed: ["New / updated tests", "Regression suite"]}} =
               BugReport.parse_test(text)
    end

    test "not-run, an unknown cell value and a second failing row are unconfirmed" do
      text = """
      - **Result**: verified

      ## Checks Performed

      | Check | Command / Action | Result | Notes |
      |-------|------------------|--------|-------|
      | Reproduction (post-fix) | manual | not-run | |
      | New / updated tests (unit) | `a` | pass | |
      | New / updated tests (e2e) | `b` | fail | |
      | Regression suite | `c` | mostly | |
      """

      assert {:ok, %{unconfirmed: unconfirmed}} = BugReport.parse_test(text)

      assert unconfirmed == [
               "Reproduction (post-fix)",
               "New / updated tests (e2e)",
               "Regression suite"
             ]
    end

    test "a report with no checks table confirms nothing" do
      assert {:ok, %{checks: [], unconfirmed: unconfirmed}} =
               BugReport.parse_test("- **Result**: verified\n")

      assert length(unconfirmed) == 3
    end

    test "a byte-order mark" do
      assert {:ok, %{result: :verified, unconfirmed: []}} =
               BugReport.parse_test(fixture("test_bom.md"))
    end

    test "the skeleton and a missing result are unfilled" do
      assert BugReport.parse_test(fixture("test_skeleton.md")) == :unfilled
      assert BugReport.parse_test(fixture("test_missing_field.md")) == :unfilled
    end
  end
end
