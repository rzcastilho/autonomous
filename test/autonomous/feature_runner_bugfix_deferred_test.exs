defmodule Autonomous.FeatureRunnerBugfixDeferredTest do
  @moduledoc """
  Feature 072 (T041, US3): verify after merge — with the opt-in on, a test report whose gaps are
  all accepted deferrals ends `done` with an annotation; off, or refused by the environment, it is
  070's reassessment. Sessions are scripted by launch order.
  """
  # async: false — installs the global fake ACP provider config; node-global store.
  use Autonomous.StoreCase, async: false

  alias Autonomous.{BugDir, FakeAcp, Feature, FeatureRunner, Ledger, Worktree}
  alias Autonomous.Store.{Query, Writer}

  @fixtures Path.expand("../fixtures/bug_reports", __DIR__)

  setup do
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
    File.write!(Path.join(repo, "poetry.lock"), "# lock\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])

    on_exit(fn ->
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

  # One entry per launched session, in launch order; the last repeats for the PR description.
  defp launches(sessions) do
    FakeAcp.configure(%{
      sessions:
        Enum.map(sessions, &%{steps: turn(&1), stop_reason: "end_turn"}) ++
          [%{steps: turn([]), stop_reason: "end_turn"}]
    })
  end

  defp assess(f, n \\ 1), do: [report(f, :assessment, "assessment_valid.md", n)]
  defp review(f, n \\ 1), do: [report(f, :review, "review_approve.md", n)]

  defp fix(f, n \\ 1, extra \\ []),
    do:
      [write("lib/login.ex", "fixed #{n}\n"), write("tests/test_retry.py", "v1\n")] ++
        extra ++ [report(f, :fix, "fix_applied.md", n)]

  defp refix(f, n \\ 1, extra \\ []),
    do: [write("tests/test_retry.py", "v2\n")] ++ extra ++ [report(f, :fix, "fix_applied.md", n)]

  defp test_report(f, name, n \\ 1), do: [report(f, :test, name, n)]

  defp open_run(feature) do
    repo_id = "o:frd-#{System.unique_integer([:positive])}"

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

    FeatureRunner.run(
      ctx.feature,
      Keyword.merge(
        [worktree: ctx.worktree, ledger: ledger, stack_base: "main", notify: self()],
        opts
      )
    )
  end

  defp feature_of(run_key) do
    {:ok, detail} = Query.run(run_key)
    Enum.find(detail.features, &(&1.feature_id == "014"))
  end

  defp bug_prompts, do: Enum.reject(FakeAcp.prompts(), &(&1 =~ "pull-request description"))

  defp branch_files(ctx) do
    {out, 0} =
      System.cmd("git", ["-C", ctx.repo, "diff", "--name-only", "main", ctx.worktree.branch])

    out
  end

  alias Autonomous.DeclaredEnvironment.Capabilities

  defp deferred_run(ctx, name, opts \\ []) do
    f = ctx.feature

    launches([
      assess(f),
      review(f),
      fix(f),
      test_report(f, name),
      assess(f, 2),
      review(f, 2),
      fix(f, 2),
      test_report(f, "test_verified.md", 2)
    ])

    run_key = open_run(f)
    {run_key, run(ctx, [run_key: run_key, bugfix_accept_deferred: true] ++ opts)}
  end

  describe "verify after merge (quickstart §3)" do
    test "a deferred CI check, reproduction and regression passing: done with the annotation",
         ctx do
      f = ctx.feature
      launches([assess(f), review(f), fix(f), test_report(f, "test_deferred_ci.md")])
      run_key = open_run(f)

      result = run(ctx, run_key: run_key, bugfix_accept_deferred: true)

      assert result.status == :done
      assert result.reason == {:done, :verify_after_merge}
      assert length(bug_prompts()) == 4

      feature = feature_of(run_key)
      assert feature.status == :done
      assert feature.bugfix_outcomes == []

      assert %{attempt: 1, checks: [check], at: %DateTime{}} = feature.verify_after_merge
      assert check.check == "CI leg duration under 10 min"
      assert check.category == :ci
      assert check.reason == "only observable on the CI runner"

      # The report that says why left with the branch.
      assert branch_files(ctx) =~ ".specify/bugs/014-login-timeout/test.md"
    end

    test "the deferral prompt is sent to test when the opt-in is on, and only then", ctx do
      f = ctx.feature
      launches([assess(f), review(f), fix(f), test_report(f, "test_deferred_ci.md")])
      run(ctx, bugfix_accept_deferred: true)

      assert [_, _, _, test] = bug_prompts()
      assert test =~ "Checks that cannot run before merge"
    end

    test "off by default: the same report is 070's reassessment", ctx do
      f = ctx.feature

      launches([
        assess(f),
        review(f),
        fix(f),
        test_report(f, "test_deferred_ci.md"),
        assess(f, 2),
        review(f, 2),
        fix(f, 2),
        test_report(f, "test_verified.md", 2)
      ])

      run_key = open_run(f)
      result = run(ctx, run_key: run_key)

      assert result.status == :done
      assert result.reason == :done

      assert [%{route: :reassess, cause: {:test, :partial, []}}] =
               feature_of(run_key).bugfix_outcomes

      assert feature_of(run_key).verify_after_merge == nil
      refute Enum.any?(bug_prompts(), &(&1 =~ "Checks that cannot run before merge"))
    end

    for name <- ~w(test_deferred_environment_postgres.md test_deferred_environment_docker.md) do
      test "docker declared: #{name} is refused, the database case included", ctx do
        {run_key, result} =
          deferred_run(ctx, unquote(name), capabilities: %Capabilities{docker: true})

        assert result.status == :done
        assert result.reason == :done

        assert [%{route: :reassess, cause: {:test, :partial, [], notes}}] =
                 feature_of(run_key).bugfix_outcomes

        assert [refused: [{_check, {:declared_capability, :docker}}]] = notes
        assert feature_of(run_key).verify_after_merge == nil
      end
    end

    test "docker off: the postgres deferral stands", ctx do
      f = ctx.feature

      launches([
        assess(f),
        review(f),
        fix(f),
        test_report(f, "test_deferred_environment_postgres.md")
      ])

      run_key = open_run(f)

      result =
        run(ctx,
          run_key: run_key,
          bugfix_accept_deferred: true,
          capabilities: %Capabilities{}
        )

      assert result.reason == {:done, :verify_after_merge}

      assert [%{category: :environment, subject: "postgres"}] =
               feature_of(run_key).verify_after_merge.checks
    end

    test "a subject the committed lockfile names is a project dependency, refused", ctx do
      {run_key, result} =
        deferred_run(ctx, "test_deferred_environment_lockfile.md", capabilities: %Capabilities{})

      assert result.reason == :done

      assert [
               %{
                 cause:
                   {:test, :partial, [], [refused: [{_, {:project_dependency, "poetry.lock"}}]]}
               }
             ] =
               feature_of(run_key).bugfix_outcomes
    end

    test "a deferral on reproduction is never accepted", ctx do
      {run_key, result} = deferred_run(ctx, "test_deferred_reproduction.md")

      assert result.reason == :done
      assert [%{route: :reassess}] = feature_of(run_key).bugfix_outcomes
      assert feature_of(run_key).verify_after_merge == nil
    end

    for name <- ~w(test_deferred_malformed.md test_deferred_unknown_category.md) do
      test "#{name} is refused", ctx do
        {run_key, result} = deferred_run(ctx, unquote(name))

        assert result.reason == :done

        assert [%{route: :reassess, cause: {:test, :partial, _, [refused: [_]]}}] =
                 feature_of(run_key).bugfix_outcomes
      end
    end

    test "a confined test failure plus an accepted deferral re-fixes first, then is done", ctx do
      f = ctx.feature

      launches([
        assess(f),
        review(f),
        fix(f),
        test_report(f, "test_only_and_deferred.md"),
        refix(f),
        test_report(f, "test_deferred_ci.md")
      ])

      run_key = open_run(f)
      result = run(ctx, run_key: run_key, bugfix_accept_deferred: true)

      assert result.reason == {:done, :verify_after_merge}
      assert length(bug_prompts()) == 6

      assert [%{refix: 1, route: :refix, cause: {:test_only, ["New / updated tests"]}}] =
               feature_of(run_key).bugfix_outcomes

      assert [%{check: "CI leg duration under 10 min"}] =
               feature_of(run_key).verify_after_merge.checks
    end
  end
end
