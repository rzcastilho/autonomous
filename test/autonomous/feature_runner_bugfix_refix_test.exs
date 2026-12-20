defmodule Autonomous.FeatureRunnerBugfixRefixTest do
  @moduledoc """
  Feature 072 (T028, US2): a test report whose only failing checks are tests the fix itself added
  or changed runs `fix` again in the same attempt — no revert, the reports archived, bounded by
  `run.bugfix.max_refixes`. Sessions are scripted by launch order: a re-fix re-runs the same
  commands, so no prompt tells two `test` sessions apart.
  """
  # async: false — installs the global fake ACP provider config; node-global store.
  use Autonomous.StoreCase, async: false

  alias Autonomous.{BugDir, FakeAcp, Feature, FeatureRunner, Ledger, Worktree}
  alias Autonomous.Store.{Query, Writer}

  @fixtures Path.expand("../fixtures/bug_reports", __DIR__)

  setup do
    repo = Path.join(System.tmp_dir!(), "frr_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "frr_root_#{System.unique_integer([:positive])}")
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

  defp report(feature, kind, name, attempt \\ 1),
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
    repo_id = "o:frr-#{System.unique_integer([:positive])}"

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

  defp run(ctx, opts \\ []) do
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

  defp checkpoint(run_key) do
    {:ok, checkpoint} = Autonomous.Store.checkpoint(run_key, "014")
    {checkpoint.phase, checkpoint.bugfix_attempt, checkpoint.bugfix_refix}
  end

  describe "the re-fix route (quickstart §2)" do
    test "assess, review, fix, test (own test fails), fix, test: one attempt, no revert", ctx do
      f = ctx.feature
      seen = Path.join(System.tmp_dir!(), "frr_seen_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm(seen) end)

      probe = %{
        shell: [
          "sh",
          "-c",
          "git log --format=%s > #{seen}; cat lib/login.ex >> #{seen}; " <>
            "ls #{BugDir.path(f, 1)} >> #{seen}; true"
        ]
      }

      launches([
        assess(f),
        review(f),
        fix(f),
        test_report(f, "test_only_new_test.md"),
        refix(f, 1, [probe]),
        test_report(f, "test_verified.md")
      ])

      run_key = open_run(f)
      result = run(ctx, run_key: run_key)

      assert result.status == :done
      assert result.reason == :done
      assert length(bug_prompts()) == 6

      # The fifth session is `fix`, told which reports to address, in the same attempt.
      assert [_, _, _, _, refix_prompt, last] = bug_prompts()
      assert refix_prompt =~ "/speckit-bug-fix slug=014-login-timeout\n"
      assert refix_prompt =~ "Re-fix 1"
      assert refix_prompt =~ ".specify/bugs/014-login-timeout/test.refix-1.md"
      assert last =~ "/speckit-bug-test slug=014-login-timeout"
      refute Enum.any?(bug_prompts(), &(&1 =~ "slug=014-login-timeout-2"))

      # No revert: the first fix's source was still there, the archive was committed.
      seen = File.read!(seen)
      refute seen =~ "revert bugfix attempt"
      assert seen =~ "speckit: 014 archive reports for re-fix 1"
      assert seen =~ "fixed 1"
      assert seen =~ "test.refix-1.md"
      assert seen =~ "fix.refix-1.md"

      files = branch_files(ctx)
      assert files =~ ".specify/bugs/014-login-timeout/test.refix-1.md"
      assert files =~ ".specify/bugs/014-login-timeout/fix.refix-1.md"
      assert files =~ "tests/test_retry.py"

      feature = feature_of(run_key)

      assert [
               %{
                 attempt: 1,
                 refix: 1,
                 route: :refix,
                 cause: {:test_only, ["New / updated tests"]}
               }
             ] = feature.bugfix_outcomes

      # Every session keeps its own row and cost: the re-fix does not replace the first fix/test.
      rows = Enum.reject(feature.phase_attempts, &(&1.phase == :describe))
      assert length(rows) == 6
      assert Enum.map(rows, & &1.bugfix_attempt) == List.duplicate(1, 6)
      assert_in_delta result.cost_total, 0.60, 0.001
    end

    test "the outcome is written with the re-fix checkpoint", ctx do
      f = ctx.feature
      launches([assess(f), review(f), fix(f), test_report(f, "test_only_new_test.md")])
      run_key = open_run(f)

      handler = "frr-drain-#{System.unique_integer([:positive])}"
      me = self()

      :telemetry.attach(
        handler,
        [:speckit, :phase, :start],
        fn _e, _m, meta, _c ->
          if self() == me and meta.phase == :test,
            do: :ets.insert(Autonomous.Workers.DrainRequests, {me, DateTime.utc_now()})
        end,
        nil
      )

      on_exit(fn ->
        :telemetry.detach(handler)
        :ets.delete(Autonomous.Workers.DrainRequests, me)
      end)

      halted = run(ctx, run_key: run_key)

      # Drain at the re-fix boundary: halted, nothing consumed, the checkpoint resumes at fix.
      assert {halted.status, halted.reason} == {:halted, :superseded}
      assert length(bug_prompts()) == 4
      assert checkpoint(run_key) == {:fix, 1, 1}
      assert [%{refix: 1, route: :refix}] = feature_of(run_key).bugfix_outcomes

      :telemetry.detach(handler)
      :ets.delete(Autonomous.Workers.DrainRequests, me)

      # Resume at the re-fix `fix` (FR-012): the re-fix is carried on, one bound left of none.
      launches([refix(f), test_report(f, "test_verified.md")])
      resumed = run(ctx, run_key: run_key, start_phase: :fix)

      assert resumed.status == :done
      assert [fix_prompt, _test_prompt] = bug_prompts()
      assert fix_prompt =~ "Re-fix 1"
    end

    test "a resumed re-fix has max_refixes - k left: a second confined failure reassesses", ctx do
      f = ctx.feature

      launches([
        assess(f),
        review(f),
        fix(f),
        test_report(f, "test_only_new_test.md"),
        refix(f),
        test_report(f, "test_only_new_test.md"),
        assess(f, 2),
        review(f, 2),
        fix(f, 2),
        test_report(f, "test_verified.md", 2)
      ])

      run_key = open_run(f)
      result = run(ctx, run_key: run_key)

      assert result.status == :done
      assert length(bug_prompts()) == 10

      assert [
               %{attempt: 1, refix: 1, route: :refix, cause: {:test_only, _}},
               %{
                 attempt: 1,
                 refix: 0,
                 route: :reassess,
                 cause: {:test, :partial, ["New / updated tests"], [refix_spent: true]}
               }
             ] = feature_of(run_key).bugfix_outcomes
    end
  end

  describe "routes that are not a re-fix" do
    test "a named test file the attempt never changed is a reassessment with a note", ctx do
      f = ctx.feature

      launches([
        assess(f),
        review(f),
        [write("lib/login.ex", "fixed 1\n"), report(f, :fix, "fix_applied.md")],
        test_report(f, "test_only_new_test.md"),
        assess(f, 2),
        review(f, 2),
        fix(f, 2),
        test_report(f, "test_verified.md", 2)
      ])

      run_key = open_run(f)
      result = run(ctx, run_key: run_key)

      assert result.status == :done
      assert length(bug_prompts()) == 8

      assert [
               %{
                 refix: 0,
                 route: :reassess,
                 cause:
                   {:test, :partial, ["New / updated tests"],
                    [not_owned: ["tests/test_retry.py"]]}
               }
             ] = feature_of(run_key).bugfix_outcomes
    end

    test "max_refixes 0 is 070: a reassessment with the 3-tuple cause and no scan note", ctx do
      f = ctx.feature

      launches([
        assess(f),
        review(f),
        fix(f),
        test_report(f, "test_only_new_test.md"),
        assess(f, 2),
        review(f, 2),
        fix(f, 2),
        test_report(f, "test_verified.md", 2)
      ])

      run_key = open_run(f)
      result = run(ctx, run_key: run_key, bugfix_max_refixes: 0)

      assert result.status == :done
      assert length(bug_prompts()) == 8

      assert [%{refix: 0, route: :reassess, cause: {:test, :partial, ["New / updated tests"]}}] =
               feature_of(run_key).bugfix_outcomes

      # Nothing about re-fixes reaches the sessions.
      refute Enum.any?(bug_prompts(), &(&1 =~ "Test report markers" or &1 =~ "Re-fix"))
    end

    test "a report without Reassess: no never re-fixes", ctx do
      f = ctx.feature

      launches([
        assess(f),
        review(f),
        fix(f),
        test_report(f, "test_only_no_reassess_field.md"),
        assess(f, 2),
        review(f, 2),
        fix(f, 2),
        test_report(f, "test_verified.md", 2)
      ])

      run_key = open_run(f)
      result = run(ctx, run_key: run_key)

      assert result.status == :done

      assert [%{route: :reassess, cause: {:test, :partial, _}}] =
               feature_of(run_key).bugfix_outcomes
    end
  end

  describe "the prompts a re-fix run sends" do
    test "test and fix sessions carry the marker and test-file fragments by default", ctx do
      f = ctx.feature
      launches([assess(f), review(f), fix(f), test_report(f, "test_verified.md")])

      run(ctx)

      assert [assess, review, fix, test] = bug_prompts()
      refute assess =~ "Test report markers"
      refute review =~ "Test report markers"
      assert fix =~ "Test files in the fix report"
      assert test =~ "Test report markers"
      refute test =~ "Checks that cannot run before merge"
    end

    test "max_refixes 0: every bugfix prompt is the 071 prompt", ctx do
      f = ctx.feature
      launches([assess(f), review(f), fix(f), test_report(f, "test_verified.md")])

      run(ctx, bugfix_max_refixes: 0)

      for prompt <- bug_prompts() do
        refute prompt =~ "Test report markers"
        refute prompt =~ "Test files in the fix report"
      end
    end
  end
end
