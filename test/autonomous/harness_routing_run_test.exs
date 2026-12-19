defmodule Autonomous.HarnessRoutingRunTest do
  # Feature 066, T021 / US1: a feature runs with each session on its routed harness. The stub
  # harness (test-only, provider `opencode` over FakeAcp) speaks `$speckit-<cmd>` and its own tool
  # words, so the prompt of every recorded session says which harness built it, and the model the
  # fake agent received says which description supplied it.
  use ExUnit.Case, async: false

  alias Autonomous.{FakeAcp, Feature, FeatureRunner, RunContext, Worktree}

  @clean_analyze ~s({"summary":"clean","findings":[]})
  @high_analyze ~s({"summary":"gaps","findings":[{"severity":"high","title":"plan.md missing"}]})

  defp turn(text, extra \\ []),
    do: [%{phase_artifacts: true}] ++ extra ++ [%{text: text}, %{usage: %{cost: 0.10}}]

  # Rules match on the prompt (first wins); both invocations get a rule, so the same scenario
  # serves a run on either harness.
  defp configure_acp(opts \\ []) do
    standard = [
      %{match: "clarify reviewer", steps: turn("Clarified: nothing open.")},
      %{
        match: "pull-request description",
        steps:
          turn(
            ~s|{"commit_message":"feat: built","pr_title":"Add ledger","pr_body":"## Summary\\n- built"}|
          )
      },
      %{match: "/speckit-analyze", steps: turn(Keyword.get(opts, :analyze, @clean_analyze))},
      %{match: "$speckit-analyze", steps: turn(Keyword.get(opts, :analyze, @clean_analyze))},
      %{match: "ready for human PR review", steps: turn("Done.\n\n## CONVERGE: READY")}
    ]

    FakeAcp.configure(%{
      sessions:
        Keyword.get(opts, :lead, []) ++
          [%{steps: turn("Phase completed."), stop_reason: "end_turn"}],
      rules: Keyword.get(opts, :rules, []) ++ standard
    })
  end

  setup do
    configure_acp()
    on_exit(&FakeAcp.reset/0)
    dry_run_repo()
    :ok
  end

  defp feature,
    do: %Feature{
      id: "001",
      number: 1,
      slug: "core-ledger",
      path: "docs/breakdown/001-core-ledger.md"
    }

  defp dry_run_repo do
    repo = Path.join(System.tmp_dir!(), "hr_run_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])

    prior = Application.get_env(:autonomous, :repo)
    Application.put_env(:autonomous, :repo, repo)

    on_exit(fn ->
      if prior,
        do: Application.put_env(:autonomous, :repo, prior),
        else: Application.delete_env(:autonomous, :repo)

      File.rm_rf(repo)
    end)

    repo
  end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  # A real worktree: the describe session runs only on a `:done` feature that has one. The
  # scaffold carries both integration directories (`.claude/skills`, the stub's `.stub/skills`).
  defp scaffolded_worktree do
    repo = Path.join(System.tmp_dir!(), "hr_wt_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "hr_wt_root_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")

    for dir <- [".claude/skills", ".stub/skills"] do
      File.mkdir_p!(Path.join(repo, dir))
      File.write!(Path.join([repo, dir, ".gitkeep"]), "")
    end

    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])

    on_exit(fn ->
      File.rm_rf(repo)
      File.rm_rf(root)
    end)

    {:ok, wt} = Worktree.create(feature(), repo: repo, worktree_root: root, base: "HEAD")
    wt
  end

  defp run(ctx, opts \\ []) do
    result =
      FeatureRunner.run(
        feature(),
        [notify: self(), run_context: Map.merge(%RunContext{auto_remediation: false}, ctx)] ++
          opts
      )

    assert result.status == :done, inspect(result)
    FakeAcp.received()
  end

  # `{name, session}` — the harness a session's prompt says it ran on.
  defp harness_of(%{"prompt" => prompt}) do
    cond do
      prompt =~ ~r/\$speckit-/ -> "stub"
      prompt =~ ~r{/speckit-} -> "claude"
      prompt =~ "shell and read_file" -> "stub"
      prompt =~ "Bash and Read" -> "claude"
      true -> nil
    end
  end

  defp session(received, match), do: Enum.find(received, &(&1["prompt"] =~ match))

  test "no run.harness: every session is the built-in harness, with its models (065 behaviour)" do
    received = run(%{})

    # specify, clarify, plan, tasks, analyze, implement, converge (a dry run has no describe)
    assert length(received) == 7
    refute Enum.any?(received, &(&1["prompt"] =~ "$speckit-"))
    assert session(received, "/speckit-implement")["model"] == "sonnet"
    assert session(received, "/speckit-plan")["model"] == "opus"
  end

  test "implement on the stub, the rest on the default: only implement changes dialect and model" do
    received = run(%{harness_routes: %{"implement" => "stub"}})

    impl = session(received, "$speckit-implement")
    assert impl["prompt"] =~ "$speckit-implement"
    assert impl["model"] == "stub-impl"
    # the headless rule travelled with the stub's own word for the shell tool
    assert impl["prompt"] =~ "the shell call, keep it below the time left"

    others = received -- [impl]
    assert length(others) == 6
    assert Enum.all?(others, &(harness_of(&1) in ["claude", nil]))
    refute Enum.any?(others, &(&1["prompt"] =~ "$speckit-"))
    assert session(received, "/speckit-plan")["model"] == "opus"
    assert session(received, "/speckit-tasks")["model"] == "sonnet"
  end

  test "describe on the stub: its session renders the stub's tool words and takes its default model" do
    received = run(%{harness_routes: %{"describe" => "stub"}}, worktree: scaffolded_worktree())

    assert length(received) == 8
    describe = session(received, "pull-request description")
    assert describe["prompt"] =~ "via the shell and read_file tools"
    assert describe["model"] == "fast"
    assert harness_of(session(received, "/speckit-plan")) == "claude"
  end

  test "analyze on the stub invokes its skill; a different default route never leaks into it" do
    received = run(%{harness_default: "claude", harness_routes: %{"analyze" => "stub"}})

    analyze = session(received, "$speckit-analyze")
    assert analyze["model"] == "deep"
    assert session(received, "/speckit-implement")["model"] == "sonnet"
  end

  test "auto-remediation sessions use their own key (stub); the analyze gate stays on the default" do
    # analyze always reports a High finding, so the loop runs its one corrective session and the
    # gate then escalates; the corrective session is the one under test.
    configure_acp(
      analyze: @high_analyze,
      rules: [%{match: "analyze auto-remediation loop", steps: turn("Fixed.")}]
    )

    result =
      FeatureRunner.run(feature(),
        notify: self(),
        run_context: %RunContext{
          auto_remediation: true,
          auto_remediation_attempt_limit: 1,
          harness_routes: %{"auto_remediation" => "stub"}
        }
      )

    assert result.status == :escalated
    received = FakeAcp.received()

    fix = session(received, "analyze auto-remediation loop")
    assert fix, "the auto-remediation session ran"
    assert fix["prompt"] =~ "`$speckit-*`"
    assert fix["prompt"] =~ "(read_file, write_file, edit_file, shell, search, find_files)"
    assert fix["model"] == "deep"

    analyze = received |> Enum.filter(&(&1["prompt"] =~ "/speckit-analyze")) |> hd()
    assert harness_of(analyze) == "claude"
    assert analyze["model"] == "opus"
  end

  test "a default route moves every session; a key route moves it back" do
    received =
      run(%{harness_default: "stub", harness_routes: %{"plan" => "claude"}},
        worktree: scaffolded_worktree()
      )

    plan = session(received, "/speckit-plan")
    assert plan["model"] == "opus"
    assert session(received, "$speckit-specify")["model"] == "fast"
    assert session(received, "$speckit-implement")["model"] == "stub-impl"
    assert session(received, "pull-request description")["model"] == "fast"
    refute Enum.any?(received -- [plan], &(&1["prompt"] =~ "/speckit-"))
  end

  test "the pre-phase remediation session takes the remediation key's harness" do
    result =
      FeatureRunner.run(feature(),
        notify: self(),
        start_phase: :plan,
        remediation_prompt: "fix the spec wording",
        run_context: %RunContext{
          auto_remediation: false,
          harness_routes: %{"remediation" => "stub"}
        }
      )

    assert result.status in [:done, :escalated, :halted, :failed]
    [first | _] = FakeAcp.received()
    assert first["prompt"] =~ "Remediation for feature"
    assert first["prompt"] =~ "fix the spec wording"
    # the remediation default is the routed harness's default for the target phase (plan)
    assert first["model"] == "deep"
  end
end
