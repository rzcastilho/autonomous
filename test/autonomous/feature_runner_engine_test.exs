defmodule Autonomous.FeatureRunnerEngineTest do
  # Feature 046: the end-of-phase container-engine sweep seam in FeatureRunner.
  # async: false — swaps the global fake ACP provider.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Autonomous.{FakeAcp, Feature, FeatureRunner, RunContext, StubEngineCli, Worktree}

  # Minimal fake ACP agent: every phase succeeds (leaving its artifacts), with a scenario
  # switch for the clarify escalation.
  @clean [%{phase_artifacts: true}, %{text: "Phase completed."}, %{usage: %{cost: 0.10}}]

  defp use_scenario(kind) do
    clarify =
      case kind do
        :escalate -> "Reviewed.\n\n## NEEDS HUMAN\nProration semantics unspecified."
        _ -> "Clarified: all ambiguities resolved."
      end

    FakeAcp.configure(%{
      sessions: [%{steps: @clean, stop_reason: "end_turn"}],
      rules: [
        %{match: "clarify reviewer", steps: [%{text: clarify}]},
        %{
          match: "pull-request description",
          steps: [
            %{
              text:
                ~s|{"commit_message":"feat(001): built","pr_title":"Add","pr_body":"## Summary\\n- built"}|
            }
          ]
        },
        %{match: "/speckit-analyze", steps: [%{text: ~s({"summary":"clean","findings":[]})}]},
        %{
          match: "ready for human PR review",
          steps: [%{text: "Tests green, committed.\n\n## CONVERGE: READY"}]
        }
      ]
    })
  end

  setup do
    use_scenario(:happy)
    on_exit(&FakeAcp.reset/0)

    id = "fr-engine-#{System.unique_integer([:positive])}"
    test = self()

    :telemetry.attach(
      id,
      [:speckit, :engine, :cleanup],
      fn _e, _m, meta, _ -> send(test, {:cleanup, meta.phase, meta.result}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  defp feature,
    do: %Feature{
      id: "001",
      number: 1,
      slug: "core-ledger",
      path: "docs/breakdown/001-core-ledger.md"
    }

  defp loop_off, do: %RunContext{auto_remediation: false}

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp scaffolded_worktree do
    repo = Path.join(System.tmp_dir!(), "fre_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "fre_root_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")
    File.mkdir_p!(Path.join(repo, ".claude/skills"))
    File.write!(Path.join(repo, ".claude/skills/.gitkeep"), "")
    File.write!(Path.join(repo, ".claude/settings.json"), "{}")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])

    on_exit(fn ->
      File.rm_rf(repo)
      File.rm_rf(root)
    end)

    {:ok, wt} = Worktree.create(feature(), repo: repo, worktree_root: root, base: "HEAD")
    wt
  end

  defp empty(["ps", "-aq"]), do: {:ok, ""}
  defp empty(["rm" | _]), do: {:ok, ""}
  defp empty(["network", "prune" | _]), do: {:ok, ""}
  defp empty(["volume", "prune" | _]), do: {:ok, ""}
  defp empty(["network", "ls" | _]), do: {:ok, ""}
  defp empty(["volume", "ls" | _]), do: {:ok, ""}

  defp engine(cli), do: [advertised?: true, cli: cli]

  defp drain_cleanups(acc \\ []) do
    receive do
      {:cleanup, phase, result} -> drain_cleanups([{phase, result} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  @phases [:specify, :clarify, :plan, :tasks, :analyze, :implement, :converge]

  test "one cleanup per phase boundary, :implement once, plus remediation and describe" do
    cli = StubEngineCli.new(&empty/1)
    wt = scaffolded_worktree()

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        run_context: loop_off(),
        remediation_prompt: "Fix the thing.",
        engine: engine(cli)
      )

    assert result.status == :done

    assert drain_cleanups() ==
             Enum.map([:remediation | @phases] ++ [:describe], &{&1, :clean})
  end

  test "a gate divert still sweeps the phase that diverted" do
    use_scenario(:escalate)
    cli = StubEngineCli.new(&empty/1)

    result =
      FeatureRunner.run(feature(),
        worktree: scaffolded_worktree(),
        notify: self(),
        engine: engine(cli)
      )

    assert result.status == :escalated
    assert drain_cleanups() == [specify: :clean, clarify: :clean]
  end

  test "a failed phase (session death) still sweeps and the run still terminates" do
    cli = StubEngineCli.new(&empty/1)
    # no worktree artifacts: a dry run against a bare repo fails an artifact gate (text-only
    # sessions, so nothing is written outside a worktree)
    FakeAcp.configure([%{steps: [%{text: "Phase completed."}], stop_reason: "end_turn"}])

    result =
      FeatureRunner.run(feature(), phase_timeout: 200, notify: self(), engine: engine(cli))

    assert result.status in [:failed, :done]
    assert [{:specify, _} | _] = drain_cleanups()
  end

  @tag capture_log: true
  test "the phase outcome is identical with clean, residue and crashed cleanup" do
    clean = StubEngineCli.new(&empty/1)

    residue =
      StubEngineCli.new(fn
        ["volume", "ls" | _] -> {:ok, "v1\n"}
        args -> empty(args)
      end)

    crashed = StubEngineCli.new(fn _ -> raise "boom" end)

    outcomes =
      for cli <- [clean, residue, crashed] do
        result =
          FeatureRunner.run(feature(),
            worktree: scaffolded_worktree(),
            notify: self(),
            run_context: loop_off(),
            engine: engine(cli)
          )

        {result.status, result.reason, result.cost_total}
      end

    assert [same, same, same] = outcomes
    assert {:done, _, _} = same
  end

  test "residue is logged at error level with the phase and never changes the result" do
    residue =
      StubEngineCli.new(fn
        ["volume", "ls" | _] -> {:ok, "v1\n"}
        a -> empty(a)
      end)

    log =
      capture_log(fn ->
        result =
          FeatureRunner.run(feature(),
            worktree: scaffolded_worktree(),
            notify: self(),
            run_context: loop_off(),
            engine: engine(residue)
          )

        assert result.status == :done
      end)

    assert log =~ "cleanup after feature 001 (specify) left 0 containers, 0 networks, 1 volumes"
    assert log =~ "(describe)"
  end

  test "advertised?: false and the default suite make zero cleanup calls" do
    cli = StubEngineCli.new(&empty/1)

    FeatureRunner.run(feature(),
      worktree: scaffolded_worktree(),
      notify: self(),
      run_context: loop_off(),
      engine: [advertised?: false, cli: cli]
    )

    assert [] = StubEngineCli.calls(cli)
    assert [] = drain_cleanups()

    # no :engine option at all, no AUTONOMOUS_CONTAINER_ENGINE in the test env
    FeatureRunner.run(feature(),
      worktree: scaffolded_worktree(),
      notify: self(),
      run_context: loop_off()
    )

    assert [] = drain_cleanups()
  end
end
