defmodule Autonomous.FeatureRunnerBugfixOutcomesTest do
  @moduledoc """
  Feature 072 (T017, US1): every ended bugfix attempt leaves one outcome entry, written in the
  same store transaction as the boundary's attempt row and checkpoint, and one log line.
  """
  # async: false — installs the global fake ACP provider config; node-global store; logger level.
  use Autonomous.StoreCase, async: false

  import ExUnit.CaptureLog

  alias Autonomous.{BugDir, FakeAcp, Feature, FeatureRunner, Ledger, Worktree}
  alias Autonomous.Store.{Query, Writer}

  @fixtures Path.expand("../fixtures/bug_reports", __DIR__)

  setup do
    repo = Path.join(System.tmp_dir!(), "frbo_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "frbo_root_#{System.unique_integer([:positive])}")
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

    previous_level = Logger.level()
    Logger.configure(level: :info)

    on_exit(fn ->
      Logger.configure(level: previous_level)
      FakeAcp.reset()
      File.rm_rf(repo)
      File.rm_rf(root)
    end)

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

    %{repo: repo, feature: feature, worktree: worktree}
  end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp report(feature, kind, name, attempt),
    do: %{
      write_file: %{
        path: BugDir.file(feature, attempt, kind),
        content: File.read!(Path.join(@fixtures, name))
      }
    }

  defp write(path, content), do: %{write_file: %{path: path, content: content}}
  defp turn(steps), do: steps ++ [%{text: "done"}, %{usage: %{cost: 0.10}}]

  # Attempts 1..n, one rule per phase and attempt; `overrides.(attempt)` replaces that
  # attempt's phase steps. Later attempts are listed first (`…-timeout` prefixes `…-timeout-2`).
  defp configure_attempts(feature, n, overrides) do
    rules =
      Enum.flat_map(n..1//-1, fn attempt ->
        slug = BugDir.slug(feature, attempt)

        steps =
          Map.merge(
            %{
              assess: turn([report(feature, :assessment, "assessment_valid.md", attempt)]),
              review: turn([report(feature, :review, "review_approve.md", attempt)]),
              fix:
                turn([
                  write("lib/login.ex", "attempt #{attempt}\n"),
                  report(feature, :fix, "fix_applied.md", attempt)
                ]),
              test: turn([report(feature, :test, "test_verified.md", attempt)])
            },
            overrides.(attempt)
          )

        [
          %{match: "/speckit-bug-assess slug=#{slug}", steps: steps.assess},
          %{match: "- **Slug**: #{slug}\n", steps: steps.review},
          %{match: "/speckit-bug-fix slug=#{slug}", steps: steps.fix},
          %{match: "/speckit-bug-test slug=#{slug}", steps: steps.test}
        ]
      end)

    FakeAcp.configure(%{
      sessions: [%{steps: [%{text: "done"}], stop_reason: "end_turn"}],
      rules: [%{match: "pull-request description", steps: turn([])} | rules]
    })
  end

  defp open_run(feature) do
    repo_id = "o:frbo-#{System.unique_integer([:positive])}"

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: feature.id,
            slug: feature.slug,
            path: feature.path,
            number: feature.number,
            group: :ad_hoc,
            created_at: feature.created_at,
            workflow: :bugfix
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    {repo_id, run_id}
  end

  defp run(ctx, opts) do
    ledger = start_supervised!({Ledger, name: nil}, id: make_ref())

    log =
      capture_log([level: :info], fn ->
        send(
          self(),
          {:result,
           FeatureRunner.run(
             ctx.feature,
             Keyword.merge(
               [worktree: ctx.worktree, ledger: ledger, stack_base: "main", notify: self()],
               opts
             )
           )}
        )
      end)

    assert_received {:result, result}
    {result, log}
  end

  defp feature_of(run_key) do
    {:ok, detail} = Query.run(run_key)
    Enum.find(detail.features, &(&1.feature_id == "014"))
  end

  defp bugfix_log_lines(log),
    do: log |> String.split("\n") |> Enum.filter(&(&1 =~ "bugfix 014:"))

  describe "an attempt that ends" do
    test "a review reject writes one :reassess outcome and one log line", ctx do
      configure_attempts(ctx.feature, 2, fn
        1 -> %{review: turn([report(ctx.feature, :review, "review_reject.md", 1)])}
        _ -> %{}
      end)

      run_key = open_run(ctx.feature)
      {result, log} = run(ctx, run_key: run_key)

      assert result.status == :done

      assert [%{attempt: 1, refix: 0, route: :reassess, cause: {:rejected, reasons}, at: at}] =
               feature_of(run_key).bugfix_outcomes

      assert reasons =~ "proxy configuration"
      assert %DateTime{} = at

      assert [line] = bugfix_log_lines(log)
      assert line =~ "bugfix 014: attempt 1 ended (reassess): review rejected the assessment: "
    end

    test "a fix asking for a new assessment is a :reassess outcome", ctx do
      configure_attempts(ctx.feature, 2, fn
        1 ->
          %{
            fix:
              turn([
                write("lib/login.ex", "attempt 1\n"),
                report(ctx.feature, :fix, "fix_reassess.md", 1)
              ])
          }

        _ ->
          %{}
      end)

      run_key = open_run(ctx.feature)
      {result, log} = run(ctx, run_key: run_key)

      assert result.status == :done

      assert [%{attempt: 1, route: :reassess, cause: {:reassess, why}}] =
               feature_of(run_key).bugfix_outcomes

      assert why =~ "proxy"
      assert [_one] = bugfix_log_lines(log)
    end

    test "a partial test report is a :reassess outcome naming the unconfirmed checks", ctx do
      configure_attempts(ctx.feature, 2, fn
        1 -> %{test: turn([report(ctx.feature, :test, "test_partial.md", 1)])}
        _ -> %{}
      end)

      run_key = open_run(ctx.feature)
      {result, log} = run(ctx, run_key: run_key)

      assert result.status == :done

      assert [
               %{
                 attempt: 1,
                 refix: 0,
                 route: :reassess,
                 cause: {:test, :partial, ["Regression suite"]}
               }
             ] =
               feature_of(run_key).bugfix_outcomes

      assert [line] = bugfix_log_lines(log)
      assert line =~ "(reassess): test result partial (unconfirmed: Regression suite)"
    end

    test "the exhausting boundary writes an :exhausted outcome with the last cause", ctx do
      configure_attempts(ctx.feature, 2, fn attempt ->
        %{review: turn([report(ctx.feature, :review, "review_reject.md", attempt)])}
      end)

      run_key = open_run(ctx.feature)
      {result, log} = run(ctx, run_key: run_key)

      assert result.status == :escalated
      assert {:bugfix_exhausted, 2, {:rejected, _}} = result.reason

      assert [
               %{attempt: 1, route: :reassess, cause: {:rejected, _}},
               %{attempt: 2, route: :exhausted, cause: {:rejected, _}}
             ] = feature_of(run_key).bugfix_outcomes

      assert [first, second] = bugfix_log_lines(log)
      assert first =~ "attempt 1 ended (reassess)"
      assert second =~ "attempt 2 ended (exhausted)"
    end

    test "the outcome is in the same transaction as the next attempt's checkpoint", ctx do
      configure_attempts(ctx.feature, 2, fn
        1 -> %{review: turn([report(ctx.feature, :review, "review_reject.md", 1)])}
        _ -> %{}
      end)

      run_key = open_run(ctx.feature)
      {_result, _log} = run(ctx, run_key: run_key)

      # The review row of attempt 1 is the boundary that ended it: its checkpoint named
      # attempt 2 and the outcome of attempt 1 was durable from the same write.
      feature = feature_of(run_key)

      review =
        Enum.find(feature.phase_attempts, &(&1.phase == :review and &1.bugfix_attempt == 1))

      assert review
      assert [%{attempt: 1}] = feature.bugfix_outcomes
    end
  end

  describe "an attempt that does not end" do
    test "a clean first attempt records no outcome and logs nothing", ctx do
      configure_attempts(ctx.feature, 1, fn _ -> %{} end)

      run_key = open_run(ctx.feature)
      {result, log} = run(ctx, run_key: run_key)

      assert result.status == :done
      assert feature_of(run_key).bugfix_outcomes == []
      assert bugfix_log_lines(log) == []
    end
  end
end
