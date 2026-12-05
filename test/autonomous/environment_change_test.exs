defmodule Autonomous.EnvironmentChangeTest do
  @moduledoc "Feature 063 US3: the PR environment note (contracts/pr-environment-note.md §5)."
  use ExUnit.Case, async: true

  alias Autonomous.DeclaredEnvironment, as: DE
  alias Autonomous.DeclaredEnvironment.Manager
  alias Autonomous.EnvironmentChange

  defp declared(files),
    do: {:ok, %DE{tag: "t", setup_count: 0, managers: [%Manager{name: "mise", files: files}]}}

  test "a changed manager file yields the note naming it" do
    note = EnvironmentChange.pr_note(["mise.toml", "lib/a.ex"], declared(["mise.toml"]))

    assert note =~ "**Environment change.**"
    assert note =~ "`mise.toml`"
    refute note =~ "lib/a.ex"
  end

  test ".autonomous.toml triggers even when declared data is an error" do
    note = EnvironmentChange.pr_note([".autonomous.toml"], {:error, :unavailable})
    assert note =~ "`.autonomous.toml`"
  end

  test "a manager file with declared data in error does not trigger" do
    assert EnvironmentChange.pr_note(["mise.toml"], {:error, :unavailable}) == ""
  end

  test "an unwatched path does not trigger" do
    assert EnvironmentChange.pr_note(["lib/a.ex"], declared(["mise.toml"])) == ""
  end

  test "a leading ./ is stripped on both sides" do
    assert EnvironmentChange.pr_note(["./mise.toml"], declared(["mise.toml"])) =~ "`mise.toml`"
    assert EnvironmentChange.pr_note(["mise.toml"], declared(["./mise.toml"])) =~ "`mise.toml`"
  end

  test "no changed paths gives no note" do
    assert EnvironmentChange.pr_note([], declared(["mise.toml"])) == ""
  end

  test "hits keep the order of the changed paths and the text is exact" do
    note =
      EnvironmentChange.pr_note(
        ["z.txt", ".autonomous.toml", "mise.toml"],
        declared(["mise.toml"])
      )

    assert note ==
             "\n\n**Environment change.** This pull request changes " <>
               "`.autonomous.toml`, `mise.toml`. The change takes effect after\n" <>
               "this pull request is merged and the container is restarted " <>
               "(`scripts/autonomous stop`, then\n" <>
               "start again); runs before that keep the current environment."
  end
end
