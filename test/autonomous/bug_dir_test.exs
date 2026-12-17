defmodule Autonomous.BugDirTest do
  use ExUnit.Case, async: true

  alias Autonomous.{BugDir, Feature}

  @feature %Feature{id: "003", number: 3, slug: "login-timeout", path: "x", spec_number: 14}
  @unallocated %{@feature | spec_number: nil}

  test "slug/2 is <spec_id>-<slug>, with the attempt number from attempt 2" do
    assert BugDir.slug(@feature, 1) == "014-login-timeout"
    assert BugDir.slug(@feature, 2) == "014-login-timeout-2"
    assert BugDir.slug(@feature, 5) == "014-login-timeout-5"
    assert BugDir.slug(@unallocated, 1) == "003-login-timeout"
  end

  test "path/2 and file/3 are relative to the worktree" do
    assert BugDir.path(@feature, 2) == ".specify/bugs/014-login-timeout-2"

    for {kind, name} <- [
          assessment: "assessment.md",
          review: "review.md",
          fix: "fix.md",
          test: "test.md",
          needs_human: "needs-human.md"
        ] do
      assert BugDir.file(@feature, 1, kind) == ".specify/bugs/014-login-timeout/" <> name
    end
  end

  test "keep_prefix/0 covers every report directory" do
    assert BugDir.keep_prefix() == ".specify/bugs/"
    assert String.starts_with?(BugDir.path(@feature, 3), BugDir.keep_prefix())
  end

  describe "evidence/2" do
    test "names the previous attempt's reports" do
      assert BugDir.evidence(@feature, 3) ==
               Enum.map([:assessment, :review, :fix, :test], &BugDir.file(@feature, 2, &1))
    end

    test "is empty on attempt 1" do
      assert BugDir.evidence(@feature, 1) == []
    end
  end

  describe "latest_attempt/2" do
    test "is the highest attempt whose directory holds an assessment" do
      dirs = ["014-login-timeout", "014-login-timeout-2", "014-login-timeout-10", "015-other"]
      assert BugDir.latest_attempt(@feature, dirs) == 10
    end

    test "ignores other features and non-numeric suffixes" do
      dirs = ["014-login-timeout-again", "0140-login-timeout-3", "013-login-timeout-9"]
      assert BugDir.latest_attempt(@feature, dirs) == nil
    end
  end

  describe "clear_from/3 — the reports removed before a session (FR-020a)" do
    test "the phase's report and every later one of the attempt" do
      assert BugDir.clear_from(@feature, 1, :assess) ==
               Enum.map([:assessment, :review, :fix, :test], &BugDir.file(@feature, 1, &1))

      assert BugDir.clear_from(@feature, 2, :fix) ==
               Enum.map([:fix, :test], &BugDir.file(@feature, 2, &1))

      assert BugDir.clear_from(@feature, 1, :test) == [BugDir.file(@feature, 1, :test)]
    end
  end

  test "report_kind/1 names the report each phase writes" do
    assert Enum.map([:assess, :review, :fix, :test], &BugDir.report_kind/1) ==
             [:assessment, :review, :fix, :test]
  end
end
