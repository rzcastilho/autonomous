defmodule Autonomous.DeferralGuard.Scan do
  @moduledoc """
  The edge of `Autonomous.DeferralGuard` (feature 072, research R4): the committed manifests and
  lockfiles an `environment` deferral is checked against. Tracked files only — what the worktree
  holds untracked, or a session wrote and ignored, is not the project's dependency list.

  The files are the declared managers' `files` (feature 054) and a fixed list of well-known manifest
  names at the worktree root.
  """

  alias Autonomous.{DeclaredEnvironment, Worktree}

  @names ~w(package.json package-lock.json yarn.lock pnpm-lock.yaml mix.exs mix.lock
            pyproject.toml poetry.lock Pipfile Pipfile.lock go.mod go.sum Cargo.toml Cargo.lock
            Gemfile Gemfile.lock composer.json composer.lock)
  @requirements ~r/\Arequirements[^\/]*\.txt\z/
  # A lockfile this large is not read whole.
  @max_bytes 2_000_000

  @doc """
  `[{file, text}]` for every tracked manifest, or `:unreadable` when git cannot list the tree or
  there is no worktree. `managers` are `DeclaredEnvironment.Manager` structs (default: the
  declared ones).
  """
  @spec manifests(Worktree.t() | nil, [DeclaredEnvironment.Manager.t()] | nil) ::
          [{String.t(), String.t()}] | :unreadable
  def manifests(worktree, managers \\ nil)

  def manifests(%Worktree{path: path}, managers) do
    declared = Enum.flat_map(managers || declared_managers(), & &1.files)

    case System.cmd("git", ["-C", path, "ls-files", "-z"], stderr_to_stdout: true) do
      {out, 0} ->
        out
        |> String.split(<<0>>, trim: true)
        |> Enum.filter(&manifest?(&1, declared))
        |> Enum.flat_map(&read(path, &1))

      _failed ->
        :unreadable
    end
  end

  def manifests(_worktree, _managers), do: :unreadable

  defp manifest?(file, declared),
    do: file in declared or file in @names or Regex.match?(@requirements, file)

  defp read(root, file) do
    case File.open(Path.join(root, file), [:read, :binary]) do
      {:ok, io} ->
        text = IO.binread(io, @max_bytes)
        File.close(io)
        if is_binary(text), do: [{file, text}], else: []

      {:error, _} ->
        []
    end
  end

  defp declared_managers do
    case DeclaredEnvironment.current() do
      {:ok, declared} -> declared.managers
      {:error, _reason} -> []
    end
  end
end
