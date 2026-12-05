defmodule Autonomous.EnvironmentChange do
  @moduledoc """
  Pure decision and text for the pull-request environment note (feature 063,
  contracts/pr-environment-note.md).

  A change to `.autonomous.toml` or to a declared manager file only takes effect after the
  pull request is merged and the container is restarted. `pr_note/2` says so, and only then.
  """

  alias Autonomous.DeclaredEnvironment

  @target_file ".autonomous.toml"

  @doc """
  `changed_paths` are the PR's own paths; `declared` is `DeclaredEnvironment.current/0`.
  Returns `""` when no changed path is watched, else the note (two leading newlines).
  """
  @spec pr_note([String.t()], {:ok, DeclaredEnvironment.t()} | {:error, term()}) :: String.t()
  def pr_note(changed_paths, declared) when is_list(changed_paths) do
    watched = MapSet.new([@target_file | manager_files(declared)], &strip/1)

    case Enum.map(changed_paths, &strip/1) |> Enum.filter(&MapSet.member?(watched, &1)) do
      [] -> ""
      hits -> note(Enum.uniq(hits))
    end
  end

  defp manager_files({:ok, %DeclaredEnvironment{managers: managers}}),
    do: for(m <- managers, f <- m.files, do: f)

  defp manager_files(_), do: []

  defp strip("./" <> rest), do: strip(rest)
  defp strip(path), do: path

  defp note(hits) do
    names = Enum.map_join(hits, ", ", &"`#{&1}`")

    "\n\n**Environment change.** This pull request changes #{names}. " <>
      "The change takes effect after\n" <>
      "this pull request is merged and the container is restarted " <>
      "(`scripts/autonomous stop`, then\n" <>
      "start again); runs before that keep the current environment."
  end
end
