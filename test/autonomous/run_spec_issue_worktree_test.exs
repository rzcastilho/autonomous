defmodule Autonomous.RunSpecIssueWorktreeTest do
  # async: false — swaps the global fake ACP provider and :autonomous app
  # env and drives the fixed-name Coordinator (mirrors run_spec_attachments_test).
  use Autonomous.StoreCase, async: false

  alias Autonomous.{FakeAcp, Issue, SingleSpec}

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp base_repo do
    repo = Path.join(System.tmp_dir!(), "rsiw_repo_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    git!(repo, ["remote", "add", "origin", "git@example.com:test/ledger.git"])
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

  setup do
    FakeAcp.configure(%{
      sessions: [
        %{
          steps: [
            %{phase_artifacts: true},
            %{text: "Phase completed."},
            %{usage: %{cost: 0.05}}
          ],
          stop_reason: "end_turn"
        }
      ],
      rules: [
        %{match: "clarify reviewer", steps: [%{text: "Clarified: no ambiguity remains."}]},
        %{match: "/speckit-analyze", steps: [%{text: ~s({"summary":"clean","findings":[]})}]}
      ]
    })

    prev =
      for k <- [:repo, :worktree_root, :autonomous_root],
          do: {k, Application.get_env(:autonomous, k)}

    repo = base_repo()
    root = Path.join(System.tmp_dir!(), "rsiw_root_#{System.unique_integer([:positive])}")
    Application.put_env(:autonomous, :repo, repo)
    Application.put_env(:autonomous, :worktree_root, root)
    Application.put_env(:autonomous, :autonomous_root, root)

    on_exit(fn ->
      File.rm_rf(root)

      for {k, v} <- prev do
        if v,
          do: Application.put_env(:autonomous, k, v),
          else: Application.delete_env(:autonomous, k)
      end

      FakeAcp.reset()
    end)

    {:ok, repo: repo}
  end

  test "the seed in the worktree is the issue, then the operator notes; PR carries Closes #N",
       %{repo: repo} do
    issue = %Issue{
      number: 42,
      title: "Add CSV export",
      body: "Export the ledger as CSV.\n",
      labels: ["feature"],
      url: "https://example.com/test/ledger/issues/42"
    }

    me = self()

    publisher = fn feature, base ->
      send(me, {:pr, Autonomous.PrText.build(feature, base, %{spec_label: "001"})})
      {:ok, "https://example/pr/#{feature.id}"}
    end

    assert {:ok, pid} =
             Autonomous.run_spec("only the monthly view",
               repo: repo,
               issue: 42,
               target_repo: %{host: "example.com", owner: "test", repo: "ledger"},
               issue_reader: fn _target, 42 -> {:ok, issue, "main"} end,
               pr_state: fn _ -> flunk("no earlier run") end,
               owner: me,
               publisher: publisher
             )

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    assert_receive {:run_complete, report}, 30_000
    assert report.done == ["001"]

    assert_received {:pr, {_title, body}}
    assert String.ends_with?(body, "\n\nCloses #42")

    branch = "feature/001-#{SingleSpec.slug("Add CSV export")}"
    {files, 0} = System.cmd("git", ["-C", repo, "ls-tree", "-r", "--name-only", branch])

    seed_path =
      files
      |> String.split("\n", trim: true)
      |> Enum.find(&String.contains?(&1, "001-add-csv-export.md"))

    assert seed_path, "seed file not on the feature branch: #{files}"

    {seed, 0} = System.cmd("git", ["-C", repo, "show", "#{branch}:#{seed_path}"])
    assert seed =~ "Title: Add CSV export"
    assert seed =~ "Export the ledger as CSV."
    assert seed =~ "## Operator notes"
    assert seed =~ "only the monthly view"

    assert :binary.match(seed, "## Issue #42") < :binary.match(seed, "## Operator notes")
  end
end
