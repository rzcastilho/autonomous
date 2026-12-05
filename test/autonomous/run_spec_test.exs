defmodule Autonomous.RunSpecTest do
  # async: false — swaps the global fake ACP provider, :autonomous
  # app env (repo/worktree_root), and the fixed-name Coordinator.
  #
  # StoreCase, not a plain Case: these tests drive real facade runs, which record
  # to the node-global store and park it when a drain ends on a non-`:done`
  # feature. Without per-test clearing, one test's parked run refuses every later
  # test's `run_spec/2` with `{:parked_run, …}`.
  use Autonomous.StoreCase, async: false

  alias Autonomous.{Coordinator, FakeAcp, Ledger, RepoIdentity, SingleSpec}

  # Fake ACP agent, scenario-selected per test (`FakeAcp.configure/1`) — no CLI, no spend,
  # drives every phase deterministically. Sessions leave the phase artifacts the gates read.
  @clean [%{phase_artifacts: true}, %{text: "Phase completed."}, %{usage: %{cost: 0.05}}]

  defp use_scenario(kind) do
    clarify =
      case kind do
        :escalate -> "Reviewed.\n\n## NEEDS HUMAN\nSomething is ambiguous."
        _ -> "Clarified: no ambiguity remains."
      end

    analyze =
      case kind do
        :halt -> ~s({"summary":"violation","findings":[{"severity":"critical","title":"bad"}]})
        _ -> ~s({"summary":"clean","findings":[]})
      end

    FakeAcp.configure(%{
      sessions: [%{steps: @clean, stop_reason: "end_turn"}],
      rules: [
        %{match: "clarify reviewer", steps: [%{text: clarify}]},
        %{match: "/speckit-analyze", steps: [%{text: analyze}]}
      ]
    })
  end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  # Base repo with the committed scaffold single-spec worktrees need — same
  # shape as facade_e2e_test.exs / worktree_test.exs's helpers.
  defp base_repo do
    repo = Path.join(System.tmp_dir!(), "rs_repo_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    git!(repo, ["remote", "add", "origin", "git@example.com:test/#{Path.basename(repo)}.git"])
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")
    File.mkdir_p!(Path.join(repo, ".claude/skills"))
    File.write!(Path.join(repo, ".claude/skills/.gitkeep"), "")
    File.write!(Path.join(repo, ".claude/settings.json"), "{}")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])
    on_exit(fn -> File.rm_rf(repo) end)
    repo
  end

  defp tmp_root do
    root = Path.join(System.tmp_dir!(), "rs_root_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(root) end)
    root
  end

  # Point the real single-feature run at a throwaway repo/autonomous_root,
  # exactly as a caller would via config — run/1 and run_spec/2 never take
  # these as per-call opts (matching the codebase-wide convention: only the
  # pure taken-id scan honors opts[:repo]/[:ad_hoc_dir]). :worktree_root is
  # the pre-012 legacy default (unused once a real %Layout{} resolves), kept
  # isolated too so nothing falls back to it by accident.
  defp point_config_at(repo, root) do
    prev =
      for k <- [:repo, :worktree_root, :autonomous_root],
          do: {k, Application.get_env(:autonomous, k)}

    Application.put_env(:autonomous, :repo, repo)
    Application.put_env(:autonomous, :worktree_root, root)
    Application.put_env(:autonomous, :autonomous_root, root)

    on_exit(fn ->
      for {k, v} <- prev do
        if v,
          do: Application.put_env(:autonomous, k, v),
          else: Application.delete_env(:autonomous, k)
      end
    end)
  end

  setup do
    use_scenario(:happy)
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  # ---- validation + wiring (US1) -------------------------------------------

  describe "run_spec/2 validation and wiring" do
    test "rejects a nil description with no side effect" do
      assert Autonomous.run_spec(nil) == {:error, :empty_description}
    end

    test "rejects an empty description" do
      assert Autonomous.run_spec("") == {:error, :empty_description}
    end

    test "rejects a whitespace-only description" do
      assert Autonomous.run_spec("   \n\t ") == {:error, :empty_description}
    end

    test "a valid description runs as a wave of one via an injected :runner" do
      me = self()

      runner = fn feature, notify ->
        send(me, {:started, feature.id, feature.slug})
        notify.(feature.id, :done, nil)
      end

      {:ok, pid} =
        Autonomous.run_spec("Add a health check endpoint",
          repo: "/no/such/repo/#{System.unique_integer([:positive])}",
          runner: runner,
          owner: me
        )

      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:started, "001", "add-a-health-check-endpoint"}, 2_000
      assert_receive {:run_complete, report}, 2_000
      assert report.done == ["001"]
    end

    test "auto-assigned id skips past existing ad-hoc ids and feature branches" do
      repo = base_repo()
      File.mkdir_p!(Path.join(repo, "specs/autonomous/ad-hoc"))

      File.write!(
        Path.join(repo, "specs/autonomous/ad-hoc/001-existing.md"),
        "# 001\n\n## Prerequisites\n\nNone\n"
      )

      git!(repo, ["branch", "feature/002-also-existing"])

      me = self()

      runner = fn feature, notify ->
        send(me, {:id, feature.id})
        notify.(feature.id, :done, nil)
      end

      {:ok, pid} =
        Autonomous.run_spec("A third feature", repo: repo, runner: runner, owner: me)

      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:id, "003"}, 2_000
      assert_receive {:run_complete, _report}, 2_000
    end
  end

  # ---- seed-writing runner, real worktree + fake CLI (US1, US2 containment/transcripts) ----

  describe "seed-writing runner (real worktree)" do
    test "happy path: seeds, commits onto the branch, removes the worktree, records durable transcripts in the store" do
      repo = base_repo()
      root = tmp_root()
      point_config_at(repo, root)

      # 019: every run publishes a PR unconditionally on :done — fake just the
      # publisher (network/`gh`) so this test stays focused on the real
      # worktree/FeatureRunner path it exists to exercise.
      publisher = fn feature, _base -> {:ok, "https://example/pr/#{feature.id}"} end

      {:ok, pid} =
        Autonomous.run_spec("Add a health check endpoint",
          owner: self(),
          publisher: publisher
        )

      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:run_complete, report}, 30_000
      assert report.done == ["001"]

      slug = SingleSpec.slug("Add a health check endpoint")
      {:ok, segment} = RepoIdentity.resolve(repo)
      worktree_path = Path.join([root, "worktrees", segment, "001-#{slug}"])
      seed_rel = "specs/autonomous/ad-hoc/001-#{slug}.md"

      # worktree removed on :done
      refute File.dir?(worktree_path)

      # containment: the seed never lands in the base repo's checked-out tree...
      refute File.regular?(Path.join(repo, seed_rel))

      # ...only on the feature branch, committed with the description in it
      {show, 0} = git!(repo, ["show", "feature/001-#{slug}:#{seed_rel}"])
      assert show =~ "Add a health check endpoint"
      assert show =~ "## Prerequisites"
      assert show =~ "None"

      # durable transcripts survive teardown, retrievable from the store by
      # feature + phase attempt — never from the (removed) worktree (018).
      {:ok, [%{run_id: run_id} | _]} = Autonomous.run_history(repo: repo, limit: 1)
      {:ok, detail} = Autonomous.run_detail(run_id, repo: repo)
      [feature_detail] = detail.features
      specify_attempt = Enum.find(feature_detail.phase_attempts, &(&1.phase == :specify))
      assert specify_attempt
      assert {:ok, %{body: body}} = Autonomous.transcript(specify_attempt.transcript_ref)
      assert is_binary(body)
    end

    test "seed-write failure fails the feature and keeps the worktree (never runs the pipeline)" do
      repo = base_repo()
      # Shadow the seed's parent directory with a plain file so mkdir_p for
      # specs/autonomous/ad-hoc fails inside the worktree — a real, unmocked
      # failure.
      File.write!(Path.join(repo, "specs"), "not a directory")
      git!(repo, ["add", "-A"])
      git!(repo, ["commit", "-q", "-m", "shadow specs"])
      root = tmp_root()
      point_config_at(repo, root)

      {:ok, pid} = Autonomous.run_spec("Trigger seed failure", owner: self())
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:run_complete, report}, 10_000
      assert report.failed == ["001"]

      slug = SingleSpec.slug("Trigger seed failure")
      {:ok, segment} = RepoIdentity.resolve(repo)
      # the worktree exists but was never touched by FeatureRunner (kept, not removed)
      assert File.dir?(Path.join([root, "worktrees", segment, "001-#{slug}"]))
    end
  end

  # ---- guarantees preserved (US2) ------------------------------------------

  describe "guarantees preserved" do
    test "clarify escalation: the feature escalates and its worktree is kept" do
      use_scenario(:escalate)
      repo = base_repo()
      root = tmp_root()
      point_config_at(repo, root)

      {:ok, pid} = Autonomous.run_spec("An ambiguous feature", owner: self())
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:run_complete, report}, 30_000
      assert report.escalated == ["001"]

      slug = SingleSpec.slug("An ambiguous feature")
      {:ok, segment} = RepoIdentity.resolve(repo)
      assert File.dir?(Path.join([root, "worktrees", segment, "001-#{slug}"]))
    end

    test "analyze halt: the feature halts and its worktree is kept" do
      use_scenario(:halt)
      repo = base_repo()
      root = tmp_root()
      point_config_at(repo, root)

      {:ok, pid} = Autonomous.run_spec("A non-compliant feature", owner: self())
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:run_complete, report}, 30_000
      assert report.halted == ["001"]

      slug = SingleSpec.slug("A non-compliant feature")
      {:ok, segment} = RepoIdentity.resolve(repo)
      assert File.dir?(Path.join([root, "worktrees", segment, "001-#{slug}"]))
    end

    test "039: prior spend never blocks a single-spec feature's release" do
      {:ok, ledger} = Ledger.start_link(name: nil)
      Ledger.record(ledger, nil, 10_000.0)

      {:ok, feature} = SingleSpec.build("Anything at all", [])
      me = self()

      runner = fn f, notify ->
        send(me, {:started, f.id})
        notify.(f.id, :done, nil)
      end

      {:ok, pid} =
        Coordinator.start_link(
          features: [feature],
          ledger: ledger,
          runner: runner,
          owner: me,
          name: nil
        )

      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:run_complete, report}, 2_000
      assert_received {:started, _}
      assert report.done == [feature.id]
      assert report.spend == 10_000.0
      refute Map.has_key?(report, :breaker_tripped)
    end
  end

  # ---- stacked PR workflow (US3) --------------------------------------------
  # 019: every run is a stacked sequential run — one feature at a time,
  # branching from the previous completed feature's branch and publishing a
  # PR against it. This used to be an opt-in toggle (`pr_workflow: true`);
  # now it is simply how every run works, and `:pr_workflow` itself is a
  # retired option refused at preflight (`retired_settings_test.exs`).

  describe "stacked PR workflow" do
    test "run_spec/2 stacks the single feature and opens one PR" do
      me = self()

      executor = fn feature, base, notify ->
        send(me, {:built, feature.id, base})
        notify.(feature.id, :done, nil)
        :ok
      end

      publisher = fn feature, base ->
        send(me, {:pr, feature.id, base})
        {:ok, "https://example/pr/#{feature.id}"}
      end

      {:ok, pid} =
        Autonomous.run_spec("Ship this feature",
          repo: "/no/such/repo/#{System.unique_integer([:positive])}",
          executor: executor,
          publisher: publisher,
          owner: me
        )

      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:built, "001", "main"}, 2_000
      assert_receive {:pr, "001", "main"}, 2_000
      assert_receive {:run_complete, report}, 2_000
      assert report.done == ["001"]
    end

    test "run_spec/2 refuses to start when the target preflight fails" do
      bare = Path.join(System.tmp_dir!(), "rs_bare_#{System.unique_integer([:positive])}")
      File.mkdir_p!(bare)
      prev = Application.get_env(:autonomous, :repo)
      Application.put_env(:autonomous, :repo, bare)

      on_exit(fn ->
        File.rm_rf(bare)

        if prev,
          do: Application.put_env(:autonomous, :repo, prev),
          else: Application.delete_env(:autonomous, :repo)
      end)

      assert {:error, {:preflight, _problems}} =
               Autonomous.run_spec("Ship this feature")
    end
  end
end
