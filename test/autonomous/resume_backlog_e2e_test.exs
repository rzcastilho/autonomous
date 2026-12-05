defmodule Autonomous.ResumeBacklogE2ETest do
  # async: false — swaps the global fake ACP provider + app env; runs the real stack end-to-end
  # (mirrors facade_e2e_test.exs's conventions).
  #
  # 016 T037 / quickstart.md S6: reproduces the exact `../quickpoll` failure
  # from the spec's "Context" section — resuming a diverted first feature in a
  # three-feature chained backlog used to erase the record of the other two
  # (`Done: 1` instead of `Done: 3`). Proves it fixed end-to-end, not just at
  # the seam level (resume_scope_test.exs covers the seam level with a fake
  # runner; this drives a real Coordinator/FeatureRunner/Worktree stack against
  # an offline fake SDK).
  use ExUnit.Case, async: false

  @moduletag :integration

  alias Autonomous.FakeAcp

  # Offline end-to-end fake ACP agent: leaves the real artifacts a phase would produce and
  # gates `:analyze` on a scenario the test swaps between the initial run (which must halt)
  # and the resume (which must succeed): `FakeAcp.configure/1` is re-called before resume.
  @clean [%{phase_artifacts: true}, %{text: "done"}, %{usage: %{cost: 0.05}}]

  defp scenario(analyze_text) do
    %{
      sessions: [%{steps: @clean, stop_reason: "end_turn"}],
      rules: [
        %{match: "clarify reviewer", steps: [%{text: "Clarified."}]},
        %{match: "/speckit-analyze", steps: [%{text: analyze_text}]}
      ]
    }
  end

  @blocked ~s({"summary":"blocked","findings":[{"severity":"critical","title":"bad"}]})
  @cleared ~s({"summary":"ok","findings":[]})

  # 019: every :done feature publishes a PR; fake only the publisher (network/`gh`).
  defp publisher, do: fn feature, _base -> {:ok, "https://example/pr/#{feature.id}"} end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp add_origin!(repo),
    do: git!(repo, ["remote", "add", "origin", "git@example.com:test/#{Path.basename(repo)}.git"])

  defp breakdown_file(repo, id, prereq_line) do
    File.write!(
      Path.join(repo, "specs/autonomous/breakdown/core/#{id}-core.md"),
      "# #{id}\n\n## Prerequisites\n\n#{prereq_line}\n"
    )
  end

  setup do
    prev =
      for k <- [:repo, :breakdown_dir, :worktree_root, :autonomous_root],
          do: {k, Application.get_env(:autonomous, k)}

    FakeAcp.configure(scenario(@blocked))

    repo = Path.join(System.tmp_dir!(), "e2e_backlog_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "e2e_backlog_root_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(repo, "specs/autonomous/breakdown/core"))

    breakdown_file(repo, "001", "None")
    breakdown_file(repo, "002", "- 001 Core")
    breakdown_file(repo, "003", "- 002 Core")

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

  test "a resume after a gate divert continues the whole three-feature backlog to :done, not just the resumed feature" do
    {:ok, pid} = Autonomous.run(owner: self(), publisher: publisher())
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    # First run: 001 diverts at analyze (critical finding); 002/003 never
    # start (blocked on 001, per Release's dependency gate). Pre-016 this
    # already matched — the divert itself isn't the defect, resuming past it
    # while keeping 002/003 in the record is.
    assert_receive {:run_complete, first_report}, 30_000
    assert first_report.halted == ["001"]
    assert first_report.done == []

    # The store's run record still names all three going into the resume —
    # this is the exact defect surface: a pre-016 resume/2 would collapse
    # this to one (018: the record is `run_detail/1`, not a JSON manifest).
    # A diverted run is parked, not in flight (so `current_run_id/0` is nil here).
    {:ok, %{run_id: run_id}} =
      Autonomous.Store.parked_run(Autonomous.RepoIdentity.partition(Autonomous.Config.repo()))

    {:ok, detail} = Autonomous.run_detail(run_id)
    assert Enum.sort(Enum.map(detail.features, & &1.feature_id)) == ["001", "002", "003"]

    # Operator fix: the condition that produced the critical finding is
    # resolved before the resume — mirrors a real remediation.
    FakeAcp.configure(scenario(@cleared))

    me = self()
    # A parked run resumes through continue_run/1 (it re-runs the stopping feature, 001, at its
    # checkpoint through the same machinery resume/2 uses).
    assert {:ok, resumed_pid} = Autonomous.continue_run(owner: me, publisher: publisher())
    on_exit(fn -> if Process.alive?(resumed_pid), do: GenServer.stop(resumed_pid) end)

    assert_receive {:run_complete, final_report}, 30_000
    assert Enum.sort(final_report.done) == ["001", "002", "003"]
    assert final_report.halted == []
  end
end
