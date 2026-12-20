defmodule Autonomous.BugfixRoute.Scan do
  @moduledoc """
  The edge of `Autonomous.BugfixRoute` (feature 072, research R3): the paths the current attempt
  changed in its own worktree branch, from the fork point, without the files the orchestrator
  keeps across attempts.

  `revert_attempt/4` restores every other path to the fork point at each reassessment, so the net
  diff from the fork point *is* this attempt's source change. Only committed work counts: the
  `fix` boundary has committed before `test` runs.
  """

  alias Autonomous.{BugfixRoute, Config, Feature, Worktree}

  @doc """
  The attempt's change set, relative to the worktree. `{:error, reason}` when git cannot answer
  and for a run with no worktree — never an empty list standing in for "unknown".
  """
  @spec changes(Worktree.t() | nil, Feature.t(), Autonomous.Layout.t() | nil, String.t() | nil) ::
          {:ok, [String.t()]} | {:error, term()}
  def changes(%Worktree{repo: repo, branch: branch}, %Feature{} = feature, layout, stack_base) do
    keep = BugfixRoute.keep_prefixes(feature, layout)

    with {:ok, paths} <- Worktree.changed_paths(repo, branch, stack_base || Config.pr_base()) do
      {:ok, Enum.reject(paths, &kept?(&1, keep))}
    end
  end

  def changes(_worktree, _feature, _layout, _stack_base), do: {:error, :no_worktree}

  defp kept?(path, keep),
    do: Enum.any?(keep, &(path == &1 or String.starts_with?(path, &1)))
end
