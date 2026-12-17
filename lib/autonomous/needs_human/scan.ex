defmodule Autonomous.NeedsHuman.Scan do
  @moduledoc """
  The one read of a feature's `spec.md` for an unresolved `## NEEDS HUMAN`
  section (feature 063, contracts/missing-dependency.md §3). Edge function:
  it reads a file, everything it decides with is `Autonomous.NeedsHuman`.

  Only this feature's own file is read, never a glob: its `spec.md` (`SpecDir.file/3`), or a
  bug fix's `needs-human.md`. A stacked worktree carries earlier features' spec directories,
  and a marker left in one of them must never escalate this feature. An unresolvable
  directory or an unreadable file means "no marker": escalating on a file we cannot identify
  as this feature's would block good runs.
  """

  alias Autonomous.Capability
  alias Autonomous.DeclaredEnvironment.Capabilities
  alias Autonomous.NeedsHuman
  alias Autonomous.SpecDir

  @doc """
  `nil` when there is no marker (or no readable file); otherwise the dependency names listed
  in the section, possibly `[]`. The second argument is the feature (its `spec.md` is read)
  or, for a bug fix (070), the worktree-relative file to read.
  """
  @spec missing_dependencies(
          %{optional(:path) => Path.t() | nil} | nil,
          map() | Path.t() | nil
        ) :: nil | [String.t()]
  def missing_dependencies(%{path: path}, file) when is_binary(path) and is_binary(file),
    do: scan(Path.join(path, file))

  def missing_dependencies(%{path: path}, feature) when is_binary(path) do
    case SpecDir.file(path, feature, "spec.md") do
      nil -> nil
      file -> scan(file)
    end
  end

  def missing_dependencies(_worktree, _feature), do: nil

  defp scan(file) do
    with {:ok, content} <- File.read(file),
         true <- NeedsHuman.present?(content) do
      content |> NeedsHuman.extract() |> NeedsHuman.dependency_names()
    else
      _ -> nil
    end
  end

  @doc """
  The signal a session's `## NEEDS HUMAN` section produces (067), `nil` when there is none.
  `:declared_capabilities` lists `{name, capability}` for the names that are an alias of a
  capability `caps` has on, in names order; the key is absent when none match.
  """
  @spec classify(map() | nil, map() | Path.t() | nil, Capabilities.t() | nil) ::
          nil
          | %{
              required(:missing_dependencies) => [String.t()],
              optional(:declared_capabilities) => [{String.t(), Capability.name()}, ...]
            }
  def classify(worktree, feature, caps) do
    case missing_dependencies(worktree, feature) do
      nil -> nil
      names -> annotate(%{missing_dependencies: names}, caps)
    end
  end

  defp annotate(%{missing_dependencies: names} = signals, caps) do
    case for(name <- names, {:ok, cap} <- [Capability.match(name, caps)], do: {name, cap}) do
      [] -> signals
      pairs -> Map.put(signals, :declared_capabilities, pairs)
    end
  end
end
