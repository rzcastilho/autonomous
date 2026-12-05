defmodule Autonomous.IssueGuardTest do
  use ExUnit.Case, async: true

  alias Autonomous.IssueGuard

  defp entry(attrs) do
    Map.merge(
      %{
        run_id: "r000001",
        run_state: :in_flight,
        feature_id: "001",
        status: :running,
        pr_url: nil
      },
      Map.new(attrs)
    )
  end

  defp never(_), do: flunk("pr_state must not be read")
  defp open(_), do: {:ok, :open}

  test "no entries" do
    assert IssueGuard.blocking([], &never/1) == :ok
  end

  for {run_state, status} <- [
        {:in_flight, :pending},
        {:in_flight, :running},
        {:in_flight, :awaiting_answers},
        {:in_flight, :escalated},
        {:parked, :escalated},
        {:parked, :halted},
        {:parked, :running}
      ] do
    test "unfinished #{status} in #{run_state} run blocks without reading the PR" do
      e = entry(run_state: unquote(run_state), status: unquote(status))

      assert IssueGuard.blocking([e], &never/1) ==
               {:error,
                {:already_started,
                 %{feature_id: "001", run_id: "r000001", status: unquote(status), pr_url: nil}}}
    end
  end

  test "done with an open PR blocks" do
    e = entry(run_state: :completed, status: :done, pr_url: "https://github.com/a/b/pull/9")

    assert {:error, {:already_started, %{status: :done, pr_url: "https://github.com/a/b/pull/9"}}} =
             IssueGuard.blocking([e], &open/1)
  end

  test "done with a closed or merged PR does not block" do
    e = entry(run_state: :completed, status: :done, pr_url: "u")

    for s <- [:closed, :merged] do
      assert IssueGuard.blocking([e], fn "u" -> {:ok, s} end) == :ok
    end
  end

  test "PR state read error refuses, never guesses" do
    e = entry(run_state: :completed, status: :done, pr_url: "u")

    assert IssueGuard.blocking([e], fn _ -> {:error, :timeout} end) ==
             {:error, {:unreadable, {:pr_state, :timeout}}}
  end

  test "failed, never started, ended, superseded, done without PR do not block" do
    entries = [
      entry(run_state: :in_flight, status: :failed),
      entry(run_state: :parked, status: :failed),
      entry(run_state: :completed, status: :escalated),
      entry(run_state: :superseded, status: :running),
      entry(run_state: :completed, status: :halted),
      entry(run_state: :completed, status: :done, pr_url: nil),
      entry(run_state: :superseded, status: :pending)
    ]

    assert IssueGuard.blocking(entries, &never/1) == :ok
  end

  test "an unfinished entry wins over a PR read for another entry" do
    done = entry(run_id: "r000001", run_state: :completed, status: :done, pr_url: "u")
    live = entry(run_id: "r000002", run_state: :parked, status: :halted)

    assert {:error, {:already_started, %{run_id: "r000002"}}} =
             IssueGuard.blocking([done, live], &never/1)
  end

  describe "leftover worktree of an earlier non-done feature" do
    @path "/w/004-hello-world-command"

    defp failed(attrs \\ []),
      do: entry([run_state: :completed, status: :failed, worktree_path: @path] ++ attrs)

    test "refused when the kept worktree is still on disk" do
      assert {:error, {:leftover_worktree, info}} =
               IssueGuard.blocking([failed()], &never/1, fn @path -> true end)

      assert %{feature_id: "001", run_id: "r000001", status: :failed, path: @path} = info
    end

    test "allowed once the worktree is gone" do
      assert IssueGuard.blocking([failed()], &never/1, fn _ -> false end) == :ok
    end

    test "no recorded path, or a done feature, never counts" do
      assert IssueGuard.blocking([failed(worktree_path: nil)], &never/1, fn _ -> true end) == :ok

      done = entry(run_state: :completed, status: :done, worktree_path: @path, pr_url: nil)
      assert IssueGuard.blocking([done], &never/1, fn _ -> true end) == :ok
    end

    test "an unfinished live feature is still reported as already started first" do
      live = entry(run_state: :in_flight, status: :running)

      assert {:error, {:already_started, _}} =
               IssueGuard.blocking([failed(), live], &never/1, fn _ -> true end)
    end
  end
end
