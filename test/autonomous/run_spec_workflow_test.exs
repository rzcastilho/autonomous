defmodule Autonomous.RunSpecWorkflowTest do
  # Feature 070 (T021): the `workflow:` option of `run_spec/2` and its refusals.
  # async: false — node-global store, app env (:repo) and the fixed-name Coordinator.
  use Autonomous.StoreCase, async: false

  alias Autonomous.{Issue, Report, RepoIdentity}

  @target %{host: "example.com", owner: "test", repo: "ledger"}

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  setup do
    repo = Path.join(System.tmp_dir!(), "rsw_repo_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    git!(repo, ["remote", "add", "origin", "git@example.com:test/ledger.git"])
    File.write!(Path.join(repo, "README.md"), "x\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])

    prior = Application.fetch_env(:autonomous, :repo)
    Application.put_env(:autonomous, :repo, repo)

    on_exit(fn ->
      File.rm_rf(repo)

      case prior do
        {:ok, v} -> Application.put_env(:autonomous, :repo, v)
        :error -> Application.delete_env(:autonomous, :repo)
      end
    end)

    %{repo: repo}
  end

  # A runner that reports the released feature and finishes it at once.
  defp runner(me) do
    fn feature, notify ->
      send(me, {:released, feature})
      notify.(feature.id, :done, :done)
      :ok
    end
  end

  defp opts(repo, extra),
    do: Keyword.merge([repo: repo, runner: runner(self()), owner: self()], extra)

  defp released(description, opts) do
    assert {:ok, coordinator} = Autonomous.run_spec(description, opts)
    ref = Process.monitor(coordinator)
    assert_receive {:released, feature}, 5_000
    assert_receive {:run_complete, _report}, 5_000
    GenServer.stop(coordinator)
    assert_receive {:DOWN, ^ref, _, _, _}, 5_000
    feature
  end

  defp assert_nothing_created(repo) do
    {branches, 0} = System.cmd("git", ["-C", repo, "branch", "--list", "feature/*"])
    assert String.trim(branches) == ""
    assert {:ok, []} = Autonomous.Store.Query.runs(RepoIdentity.partition(repo))
  end

  # Runs list newest first.
  defp latest_run(repo) do
    repo_id = RepoIdentity.partition(repo)
    {:ok, [run | _]} = Autonomous.Store.Query.runs(repo_id)
    {:ok, detail} = Autonomous.Store.run({repo_id, run.run_id})
    detail
  end

  describe "starting (FR-002)" do
    test ":bugfix and \"bugfix\" start a bugfix feature", %{repo: repo} do
      for value <- [:bugfix, "bugfix"] do
        feature = released("Login times out", opts(repo, workflow: value))
        assert feature.workflow == :bugfix
      end
    end

    test "absent and :sdd are the same spec-driven feature", %{repo: repo} do
      plain = released("Add CSV export", opts(repo, []))
      explicit = released("Add CSV export", opts(repo, workflow: :sdd))

      assert plain.workflow == :sdd
      assert Map.drop(plain, [:created_at]) == Map.drop(explicit, [:created_at])
    end

    test "from an issue", %{repo: repo} do
      issue = %Issue{
        number: 42,
        title: "Login times out",
        body: "After 30 s.\n",
        labels: [],
        url: "https://example.com/test/ledger/issues/42"
      }

      feature =
        released(
          nil,
          opts(repo,
            workflow: :bugfix,
            issue: 42,
            target_repo: @target,
            issue_reader: fn _, _ -> {:ok, issue, "main"} end,
            pr_state: fn _ -> flunk("no earlier run") end
          )
        )

      assert feature.workflow == :bugfix
      assert feature.issue.number == 42
    end
  end

  describe "bugfix_max_attempts: (FR-022)" do
    test "a value outside 1..5 is refused like the other run limits", %{repo: repo} do
      for bad <- [0, 6, "2", 1.5] do
        assert Autonomous.run_spec(
                 "x",
                 opts(repo, workflow: :bugfix, bugfix_max_attempts: bad)
               ) == {:error, {:preflight, [{:invalid_bugfix_max_attempts, bad}]}}
      end

      assert_nothing_created(repo)

      assert Report.format_reason({:preflight, [{:invalid_bugfix_max_attempts, 6}]}) =~
               "1 to 5"
    end

    test "the limit and its source are recorded on the run", %{repo: repo} do
      for {extra, value, source} <- [
            {[bugfix_max_attempts: 3], 3, "run_option"},
            {[], 2, "default"}
          ] do
        released("Login times out #{value}", opts(repo, [workflow: :bugfix] ++ extra))

        detail = latest_run(repo)

        assert detail.settings["bugfix_max_attempts"] == value
        assert detail.sources["bugfix_max_attempts"] == source
      end
    end

    test "a spec-driven run records neither", %{repo: repo} do
      released("Add CSV export", opts(repo, []))

      detail = latest_run(repo)

      refute Map.has_key?(detail.settings, "bugfix_max_attempts")
      refute Map.has_key?(detail.sources, "bugfix_max_attempts")
    end
  end

  describe "refusals create nothing" do
    test "an unknown workflow", %{repo: repo} do
      for bad <- [:spec, "bug", 1] do
        assert Autonomous.run_spec("x", opts(repo, workflow: bad)) ==
                 {:error, {:invalid_workflow, bad}}
      end

      assert_nothing_created(repo)
    end

    test "run/1, continue_run/1, resume/2 and resume_run/1 refuse the option", %{repo: repo} do
      refusal = {:error, {:unsupported_option, :workflow}}

      assert Autonomous.run(opts(repo, workflow: :bugfix)) == refusal
      assert Autonomous.continue_run(workflow: :bugfix) == refusal
      assert Autonomous.resume("001", workflow: :bugfix) == refusal
      assert Autonomous.resume_run(workflow: :bugfix) == refusal
      assert_nothing_created(repo)
    end

    test "are rendered in plain words" do
      assert Report.format_reason({:invalid_workflow, "bug"}) ==
               ~s|unknown workflow "bug" (expected sdd or bugfix)|

      assert Report.format_reason({:unsupported_option, :workflow}) =~ "workflow"
    end
  end
end
