defmodule Autonomous.LedgerLiteAcpDryRunTest do
  @moduledoc """
  065 SC-001 part 1: the real stack (facade → Coordinator → Worktree → FeatureRunner →
  phases → `Autonomous.Harness` → ACP) over the LedgerLite backlog, with the fake ACP agent
  standing in for `claude-agent-acp`. Terminal statuses are the pre-065 ones: a clean
  feature is `:done`, the seeded clarify trap is `:escalated` (run parked), and an
  `analyze` Critical that no corrective step clears is `:halted`.

  No CLI, no network, no spend. Real git, real worktrees under the system temp dir.
  """
  use ExUnit.Case, async: false

  alias Autonomous.FakeAcp

  @fixtures Path.expand("../fixtures/breakdown", __DIR__)

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  setup do
    prev =
      for k <- [:repo, :breakdown_dir, :worktree_root, :autonomous_root],
          do: {k, Application.get_env(:autonomous, k)}

    repo = Path.join(System.tmp_dir!(), "ll_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "ll_root_#{System.unique_integer([:positive])}")
    breakdown = Path.join(repo, "specs/autonomous/breakdown/core")
    File.mkdir_p!(breakdown)

    # The first two LedgerLite features: enough for "feature 1 done, feature 2 diverts".
    for f <- ~w(001-core-ledger.md 002-categories.md),
        do: File.cp!(Path.join(@fixtures, f), Path.join(breakdown, f))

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

    :ok
  end

  # What every session does unless a rule says otherwise: leave the phase's artifacts.
  @clean [%{phase_artifacts: true}, %{text: "done"}, %{usage: %{cost: 0.05}}]

  defp run_backlog do
    publisher = fn feature, _base -> {:ok, "https://example/pr/#{feature.id}"} end
    {:ok, pid} = Autonomous.run(publisher: publisher, owner: self())
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    assert_receive {:run_complete, report}, 60_000
    report
  end

  test "the clarify trap escalates feature 002 after 001 is done, and the run parks" do
    FakeAcp.configure(%{
      sessions: [%{steps: @clean, stop_reason: "end_turn"}],
      rules: [
        # The clarify reviewer for 002 leaves an open question for a human.
        %{
          match: "Feature under review: 002",
          steps: [
            %{
              write_file: %{
                path: "specs/002-categories/spec.md",
                content: "# Spec\n\n## NEEDS HUMAN\n\n- Which category limit applies?\n"
              }
            },
            %{text: "Needs a human."}
          ]
        },
        %{match: "clarify reviewer", steps: [%{text: "Clarified."}]},
        %{match: "/speckit-analyze", steps: [%{text: ~s({"summary":"ok","findings":[]})}]}
      ]
    })

    report = run_backlog()

    assert report.done == ["001"]
    assert report.escalated == ["002"]
    assert report.halted == []
    assert report.failed == []
  end

  test "an analyze Critical that the corrective steps do not clear halts feature 001" do
    FakeAcp.configure(%{
      sessions: [%{steps: @clean, stop_reason: "end_turn"}],
      rules: [
        # The auto-remediation prompt mentions /speckit-analyze, so it must match first.
        %{match: "analyze auto-remediation loop", steps: [%{text: "Fixed."}]},
        %{match: "clarify reviewer", steps: [%{text: "Clarified."}]},
        %{
          match: "/speckit-analyze",
          steps: [
            %{text: ~s({"summary":"blocked","findings":[{"severity":"critical","title":"bad"}]})}
          ]
        }
      ]
    })

    report = run_backlog()

    assert report.halted == ["001"]
    assert report.done == []
    assert report.escalated == []
  end

  test "with nothing wrong, both features finish :done" do
    FakeAcp.configure(%{
      sessions: [%{steps: @clean, stop_reason: "end_turn"}],
      rules: [
        %{match: "clarify reviewer", steps: [%{text: "Clarified."}]},
        %{match: "/speckit-analyze", steps: [%{text: ~s({"summary":"ok","findings":[]})}]}
      ]
    })

    report = run_backlog()

    assert Enum.sort(report.done) == ["001", "002"]
    assert report.escalated == [] and report.halted == [] and report.failed == []
  end
end
