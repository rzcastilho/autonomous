defmodule Autonomous.IssuePrNoteTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Feature, Issue, PrText}

  @link %Issue.Link{
    number: 42,
    url: "https://example.com/test/ledger/issues/42",
    title: "Add CSV export",
    default_branch: "main"
  }

  describe "Issue.pr_note/2" do
    test "no link renders nothing" do
      assert Issue.pr_note(nil, "main") == ""
    end

    test "base equal to the default branch closes the issue" do
      assert Issue.pr_note(@link, "main") == "\n\nCloses #42"
    end

    test "any other base refs the issue and tells the operator to close it" do
      note = Issue.pr_note(@link, "feature/001-x")

      assert note =~ "\n\nRefs #42\n\n"
      refute note =~ "Closes"
      assert note =~ "`feature/001-x`"
      assert note =~ "`main`"
      assert note =~ "Close the issue by hand after merge."
    end
  end

  defp feature(issue) do
    %Feature{
      id: "001",
      number: 1,
      slug: "add-csv-export",
      path: "/p.md",
      group: :ad_hoc,
      issue: issue
    }
  end

  describe "PrText.build/3 fallback template" do
    @ctx %{spec_label: "001"}

    test "appends the issue note after the template body" do
      {title, body} = PrText.build(feature(@link), "main", @ctx)

      assert title == "feat(001-add-csv-export): autonomous build"
      assert String.ends_with?(body, "Stacked on `main`.\n\nCloses #42")
    end

    test "non-default base uses Refs" do
      {_title, body} = PrText.build(feature(@link), "feature/000-prev", @ctx)
      assert body =~ "Stacked on `feature/000-prev`.\n\nRefs #42"
    end

    test "no issue leaves the body byte-identical" do
      {_t, with_nil} = PrText.build(feature(nil), "main", @ctx)
      assert String.ends_with?(with_nil, "Stacked on `main`.")
      refute with_nil =~ "#42"
    end
  end

  describe "PrText.build/3 describe-session branch" do
    @ctx %{description: %{pr_title: "feat: csv", pr_body: "Authored body."}}

    test "issue note follows the authored body; title untouched" do
      assert {"feat: csv", "Authored body.\n\nCloses #42"} =
               PrText.build(feature(@link), "main", @ctx)
    end

    test "non-default base" do
      {"feat: csv", body} = PrText.build(feature(@link), "dev", @ctx)
      assert body =~ "Authored body.\n\nRefs #42"
    end

    test "no issue: body is the authored text only" do
      assert {"feat: csv", "Authored body."} = PrText.build(feature(nil), "main", @ctx)
    end
  end
end
