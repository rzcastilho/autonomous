defmodule Autonomous.Web.IssueFormTest do
  use ExUnit.Case, async: true

  alias Autonomous.Web.IssueForm

  describe "validate/1" do
    test "blank is no error" do
      for v <- [nil, "", "   "], do: assert(IssueForm.validate(v) == :blank)
    end

    test "valid forms" do
      assert IssueForm.validate("42") == {:ok, {:number, 42}}
      assert IssueForm.validate(" #42 ") == {:ok, {:number, 42}}
      assert {:ok, {:url, _, 42}} = IssueForm.validate("https://github.com/a/b/issues/42")
    end

    test "malformed and PR URL give a formatted field error" do
      assert {:error, msg} = IssueForm.validate("abc")
      assert msg =~ "42, #42 or the issue URL"

      assert {:error, pr} = IssueForm.validate("https://github.com/a/b/pull/7")
      assert pr =~ "#7 is a pull request"
    end
  end

  describe "change/2" do
    test "blank resets and starts nothing" do
      {state, :none} = IssueForm.change(IssueForm.init(), "   ")
      assert state == IssueForm.init()
      refute IssueForm.active?(state)
    end

    test "invalid shows the error, no read" do
      {state, effect} = IssueForm.change(IssueForm.init(), "abc")
      assert effect == :none
      assert state.error =~ "not an issue reference"
      assert state.preview == :none
      assert IssueForm.active?(state)
    end

    test "valid asks for a read and shows reading issue #N…" do
      {state, effect} = IssueForm.change(IssueForm.init(), " #42 ")
      assert effect == {:read, "#42"}
      assert state.error == nil
      assert IssueForm.reading_label(state) == "reading issue #42…"

      {url_state, {:read, "https://github.com/a/b/issues/9"}} =
        IssueForm.change(IssueForm.init(), "https://github.com/a/b/issues/9")

      assert IssueForm.reading_label(url_state) == "reading issue #9…"
    end

    test "the same reference again starts no new read" do
      {state, {:read, _}} = IssueForm.change(IssueForm.init(), "42")
      assert {^state, :none} = IssueForm.change(state, " 42 ")
    end

    test "the same reference after a failed read starts a new read" do
      {state, {:read, "42"}} = IssueForm.change(IssueForm.init(), "42")
      failed = IssueForm.result(state, "42", {:error, {:issue, {:unreadable, :timeout}}})
      assert {_, {:read, "42"}} = IssueForm.change(failed, "42")
    end

    test "a different valid reference reads again" do
      {state, {:read, "42"}} = IssueForm.change(IssueForm.init(), "42")
      assert {_, {:read, "43"}} = IssueForm.change(state, "43")
    end
  end

  describe "result/3" do
    setup do
      {state, {:read, "42"}} = IssueForm.change(IssueForm.init(), "42")
      %{state: state}
    end

    test "ok preview", %{state: state} do
      p = %{id: "001", slug: "add-csv", issue: 42}
      next = IssueForm.result(state, "42", {:ok, p})
      assert next.preview == {:ok, p}
      assert IssueForm.reading_label(next) == nil
    end

    test "error is formatted", %{state: state} do
      next = IssueForm.result(state, "42", {:error, {:issue, {:closed, 42}}})
      assert {:error, msg} = next.preview
      assert msg =~ "issue #42 is closed"
    end

    test "unknown result shape is a plain error", %{state: state} do
      assert {:error, "could not read the issue"} = IssueForm.result(state, "42", :weird).preview
    end

    test "stale result is dropped", %{state: state} do
      {newer, {:read, "43"}} = IssueForm.change(state, "43")
      assert IssueForm.result(newer, "42", {:ok, %{id: "001", slug: "x", issue: 42}}) == newer
    end
  end
end
