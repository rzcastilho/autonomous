defmodule Autonomous.PrTextTest do
  @moduledoc "Feature 063 US3: `:environment_note` composition in the PR body."
  use ExUnit.Case, async: true

  alias Autonomous.{Feature, Issue, PrText}

  @note "\n\n**Environment change.** note"
  @link %Issue.Link{
    number: 42,
    url: "https://example.com/test/ledger/issues/42",
    title: "t",
    default_branch: "main"
  }

  defp feature(issue \\ nil),
    do: %Feature{id: "001", number: 1, slug: "x", path: "/p.md", group: :ad_hoc, issue: issue}

  test "default is no note, described and fallback bodies" do
    {_, fallback} = PrText.build(feature(), "main", %{spec_label: "001"})
    refute fallback =~ "Environment change"

    assert {"t", "b"} =
             PrText.build(feature(), "main", %{description: %{pr_title: "t", pr_body: "b"}})
  end

  test "note is appended to the described body" do
    ctx = %{description: %{pr_title: "t", pr_body: "b"}, environment_note: @note}
    assert {"t", "b" <> @note} == PrText.build(feature(), "main", ctx)
  end

  test "note is appended to the fallback body" do
    {_, body} = PrText.build(feature(), "main", %{spec_label: "001", environment_note: @note})
    assert String.ends_with?(body, "Stacked on `main`." <> @note)
  end

  test "issue note stays last" do
    ctx = %{description: %{pr_title: "t", pr_body: "b"}, environment_note: @note}
    {_, body} = PrText.build(feature(@link), "main", ctx)
    assert body == "b" <> @note <> "\n\nCloses #42"
  end

  describe "harness note (066)" do
    @harness "\n\n## Harnesses\n\n- implement: Stub Harness"

    test "default is no note: the 065 body, byte for byte" do
      ctx = %{description: %{pr_title: "t", pr_body: "b"}}
      assert {"t", "b"} == PrText.build(feature(), "main", ctx)
      assert {"t", "b"} == PrText.build(feature(), "main", Map.put(ctx, :harness_note, ""))
    end

    test "note follows the environment note and precedes the issue link" do
      ctx = %{
        description: %{pr_title: "t", pr_body: "b"},
        environment_note: @note,
        harness_note: @harness
      }

      {_, body} = PrText.build(feature(@link), "main", ctx)
      assert body == "b" <> @note <> @harness <> "\n\nCloses #42"
    end
  end
end
