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

  describe "parse_test/1 markers (feature 072, contracts/test-report-markers.md)" do
    defp checks_by_kind(checks), do: Map.new(checks, &{&1.kind, &1})

    test "the r000020 replay: a failing new test carries its fix-test path and Reassess: no" do
      assert {:ok, %{result: :partial, reassess: :no, checks: checks, unconfirmed: unconfirmed}} =
               BugReport.parse_test(fixture("test_only_new_test.md"))

      assert unconfirmed == ["New / updated tests"]
      by = checks_by_kind(checks)
      assert by.new_tests.fix_tests == ["tests/test_retry.py"]
      assert by.new_tests.result == :fail
      assert by.reproduction.fix_tests == []
      assert by.regression.deferral == nil
    end

    test "Reassess is :unknown when absent and follows yes/no otherwise" do
      assert {:ok, %{reassess: :unknown}} =
               BugReport.parse_test(fixture("test_only_no_reassess_field.md"))

      assert {:ok, %{reassess: :yes}} = BugReport.parse_test(fixture("test_only_reassess_yes.md"))
      assert {:ok, %{reassess: :no}} = BugReport.parse_test(fixture("test_only_new_test.md"))

      assert {:ok, %{reassess: :unknown}} =
               BugReport.parse_test("- **Result**: partial\n- **Reassess**: maybe\n")
    end

    test "the unmarked and the regression-failed fixtures keep their facts" do
      assert {:ok, %{checks: checks}} =
               BugReport.parse_test(fixture("test_only_unmarked_extra.md"))

      lint = Enum.find(checks, &(&1.check =~ "Lint"))
      assert %{result: :fail, kind: :other, fix_tests: [], deferral: nil} = lint

      assert {:ok, %{unconfirmed: unconfirmed}} =
               BugReport.parse_test(fixture("test_only_regression_failed.md"))

      assert unconfirmed == ["New / updated tests", "Regression suite"]

      assert {:ok, %{unconfirmed: ["New / updated tests", "Regression suite"], checks: [_, _]}} =
               BugReport.parse_test(fixture("test_only_missing_regression.md"))
    end

    test "a deferral names category and reason; the r000021 replay" do
      assert {:ok, %{checks: checks}} = BugReport.parse_test(fixture("test_deferred_ci.md"))
      ci = Enum.find(checks, &(&1.check =~ "CI leg"))

      assert ci.deferral == %{
               category: :ci,
               subject: nil,
               reason: "only observable on the CI runner"
             }

      assert ci.result == :not_run
      assert ci.kind == :other
    end

    test "an environment deferral keeps a multi-word subject, whitespace collapsed" do
      assert {:ok, %{checks: checks}} =
               BugReport.parse_test(fixture("test_deferred_environment_docker.md"))

      assert %{
               category: :environment,
               subject: "docker compose",
               reason: "compose stack not started"
             } =
               Enum.find(checks, & &1.deferral).deferral

      text = """
      - **Result**: partial

      ## Checks Performed

      | Check | Command / Action | Result | Notes |
      |-------|------------------|--------|-------|
      | DB | x | not-run | [deferred: environment   container    engine : no daemon] |
      """

      assert {:ok, %{checks: [%{deferral: %{subject: "container engine", reason: "no daemon"}}]}} =
               BugReport.parse_test(text)
    end

    test "the postgres and lockfile fixtures parse as environment deferrals" do
      for {file, subject} <- [
            {"test_deferred_environment_postgres.md", "postgres"},
            {"test_deferred_environment_lockfile.md", "poetry"}
          ] do
        assert {:ok, %{checks: checks}} = BugReport.parse_test(fixture(file))

        assert %{category: :environment, subject: ^subject} =
                 Enum.find(checks, & &1.deferral).deferral
      end
    end

    test "an unknown category is kept as written; a malformed token is malformed" do
      assert {:ok, %{checks: checks}} =
               BugReport.parse_test(fixture("test_deferred_unknown_category.md"))

      assert %{category: "weekends"} = Enum.find(checks, & &1.deferral).deferral

      assert {:ok, %{checks: checks}} =
               BugReport.parse_test(fixture("test_deferred_malformed.md"))

      assert {:malformed, "[deferred: ci only observable on the CI runner]"} =
               Enum.find(checks, & &1.deferral).deferral
    end

    test "a deferral without a reason, and a second deferral on one row, are malformed" do
      text = fn notes ->
        """
        - **Result**: partial

        ## Checks Performed

        | Check | Command / Action | Result | Notes |
        |-------|------------------|--------|-------|
        | X | x | not-run | #{notes} |
        """
      end

      for notes <- ["[deferred: ci:]", "[deferred: ci: a] [deferred: production: b]"] do
        assert {:ok, %{checks: [%{deferral: {:malformed, _}}]}} =
                 BugReport.parse_test(text.(notes))
      end
    end

    test "a deferral on the reproduction row is parsed (the guard refuses it, not the reader)" do
      assert {:ok, %{checks: [%{kind: :reproduction, deferral: %{category: :production}} | _]}} =
               BugReport.parse_test(fixture("test_deferred_reproduction.md"))
    end

    test "both markers on one report" do
      assert {:ok, %{checks: checks}} = BugReport.parse_test(fixture("test_only_and_deferred.md"))
      assert Enum.any?(checks, &(&1.fix_tests == ["tests/test_retry.py"]))
      assert Enum.any?(checks, &match?(%{deferral: %{category: :ci}}, &1))
    end

    test "several fix-test tokens in one cell; other text is ignored; an empty path is not a marker" do
      text = """
      - **Result**: partial

      ## Checks Performed

      | Check | Command / Action | Result | Notes |
      |-------|------------------|--------|-------|
      | New / updated tests | x | fail | see [fix-test: a.py] and [fix-test:  b/c.py ] [fix-test: ] |
      """

      assert {:ok, %{checks: [%{fix_tests: ["a.py", "b/c.py"]}]}} = BugReport.parse_test(text)
    end

    test "every 070 fixture's 070 fields are unchanged" do
      for {file, result, unconfirmed} <- [
            {"test_verified.md", :verified, []},
            {"test_partial.md", :partial, ["Regression suite"]},
            {"test_failed.md", :failed, ["Reproduction (post-fix)"]},
            {"test_verified_skipped_regression.md", :verified, ["Regression suite"]},
            {"test_bom.md", :verified, []}
          ] do
        assert {:ok,
                %{result: ^result, unconfirmed: ^unconfirmed, reassess: :unknown, checks: checks}} =
                 BugReport.parse_test(fixture(file))

        assert Enum.all?(checks, &(&1.fix_tests == [] and &1.deferral == nil))
      end
    end
  end
end
