defmodule Autonomous.NeedsHuman.Scan do
  @moduledoc """
  The one read of a feature's `spec.md` for an unresolved `## NEEDS HUMAN`
  section (feature 063, contracts/missing-dependency.md §3). Edge function:
  it reads a file, everything it decides with is `Autonomous.NeedsHuman`.

  Only this feature's own `spec.md` is read (`SpecDir.file/3`) — a stacked
  worktree carries earlier features' spec directories, and a marker left in
  one of them must never escalate this feature. An unresolvable directory or
  an unreadable file means "no marker": escalating on a file we cannot
  identify as this feature's would block good runs.
  """

  alias Autonomous.NeedsHuman
  alias Autonomous.SpecDir

  @doc """
  `nil` when there is no marker (or no readable spec of this feature);
  otherwise the dependency names listed in the section, possibly `[]`.
  """
  @spec missing_dependencies(%{optional(:path) => Path.t() | nil} | nil, map() | nil) ::
          nil | [String.t()]
  def missing_dependencies(%{path: path}, feature) when is_binary(path) do
    with file when is_binary(file) <- SpecDir.file(path, feature, "spec.md"),
         {:ok, content} <- File.read(file),
         true <- NeedsHuman.present?(content) do
      content |> NeedsHuman.extract() |> NeedsHuman.dependency_names()
    else
      _ -> nil
    end
  end

  def missing_dependencies(_worktree, _feature), do: nil
end
