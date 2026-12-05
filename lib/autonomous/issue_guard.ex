defmodule Autonomous.IssueGuard do
  @moduledoc """
  Pure duplicate-start decision for a single-spec run from an issue (feature 051,
  FR-005a). Input is what `Store.Query.issue_features/2` returns for the issue
  number plus a `pr_state` function; no IO of its own.
  """

  @unfinished [:pending, :running, :awaiting_answers, :escalated, :halted]
  @live_runs [:in_flight, :parked]

  @type entry :: %{
          run_id: String.t(),
          run_state: :in_flight | :parked | :completed | :superseded,
          feature_id: String.t(),
          status: atom(),
          pr_url: String.t() | nil,
          worktree_path: String.t() | nil
        }

  @type pr_state :: (String.t() -> {:ok, :open | :closed | :merged} | {:error, term()})

  @doc """
  `dir?` (default `File.dir?/1`) tells whether a kept worktree is still on disk:
  a non-done feature of an earlier run whose worktree remains would make the new
  run's `git worktree add` fail on the same path, so the start is refused first.
  """
  @spec blocking([entry()], pr_state(), (String.t() -> boolean())) ::
          :ok
          | {:error, {:already_started, map()}}
          | {:error, {:leftover_worktree, map()}}
          | {:error, {:unreadable, {:pr_state, term()}}}
  def blocking(entries, pr_state, dir? \\ &File.dir?/1) when is_function(pr_state, 1) do
    cond do
      e = Enum.find(entries, &unfinished?/1) ->
        {:error, {:already_started, info(e)}}

      e = Enum.find(entries, &leftover?(&1, dir?)) ->
        {:error, {:leftover_worktree, Map.put(info(e), :path, e.worktree_path)}}

      true ->
        check_open_prs(entries, pr_state)
    end
  end

  defp leftover?(%{status: :done}, _dir?), do: false

  defp leftover?(%{worktree_path: path}, dir?) when is_binary(path) and path != "",
    do: dir?.(path)

  defp leftover?(_e, _dir?), do: false

  defp unfinished?(%{run_state: rs, status: s}), do: rs in @live_runs and s in @unfinished

  defp check_open_prs(entries, pr_state) do
    Enum.reduce_while(entries, :ok, fn
      %{status: :done, pr_url: url} = e, :ok when is_binary(url) ->
        case pr_state.(url) do
          {:ok, :open} -> {:halt, {:error, {:already_started, info(e)}}}
          {:ok, _closed_or_merged} -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, {:unreadable, {:pr_state, reason}}}}
        end

      _e, :ok ->
        {:cont, :ok}
    end)
  end

  defp info(e), do: Map.take(e, [:feature_id, :run_id, :status, :pr_url])
end
