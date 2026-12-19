defmodule Autonomous.FeatureRunnerDeadlineTest do
  @moduledoc """
  Feature 071 (T024): a session cut at its deadline ends the feature with
  `{:deadline_exceeded, where, d}`, end to end through `FeatureRunner` with the fake agent.
  Status and the number of sessions are what they were before 071 (FR-011); only the reason
  term names the deadline and the command still running.
  """
  # async: false — installs the global fake ACP provider config; node-global store.
  use Autonomous.StoreCase, async: false

  import ExUnit.CaptureLog

  alias Autonomous.{BugDir, FakeAcp, Feature, FeatureRunner, Ledger, Worktree}

  @fixtures Path.expand("../fixtures/bug_reports", __DIR__)
  @deadline_ms 3_000
  @clean_analyze ~s({"summary":"clean","findings":[]})
  @analyze_high ~s({"summary":"gaps","findings":[{"severity":"high","title":"plan.md missing"}]})

  setup do
    prior = Application.fetch_env(:autonomous, :phase_timeout)
    Application.put_env(:autonomous, :phase_timeout, @deadline_ms)

    on_exit(fn ->
      FakeAcp.reset()

      case prior do
        {:ok, v} -> Application.put_env(:autonomous, :phase_timeout, v)
        :error -> Application.delete_env(:autonomous, :phase_timeout)
      end
    end)

    :ok
  end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp scaffold_repo do
    repo = Path.join(System.tmp_dir!(), "frd_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "frd_root_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")
    File.mkdir_p!(Path.join(repo, ".claude/skills"))
    File.write!(Path.join(repo, ".claude/skills/.gitkeep"), "")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.write!(Path.join(repo, "lib/login.ex"), "old\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])

    on_exit(fn ->
      File.rm_rf(repo)
      File.rm_rf(root)
    end)

    {repo, root}
  end

  defp run(feature, worktree, opts) do
    ledger = start_supervised!({Ledger, name: nil}, id: make_ref())

    capture_log(fn ->
      send(
        self(),
        {:result,
         FeatureRunner.run(
           feature,
           Keyword.merge(
             [worktree: worktree, ledger: ledger, stack_base: "main", notify: self()],
             opts
           )
         )}
      )
    end)

    assert_received {:result, result}
    result
  end

  defp turn(steps), do: steps ++ [%{text: "done"}, %{usage: %{cost: 0.10}}]
  defp phase_turn(text), do: turn([%{phase_artifacts: true}, %{text: text}])

  defp prompts_matching(fragment),
    do: Enum.count(FakeAcp.prompts(), &String.contains?(&1, fragment))

  # ---- spec-driven -----------------------------------------------------------

  describe "a spec-driven phase" do
    setup do
      {repo, root} = scaffold_repo()

      feature = %Feature{
        id: "001",
        number: 1,
        slug: "core-ledger",
        path: "docs/breakdown/001-core-ledger.md"
      }

      {:ok, worktree} = Worktree.create(feature, repo: repo, worktree_root: root, base: "HEAD")
      %{feature: feature, worktree: worktree}
    end

    test "plan cut with no call open names the deadline and no command", ctx do
      FakeAcp.configure(%{
        sessions: [%{steps: phase_turn("ok"), stop_reason: "end_turn"}],
        rules: [%{match: "/speckit-plan", steps: [%{text: "thinking"}], stall: true}]
      })

      result = run(ctx.feature, ctx.worktree, start_phase: :plan)

      assert result.status == :failed
      assert {:deadline_exceeded, :plan, d} = result.reason
      assert d == %{deadline_ms: @deadline_ms, running: nil}

      # Same session count as before 071: a deadline cut is not retried.
      assert prompts_matching("/speckit-plan") == 1
      assert File.dir?(ctx.worktree.path)
    end

    test "plan cut while a command runs names the command", ctx do
      FakeAcp.configure(%{
        sessions: [%{steps: phase_turn("ok"), stop_reason: "end_turn"}],
        rules: [
          %{
            match: "/speckit-plan",
            steps: [
              %{
                tool_call: %{
                  id: "run-1",
                  name: "Bash",
                  kind: "execute",
                  input: %{command: "npx playwright test"}
                }
              }
            ],
            stall: true
          }
        ]
      })

      result = run(ctx.feature, ctx.worktree, start_phase: :plan)

      assert result.status == :failed

      assert {:deadline_exceeded, :plan,
              %{
                deadline_ms: @deadline_ms,
                running: %{name: "Bash", command: "npx playwright test", running_ms: ms}
              }} = result.reason

      assert ms > 0
      assert prompts_matching("/speckit-plan") == 1
    end

    test "an auto-remediation session cut at its deadline names the remediation attempt", ctx do
      FakeAcp.configure(%{
        sessions: [%{steps: phase_turn("ok"), stop_reason: "end_turn"}],
        rules: [
          %{
            match: "analyze auto-remediation loop",
            steps: [
              %{
                tool_call: %{
                  id: "run-1",
                  name: "Bash",
                  kind: "execute",
                  input: %{command: "mix test"}
                }
              }
            ],
            stall: true
          },
          %{match: "/speckit-analyze", steps: phase_turn(@analyze_high)},
          %{match: "pull-request description", steps: turn([])}
        ]
      })

      result = run(ctx.feature, ctx.worktree, start_phase: :analyze)

      assert result.status == :failed
      assert {:deadline_exceeded, {:remediation, 1}, d} = result.reason
      assert d.deadline_ms == @deadline_ms
      assert %{command: "mix test"} = d.running
    end

    test "a clean analyze is not affected by the deadline machinery", ctx do
      FakeAcp.configure(%{
        sessions: [%{steps: phase_turn("ok"), stop_reason: "end_turn"}],
        rules: [
          %{match: "/speckit-analyze", steps: phase_turn(@clean_analyze)},
          %{match: "ready for human PR review", steps: phase_turn("ok\n\n## CONVERGE: READY")},
          %{match: "pull-request description", steps: turn([])}
        ]
      })

      result = run(ctx.feature, ctx.worktree, start_phase: :analyze)

      refute match?({:deadline_exceeded, _, _}, result.reason)
    end
  end

  # ---- bug fix ---------------------------------------------------------------

  describe "a bug fix phase" do
    setup do
      {repo, root} = scaffold_repo()

      feature = %Feature{
        id: "014",
        number: 14,
        spec_number: 14,
        slug: "login-timeout",
        path: Path.join(Autonomous.Config.breakdown_dir(), "014-login-timeout.md"),
        group: :ad_hoc,
        created_at: DateTime.utc_now(),
        workflow: :bugfix
      }

      {:ok, worktree} = Worktree.create(feature, repo: repo, worktree_root: root, base: "main")
      seed = Path.join(worktree.path, feature.path)
      File.mkdir_p!(Path.dirname(seed))
      File.write!(seed, "# 014 — Login times out\n")

      %{feature: feature, worktree: worktree}
    end

    defp report(feature, kind, name),
      do: %{
        write_file: %{
          path: BugDir.file(feature, 1, kind),
          content: File.read!(Path.join(@fixtures, name))
        }
      }

    test "a test cut mid-command ends with the deadline, and the draft report survives", ctx do
      draft_path = BugDir.file(ctx.feature, 1, :test)
      draft = "# Test report (draft)\n\nReproduction: running\n"

      FakeAcp.configure(%{
        sessions: [%{steps: [%{text: "done"}], stop_reason: "end_turn"}],
        rules: [
          %{match: "pull-request description", steps: turn([])},
          %{
            match: "/speckit-bug-assess",
            steps: turn([report(ctx.feature, :assessment, "assessment_valid.md")])
          },
          %{
            match: "`review` step of a bug fix",
            steps: turn([report(ctx.feature, :review, "review_approve.md")])
          },
          %{
            match: "/speckit-bug-fix",
            steps:
              turn([
                %{write_file: %{path: "lib/login.ex", content: "fixed\n"}},
                report(ctx.feature, :fix, "fix_applied.md")
              ])
          },
          %{
            match: "/speckit-bug-test",
            steps: [
              %{write_file: %{path: draft_path, content: draft}},
              %{
                tool_call: %{
                  id: "run-1",
                  name: "Bash",
                  kind: "execute",
                  input: %{command: "npx playwright test --project=chromium"}
                }
              }
            ],
            stall: true
          }
        ]
      })

      result = run(ctx.feature, ctx.worktree, [])

      assert result.status == :failed

      assert {:deadline_exceeded, :test,
              %{running: %{command: "npx playwright test --project=chromium"}} = d} =
               result.reason

      assert d.deadline_ms == @deadline_ms

      # Same session count as before 071: assess, review, fix and one test session.
      bug_prompts =
        Enum.reject(FakeAcp.prompts(), &String.contains?(&1, "pull-request description"))

      assert length(bug_prompts) == 4

      # The worktree is kept and the draft is evidence, never a pass.
      assert File.dir?(ctx.worktree.path)
      assert File.read!(Path.join(ctx.worktree.path, draft_path)) == draft
    end
  end
end
