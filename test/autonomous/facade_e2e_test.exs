defmodule Autonomous.FacadeE2ETest do
  # async: false — swaps the global fake ACP provider + app env; runs the real stack end-to-end.
  use ExUnit.Case, async: false

  # Offline end-to-end: facade run/0 -> load_backlog -> Coordinator ->
  # default_runner -> Worktree -> FeatureRunner -> FeatureAgent -> phases via the fake
  # ACP agent. No CLI, no spend.
  alias Autonomous.{FakeAcp, RepoIdentity}

  # What every session does unless a rule says otherwise: leave the phase's artifacts.
  @clean [%{phase_artifacts: true}, %{text: "done"}, %{usage: %{cost: 0.05}}]

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp add_origin!(repo),
    do: git!(repo, ["remote", "add", "origin", "git@example.com:test/#{Path.basename(repo)}.git"])

  setup do
    prev =
      for k <- [:repo, :breakdown_dir, :worktree_root, :autonomous_root],
          do: {k, Application.get_env(:autonomous, k)}

    FakeAcp.configure(%{
      sessions: [%{steps: @clean, stop_reason: "end_turn"}],
      rules: [
        %{match: "clarify reviewer", steps: [%{text: "Clarified."}]},
        %{match: "/speckit-analyze", steps: [%{text: ~s({"summary":"ok","findings":[]})}]}
      ]
    })

    repo = Path.join(System.tmp_dir!(), "e2e_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "e2e_root_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(repo, "specs/autonomous/breakdown/core"))

    File.write!(
      Path.join(repo, "specs/autonomous/breakdown/core/001-core.md"),
      "# 001\n\n## Prerequisites\n\nNone\n"
    )

    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")
    File.mkdir_p!(Path.join(repo, ".claude/skills"))
    File.write!(Path.join(repo, ".claude/skills/.gitkeep"), "")
    File.write!(Path.join(repo, ".claude/settings.json"), "{}")
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    add_origin!(repo)
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])

    Application.put_env(:autonomous, :repo, repo)
    Application.put_env(:autonomous, :breakdown_dir, "docs/breakdown")
    Application.put_env(:autonomous, :worktree_root, root)
    Application.put_env(:autonomous, :autonomous_root, root)

    on_exit(fn ->
      FakeAcp.reset()

      for {k, v} <- prev do
        if v,
          do: Application.put_env(:autonomous, k, v),
          else: Application.delete_env(:autonomous, k)
      end

      File.rm_rf(repo)
      File.rm_rf(root)
    end)

    %{repo: repo, root: root}
  end

  test "run/0 drives a real one-feature backlog to :done end-to-end (offline)", %{
    repo: repo,
    root: root
  } do
    # 019: every run publishes a PR unconditionally on :done — fake just the
    # publisher (network/`gh`) so this test stays focused on the real
    # worktree/FeatureRunner path it exists to exercise.
    publisher = fn feature, _base -> {:ok, "https://example/pr/#{feature.id}"} end
    {:ok, pid} = Autonomous.run(publisher: publisher)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    assert_receive {:run_complete, report}, 30_000
    assert report.done == ["001"]

    {:ok, segment} = RepoIdentity.resolve(repo)
    # worktree removed on :done
    refute File.dir?(Path.join([root, "worktrees", segment, "001-core"]))
  end

  test "a repo missing the committed .specify/.claude scaffold refuses the whole run at preflight" do
    # 019: TargetPreflight.verify's pack/remote preflight is unconditional (FR-003),
    # and its scaffold check is a strict superset of Worktree.create's own
    # (.specify, .claude/skills, .claude/settings.json, plus the contract-6
    # pack marker + a customized, committed constitution). So a repo this
    # bare can no longer reach Worktree.create at all — the whole run is
    # refused up front instead of failing one feature mid-run.
    bare = Path.join(System.tmp_dir!(), "e2e_bare_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(bare, "specs/autonomous/breakdown/core"))

    File.write!(
      Path.join(bare, "specs/autonomous/breakdown/core/001-core.md"),
      "# 001\n\n## Prerequisites\n\nNone\n"
    )

    git!(bare, ["init", "-q", "-b", "main"])
    git!(bare, ["config", "user.email", "t@e.com"])
    git!(bare, ["config", "user.name", "T"])
    add_origin!(bare)
    git!(bare, ["add", "-A"])
    git!(bare, ["commit", "-q", "-m", "base"])
    Application.put_env(:autonomous, :repo, bare)
    on_exit(fn -> File.rm_rf(bare) end)

    assert {:error, {:preflight, problems}} = Autonomous.run(owner: self())

    assert Enum.any?(
             problems,
             &match?({:harness_integration_missing, "claude", ".claude/skills", _}, &1)
           )
  end
end
