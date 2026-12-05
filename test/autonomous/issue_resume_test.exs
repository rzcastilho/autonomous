defmodule Autonomous.IssueResumeTest do
  # async: false — points :repo/:worktree_root at throwaway dirs and shares the
  # node-global store (mirrors resume_test.exs).
  use Autonomous.StoreCase, async: false

  alias Autonomous.{Issue, Layout, Recovery, RepoIdentity, Store}
  alias Autonomous.Store.Writer

  @link %Issue.Link{
    number: 42,
    url: "https://example.com/test/ledger/issues/42",
    title: "Add CSV export",
    default_branch: "main"
  }

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  # Scaffolded + committed target (pack contract 6) so a continue through the
  # real executor path verifies, with an `origin` remote.
  defp repo do
    repo = Path.join(System.tmp_dir!(), "iresume_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")
    File.mkdir_p!(Path.join(repo, ".claude/skills"))
    File.write!(Path.join(repo, ".claude/skills/.gitkeep"), "")
    File.write!(Path.join(repo, ".claude/settings.json"), "{}")
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    git!(repo, ["remote", "add", "origin", "git@example.com:test/#{Path.basename(repo)}.git"])
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])
    on_exit(fn -> File.rm_rf(repo) end)

    prev = for k <- [:repo, :worktree_root], do: {k, Application.get_env(:autonomous, k)}
    Application.put_env(:autonomous, :repo, repo)
    Application.put_env(:autonomous, :worktree_root, Path.join(repo, "_wt"))

    on_exit(fn ->
      for {k, v} <- prev do
        if v,
          do: Application.put_env(:autonomous, k, v),
          else: Application.delete_env(:autonomous, k)
      end
    end)

    repo
  end

  defp open_issue_run(repo) do
    id = "#{System.unique_integer([:positive, :monotonic])}"
    {:ok, segment} = RepoIdentity.resolve(repo)
    {:ok, layout} = Layout.build(repo, segment, :ad_hoc)
    repo_id = RepoIdentity.partition(repo)

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: id,
            slug: "add-csv-export",
            path: "#{id}-add-csv-export.md",
            number: String.to_integer(id),
            group: :ad_hoc,
            created_at: DateTime.utc_now(),
            issue: @link
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: layout
      })

    run_key = {repo_id, run_id}
    :ok = Writer.record_spec_number(run_key, id, String.to_integer(id))
    {id, run_key}
  end

  test "the stored record maps back to a feature carrying the link (restart, SC-004)" do
    {id, run_key} = open_issue_run(repo())

    {:ok, detail} = Store.run(run_key)
    row = Enum.find(detail.features, &(&1.feature_id == id))

    assert %Issue.Link{number: 42, default_branch: "main"} = Recovery.to_feature(row).issue
  end

  test "resume/2 rebuilds the feature from the store with its issue link" do
    {id, run_key} = open_issue_run(repo())
    now = DateTime.utc_now()

    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: %{
          feature_id: id,
          phase: :analyze,
          ordinal: 1,
          step: 1,
          label: "analyze",
          started_at: now,
          ended_at: now,
          duration_ms: 0,
          outcome: :error,
          model: "sonnet",
          cost_usd: 0.0,
          cost_kind: :estimate,
          session_id: "s1",
          error: nil
        },
        checkpoint: %{
          phase: :analyze,
          last_completed_phase: :analyze,
          status: :halted,
          reason: "fixture",
          session_id: "s1"
        }
      })

    :ok = Writer.record_feature_terminal(run_key, id, :halted, "fixture", [])
    me = self()

    runner = fn feat, notify ->
      send(me, {:runner_called, feat})
      notify.(feat.id, :done, nil)
      :ok
    end

    assert {:ok, pid} = Autonomous.resume(id, features: [], runner: runner, owner: me)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    assert_receive {:runner_called, feat}, 2_000
    assert %Issue.Link{number: 42} = feat.issue
  end

  describe "publish-only continue route" do
    defp park_publish_failure(run_key, id) do
      pf = {:publish_failed, :push_failed, %{branch: "b", remote: "origin", output: "stub"}}
      :ok = Writer.record_feature_terminal(run_key, id, :failed, pf)
      :ok = Writer.park_run(run_key, %{stopped_by: id, status: :failed, reason: pf})
    end

    test "the publisher receives the feature with its issue link" do
      {id, run_key} = open_issue_run(repo())
      park_publish_failure(run_key, id)
      me = self()

      publisher = fn feature, base ->
        send(me, {:publish, feature.issue, base})
        {:ok, "https://example/pr/#{feature.id}"}
      end

      assert {:ok, pid} = Autonomous.continue_run(publisher: publisher, owner: me)
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:publish, %Issue.Link{number: 42}, _base}, 2_000
      assert_receive {:run_complete, report}, 2_000
      assert report.done == [id]
    end

    test "a recorded pr_url skips the publisher entirely" do
      {id, run_key} = open_issue_run(repo())
      park_publish_failure(run_key, id)
      {_repo_id, run_id} = run_key
      assert :ok = Autonomous.record_pr(id, "https://example/pr/manual", run_id: run_id)

      assert {:ok, pid} = Autonomous.continue_run(owner: self())
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:run_complete, report}, 5_000
      assert report.done == [id]
    end

    test "a publish-failed issue feature parks the run, as any ad-hoc publish failure does today" do
      {id, run_key} = open_issue_run(repo())
      park_publish_failure(run_key, id)

      {:ok, detail} = Store.run(run_key)
      assert detail.run.state == :parked
      assert detail.run.stopped_by == id
    end
  end
end
