defmodule Autonomous.Web.IssueViewTest do
  use ExUnit.Case, async: true

  alias Autonomous.Issue
  alias Autonomous.Web.IssueView

  @record %{
    number: 42,
    url: "https://github.com/o/r/issues/42",
    title: "Add CSV export",
    default_branch: "main"
  }

  test "no issue renders nothing" do
    assert IssueView.row(%{issue: nil}) == nil
    assert IssueView.row(%{}) == nil
    assert IssueView.row(%{feature_id: "001"}) == nil
  end

  test "a stored link becomes number, title and url" do
    assert IssueView.row(%{issue: @record}) ==
             %{number: "#42", title: "Add CSV export", url: "https://github.com/o/r/issues/42"}
  end

  test "string-keyed records (store/export shape) work too" do
    record = Map.new(@record, fn {k, v} -> {Atom.to_string(k), v} end)
    assert %{number: "#42"} = IssueView.row(%{issue: record})
  end

  test "a link struct works" do
    link = Issue.Link.from_record(@record)
    assert %{number: "#42"} = IssueView.row(%{issue: Map.from_struct(link)})
  end

  test "a non-http(s) url is dropped so the row cannot render a script link" do
    assert %{url: nil, number: "#42"} =
             IssueView.row(%{issue: %{@record | url: "javascript:alert(1)"}})
  end

  test "a record without a number renders nothing" do
    assert IssueView.row(%{issue: %{title: "x"}}) == nil
  end

  test "a summary without an issue key renders nothing" do
    assert IssueView.row(%{}) == nil
  end

  test "an http url is kept" do
    assert %{url: "http://ghe.local/o/r/issues/42"} =
             IssueView.row(%{issue: %{@record | url: "http://ghe.local/o/r/issues/42"}})
  end
end
