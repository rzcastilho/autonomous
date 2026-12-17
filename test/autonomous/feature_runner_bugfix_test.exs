defmodule Autonomous.FeatureRunnerBugfixTest do
  @moduledoc """
  Feature 070 (T031, T032, T038, T042, T043): a bug fix driven end to end by `FeatureRunner`
  with the fake agent — attempt 1, the stops before fix, the bounded reassessment loop and the
  session gates it shares with the spec-driven loop.
  """
  # async: false — installs the global fake ACP provider config; node-global store.
  use Autonomous.StoreCase, async: false

  alias Autonomous.{BugDir, FakeAcp, Feature, FeatureRunner, Ledger, RunContext, Worktree}
  alias Autonomous.Store.{Query, Writer}

  @fixtures Path.expand("../fixtures/bug_reports", __DIR__)

  setup do
    repo = Path.join(System.tmp_dir!(), "frb_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "frb_root_#{System.unique_integer([:positive])}")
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
      # The path the prompts name when a run has no layout.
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

  defp git_out(repo, args) do
    {out, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    String.trim(out)
  end

  defp report(feature, kind, name, attempt \\ 1),
    do: %{
      write_file: %{
        path: BugDir.file(feature, attempt, kind),
        content: File.read!(Path.join(@fixtures, name))
      }
    }

  defp write(path, content), do: %{write_file: %{path: path, content: content}}

  defp turn(steps), do: steps ++ [%{text: "done"}, %{usage: %{cost: 0.10}}]

  # One rule per phase, matched on the prompt; `overrides` replaces a phase's steps.
  defp configure(feature, overrides \\ %{}, opts \\ []) do
    steps =
      Map.merge(
        %{
          assess: turn([report(feature, :assessment, "assessment_valid.md")]),
          review: turn([report(feature, :review, "review_approve.md")]),
          fix:
            turn([
              %{write_file: %{path: "lib/login.ex", content: "fixed\n"}},
              report(feature, :fix, "fix_applied.md")
            ]),
          test: turn([report(feature, :test, "test_verified.md")])
        },
        overrides
      )

    FakeAcp.configure(%{
      sessions:
        Keyword.get(opts, :lead, []) ++ [%{steps: [%{text: "done"}], stop_reason: "end_turn"}],
      rules: [
        %{match: "pull-request description", steps: turn([])},
        %{match: "/speckit-bug-assess", steps: steps.assess},
        %{match: "`review` step of a bug fix", steps: steps.review},
        %{match: "/speckit-bug-fix", steps: steps.fix},
        %{match: "/speckit-bug-test", steps: steps.test}
      ]
    })
  end

  # Attempts 1..n, one rule per phase and attempt. `overrides.(attempt)` replaces that
  # attempt's phase steps; later attempts are listed first, since `…-timeout` is also a
  # prefix of `…-timeout-2`.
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
          # Only the review pack carries the report's `Slug` line.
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

  # A test report that says the fix did not hold, on every attempt below `until`.
  defp failing_tests(feature, until),
    do: fn
      attempt when attempt < until ->
        %{test: turn([report(feature, :test, "test_failed.md", attempt)])}

      _ ->
        %{}
    end

  defp attempts_of(run_key),
    do:
      run_key
      |> detail()
      |> Map.fetch!(:phase_attempts)
      |> Enum.reject(&(&1.phase == :describe))
      |> Enum.map(&{&1.phase, &1.bugfix_attempt})

  defp branch_files(ctx),
    do: git_out(ctx.repo, ["diff", "--name-only", "main", ctx.worktree.branch])

  defp open_run(feature) do
    repo_id = "o:frb-#{System.unique_integer([:positive])}"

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
    # A unique child id: a resume test runs the feature twice.
    ledger = start_supervised!({Ledger, name: nil}, id: make_ref())

    FeatureRunner.run(
      ctx.feature,
      Keyword.merge(
        [worktree: ctx.worktree, ledger: ledger, stack_base: "main", notify: self()],
        opts
      )
    )
  end

  defp detail(run_key) do
    {:ok, detail} = Query.run(run_key)
    Enum.find(detail.features, &(&1.feature_id == "014"))
  end

  # The bug-phase sessions only (describe is its own session).
  defp bug_prompts,
    do: Enum.reject(FakeAcp.prompts(), &(&1 =~ "pull-request description"))

  describe "attempt 1 (US1)" do
    test "ends done after assess, review, fix and test, with one commit", ctx do
      configure(ctx.feature)
      run_key = open_run(ctx.feature)

      result = run(ctx, run_key: run_key)

      assert result.status == :done
      assert result.reason == :done
      assert length(bug_prompts()) == 4
      refute Enum.any?(FakeAcp.prompts(), &(&1 =~ "/speckit-specify"))
      refute Enum.any?(FakeAcp.prompts(), &(&1 =~ "/speckit-analyze"))

      feature = detail(run_key)
      phases = Enum.reject(feature.phase_attempts, &(&1.phase == :describe))

      assert Enum.sort_by(phases, & &1.step) |> Enum.map(& &1.phase) ==
               [:assess, :review, :fix, :test]

      assert Enum.map(phases, & &1.bugfix_attempt) == [1, 1, 1, 1]

      assert Map.new(phases, &{&1.phase, &1.model}) ==
               %{assess: "opus", review: "opus", fix: "sonnet", test: "sonnet"}

      assert_in_delta result.cost_total, 0.40, 0.001

      branch = ctx.worktree.branch
      assert git_out(ctx.repo, ["rev-list", "--count", "main..#{branch}"]) == "1"
      files = git_out(ctx.repo, ["diff", "--name-only", "main", branch])
      assert files =~ "lib/login.ex"

      for name <- ~w(assessment review fix test) do
        assert files =~ ".specify/bugs/014-login-timeout/#{name}.md"
      end

      refute File.dir?(ctx.worktree.path)
    end
  end

  describe "stops" do
    test "a source edit during assess fails before review", ctx do
      configure(ctx.feature, %{
        assess:
          turn([
            report(ctx.feature, :assessment, "assessment_valid.md"),
            %{write_file: %{path: "lib/login.ex", content: "edited\n"}}
          ])
      })

      result = run(ctx)

      assert result.status == :failed
      assert result.reason == {:bugfix_scope, :assess, ["lib/login.ex"]}
      assert length(bug_prompts()) == 1
    end

    test "an unfilled assessment is retried once, then fails", ctx do
      configure(ctx.feature, %{
        assess: turn([report(ctx.feature, :assessment, "assessment_skeleton.md")])
      })

      result = run(ctx)

      assert result.status == :failed
      assert {:missing_artifact, :assess, artifact} = result.reason
      assert artifact =~ "unfilled template"
      assert length(bug_prompts()) == 2
    end
  end

  describe "stops before fix (US2)" do
    @describetag :us2

    test "an invalid report escalates with no reviewer, no fix and no source change", ctx do
      configure(ctx.feature, %{
        assess: turn([report(ctx.feature, :assessment, "assessment_invalid.md")])
      })

      run_key = open_run(ctx.feature)

      result = run(ctx, run_key: run_key)

      assert result.status == :escalated
      assert {:bugfix_invalid, why} = result.reason
      assert why =~ "documented behaviour"
      assert length(bug_prompts()) == 1
      assert attempts_of(run_key) == [{:assess, 1}]

      for file <- String.split(branch_files(ctx), "\n") do
        assert String.starts_with?(file, ".specify/bugs/") or file == ctx.feature.path
      end
    end

    test "open questions escalate to a human, naming each one", ctx do
      configure(ctx.feature, %{
        assess: turn([report(ctx.feature, :assessment, "assessment_open_questions.md")])
      })

      result = run(ctx)

      assert result.status == :escalated
      assert {:needs_human, {:bugfix_questions, questions}} = result.reason

      assert questions == [
               "which identity provider is configured?",
               "does it happen for API tokens too?"
             ]

      assert length(bug_prompts()) == 1
    end

    test "a rejected review on the last attempt escalates, and fix never runs", ctx do
      configure(ctx.feature, %{
        review: turn([report(ctx.feature, :review, "review_reject.md")])
      })

      result = run(ctx, bugfix_max_attempts: 1)

      assert result.status == :escalated
      assert {:bugfix_exhausted, 1, {:rejected, reasons}} = result.reason
      assert reasons =~ "proxy configuration"
      assert length(bug_prompts()) == 2
    end

    test "a session that writes no assessment fails, naming it", ctx do
      configure(ctx.feature, %{assess: turn([])})

      result = run(ctx)

      assert result.status == :failed
      assert {:missing_artifact, :assess, artifact} = result.reason
      assert artifact =~ "assessment.md"
      refute Enum.any?(bug_prompts(), &(&1 =~ "/speckit-bug-fix"))
    end

    test "a source edit during review fails before fix", ctx do
      configure(ctx.feature, %{
        review:
          turn([
            report(ctx.feature, :review, "review_approve.md"),
            write("lib/login.ex", "edited\n")
          ])
      })

      result = run(ctx)

      assert result.status == :failed
      assert result.reason == {:bugfix_scope, :review, ["lib/login.ex"]}
      assert length(bug_prompts()) == 2
    end
  end

  describe "reassessment (US3)" do
    @describetag :us3

    test "a failed test starts attempt 2 on reverted source, and only it ships", ctx do
      attachment = "specs/014-login-timeout/attachments/trace.txt"
      File.mkdir_p!(Path.dirname(Path.join(ctx.worktree.path, attachment)))
      File.write!(Path.join(ctx.worktree.path, attachment), "trace\n")

      seen = Path.join(System.tmp_dir!(), "frb_seen_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm(seen) end)

      probe = %{
        shell: [
          "sh",
          "-c",
          "git log --format=%s > #{seen}; cat lib/login.ex >> #{seen}; " <>
            "ls #{ctx.feature.path} #{attachment} " <>
            "#{BugDir.file(ctx.feature, 1, :test)} >> #{seen}; " <>
            "test -e lib/extra.ex && echo EXTRA >> #{seen}; true"
        ]
      }

      configure_attempts(ctx.feature, 2, fn
        1 ->
          %{
            fix:
              turn([
                write("lib/login.ex", "attempt 1\n"),
                write("lib/extra.ex", "extra\n"),
                report(ctx.feature, :fix, "fix_applied.md")
              ]),
            test: turn([report(ctx.feature, :test, "test_failed.md")])
          }

        2 ->
          %{
            assess: turn([probe, report(ctx.feature, :assessment, "assessment_valid.md", 2)])
          }
      end)

      run_key = open_run(ctx.feature)

      result = run(ctx, run_key: run_key)

      assert result.status == :done
      assert result.reason == :done

      # What attempt 2's assess found in the tree.
      seen = File.read!(seen)
      assert seen =~ "speckit: 014 revert bugfix attempt 1"
      assert seen =~ "speckit: 014 checkpoint after test"
      assert seen =~ "\nold\n"
      assert seen =~ ctx.feature.path
      assert seen =~ attachment
      assert seen =~ BugDir.file(ctx.feature, 1, :test)
      refute seen =~ "EXTRA"

      assert [_, _, _, _, assess_2 | _] = bug_prompts()
      assert assess_2 =~ "slug=014-login-timeout-2"

      for kind <- [:assessment, :review, :fix, :test] do
        assert assess_2 =~ BugDir.file(ctx.feature, 1, kind)
      end

      assert attempts_of(run_key) == [
               {:assess, 1},
               {:review, 1},
               {:fix, 1},
               {:test, 1},
               {:assess, 2},
               {:review, 2},
               {:fix, 2},
               {:test, 2}
             ]

      files = branch_files(ctx)
      assert files =~ "lib/login.ex"
      refute files =~ "lib/extra.ex"
      assert files =~ attachment

      for attempt <- [1, 2], kind <- [:assessment, :review, :fix, :test] do
        assert files =~ BugDir.file(ctx.feature, attempt, kind)
      end

      assert git_out(ctx.repo, ["show", "#{ctx.worktree.branch}:lib/login.ex"]) == "attempt 2"
    end

    for max <- [1, 2, 5] do
      test "a fix that never holds stops after exactly #{max} attempt(s)", ctx do
        max = unquote(max)
        configure_attempts(ctx.feature, max + 1, failing_tests(ctx.feature, max + 2))
        run_key = open_run(ctx.feature)

        result = run(ctx, run_key: run_key, bugfix_max_attempts: max)

        assert result.status == :escalated
        assert {:bugfix_exhausted, ^max, {:test, :failed, unconfirmed}} = result.reason
        assert unconfirmed == ["Reproduction (post-fix)"]
        assert length(bug_prompts()) == 4 * max
        assert attempts_of(run_key) |> Enum.map(&elem(&1, 1)) |> Enum.max() == max
      end
    end

    test "every session of every attempt is recorded with its cost", ctx do
      configure_attempts(ctx.feature, 2, failing_tests(ctx.feature, 2))
      run_key = open_run(ctx.feature)

      result = run(ctx, run_key: run_key)

      assert result.status == :done
      assert_in_delta result.cost_total, 0.80, 0.001

      phases = Enum.reject(detail(run_key).phase_attempts, &(&1.phase == :describe))
      assert length(phases) == 8

      for attempt <- phases do
        assert attempt.bugfix_attempt in [1, 2]
        assert_in_delta attempt.cost_usd, 0.10, 0.001
      end
    end

    test "a rejected review reassesses with nothing to revert", ctx do
      seen = Path.join(System.tmp_dir!(), "frb_log_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm(seen) end)

      configure_attempts(ctx.feature, 2, fn
        1 ->
          %{review: turn([report(ctx.feature, :review, "review_reject.md")])}

        2 ->
          %{
            fix:
              turn([
                %{shell: ["sh", "-c", "git log --format=%s > #{seen}"]},
                write("lib/login.ex", "fixed\n"),
                report(ctx.feature, :fix, "fix_applied.md", 2)
              ])
          }
      end)

      result = run(ctx)

      assert result.status == :done
      assert length(bug_prompts()) == 6
      refute File.read!(seen) =~ "revert bugfix attempt"
    end

    test "a second rejection on the last attempt escalates", ctx do
      configure_attempts(ctx.feature, 2, fn attempt ->
        %{review: turn([report(ctx.feature, :review, "review_reject.md", attempt)])}
      end)

      result = run(ctx)

      assert result.status == :escalated
      assert {:bugfix_exhausted, 2, {:rejected, _}} = result.reason
      assert length(bug_prompts()) == 4
    end

    test "a fix that asks for reassessment skips test", ctx do
      configure_attempts(ctx.feature, 2, fn
        1 -> %{fix: turn([report(ctx.feature, :fix, "fix_reassess.md")])}
        _ -> %{}
      end)

      run_key = open_run(ctx.feature)

      result = run(ctx, run_key: run_key)

      assert result.status == :done
      refute {:test, 1} in attempts_of(run_key)
      assert {:test, 2} in attempts_of(run_key)
    end

    test "verified with a skipped regression suite is not done", ctx do
      configure_attempts(ctx.feature, 2, fn attempt ->
        %{
          test:
            turn([
              report(ctx.feature, :test, "test_verified_skipped_regression.md", attempt)
            ])
        }
      end)

      result = run(ctx)

      assert result.status == :escalated
      assert {:bugfix_exhausted, 2, {:test, :partial, ["Regression suite"]}} = result.reason
      assert length(bug_prompts()) == 8
    end

    test "a revert git refuses fails the feature with no further session", ctx do
      hook = Path.join(ctx.repo, ".git/hooks/commit-msg")
      File.write!(hook, "#!/bin/sh\n! grep -q 'revert bugfix' \"$1\"\n")
      File.chmod!(hook, 0o755)

      configure_attempts(ctx.feature, 2, failing_tests(ctx.feature, 2))

      result = run(ctx)

      assert result.status == :failed
      assert {:bugfix_revert_failed, detail} = result.reason
      assert detail =~ "git commit exited"
      assert length(bug_prompts()) == 4
    end
  end

  test "a start phase of the other workflow fails before any session", ctx do
    configure(ctx.feature)

    result = run(ctx, start_phase: :plan)

    assert result.status == :failed
    assert result.reason == {:unknown_phase, :plan}
    assert FakeAcp.received() == []
  end

  describe "routing (US4)" do
    test "a phase routed to another harness runs there and the attempt records it", ctx do
      configure(ctx.feature)
      run_key = open_run(ctx.feature)

      result =
        run(ctx,
          run_key: run_key,
          run_context: RunContext.capture(harness_routes: %{"review" => "stub"})
        )

      assert result.status == :done

      harnesses =
        for a <- detail(run_key).phase_attempts, a.phase != :describe, do: {a.phase, a.harness}

      assert harnesses == [
               {:assess, "claude"},
               {:review, "stub"},
               {:fix, "claude"},
               {:test, "claude"}
             ]
    end
  end

  # A drain requested while the session of `phase` / `attempt` is running: the handler runs in
  # the runner's process, this test's.
  defp drain_during(phase, attempt) do
    me = self()
    id = "frb-drain-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      id,
      [:speckit, :phase, :start],
      fn _event, _measurements, meta, _config ->
        if self() == me and meta.phase == phase and meta[:bugfix_attempt] == attempt,
          do: :ets.insert(Autonomous.Workers.DrainRequests, {me, DateTime.utc_now()})
      end,
      nil
    )

    on_exit(fn ->
      :telemetry.detach(id)
      :ets.delete(Autonomous.Workers.DrainRequests, me)
    end)

    id
  end

  defp lift_drain(handler) do
    :telemetry.detach(handler)
    :ets.delete(Autonomous.Workers.DrainRequests, self())
  end

  defp checkpoint(run_key) do
    {:ok, checkpoint} = Autonomous.Store.checkpoint(run_key, "014")
    {checkpoint.phase, checkpoint.bugfix_attempt}
  end

  defp reverts(ctx),
    do:
      ctx.repo
      |> git_out(["log", "--format=%s", ctx.worktree.branch])
      |> String.split("\n")
      |> Enum.count(&(&1 == "speckit: 014 revert bugfix attempt 1"))

  describe "drain and resume (US5)" do
    @describetag :us5

    for {phase, next, sessions} <- [{:assess, :review, 1}, {:review, :fix, 2}, {:fix, :test, 3}] do
      test "a drain during #{phase} starts no further session; #{next} is where it resumes",
           ctx do
        configure(ctx.feature)
        run_key = open_run(ctx.feature)
        drain_during(unquote(phase), 1)

        result = run(ctx, run_key: run_key)

        assert {result.status, result.reason} == {:halted, :superseded}
        assert length(bug_prompts()) == unquote(sessions)
        assert checkpoint(run_key) == {unquote(next), 1}
      end
    end

    test "a drain that suppresses a retry resumes at that phase of the same attempt", ctx do
      configure_attempts(ctx.feature, 2, fn
        1 -> %{test: turn([report(ctx.feature, :test, "test_failed.md")])}
        2 -> %{fix: turn([report(ctx.feature, :fix, "fix_skeleton.md", 2)])}
      end)

      run_key = open_run(ctx.feature)
      drain = drain_during(:fix, 2)

      halted = run(ctx, run_key: run_key)

      assert {halted.status, halted.reason} == {:halted, :superseded}
      # attempt 1's four, then assess, review and one fix: no retry
      assert length(bug_prompts()) == 7
      assert checkpoint(run_key) == {:fix, 2}

      lift_drain(drain)
      configure_attempts(ctx.feature, 2, fn _ -> %{} end)

      resumed = run(ctx, run_key: run_key, start_phase: :fix)

      assert resumed.status == :done
      assert [fix, test] = bug_prompts()
      assert fix =~ "/speckit-bug-fix slug=014-login-timeout-2"
      assert test =~ "/speckit-bug-test slug=014-login-timeout-2"

      # attempt 2's rows replace their halted selves; attempt 1's stay
      assert Enum.take(attempts_of(run_key), 4) ==
               [{:assess, 1}, {:review, 1}, {:fix, 1}, {:test, 1}]

      assert Enum.drop(attempts_of(run_key), 4) ==
               [{:assess, 2}, {:review, 2}, {:fix, 2}, {:test, 2}]
    end

    test "a drain at the reassess boundary halts after the revert, which a resume does not redo",
         ctx do
      configure_attempts(ctx.feature, 2, failing_tests(ctx.feature, 2))
      run_key = open_run(ctx.feature)
      drain = drain_during(:test, 1)

      halted = run(ctx, run_key: run_key)

      assert {halted.status, halted.reason} == {:halted, :superseded}
      assert length(bug_prompts()) == 4
      assert checkpoint(run_key) == {:assess, 2}
      assert reverts(ctx) == 1

      lift_drain(drain)

      # The done path squashes the branch, so the log is read by the resumed session.
      seen = Path.join(System.tmp_dir!(), "frb_log_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm(seen) end)
      probe = %{shell: ["sh", "-c", "git log --format=%s > #{seen}"]}

      configure_attempts(ctx.feature, 2, fn
        2 -> %{assess: turn([probe, report(ctx.feature, :assessment, "assessment_valid.md", 2)])}
        _ -> %{}
      end)

      resumed = run(ctx, run_key: run_key, start_phase: :assess)

      assert resumed.status == :done
      assert [assess | _] = bug_prompts()
      assert assess =~ "slug=014-login-timeout-2"
      assert length(bug_prompts()) == 4

      assert seen
             |> File.read!()
             |> String.split("\n")
             |> Enum.count(&(&1 == "speckit: 014 revert bugfix attempt 1")) == 1
    end

    test "with no checkpoint the latest assessed attempt on the branch is carried on", ctx do
      for attempt <- [1, 2] do
        file = Path.join(ctx.worktree.path, BugDir.file(ctx.feature, attempt, :assessment))
        File.mkdir_p!(Path.dirname(file))
        File.cp!(Path.join(@fixtures, "assessment_valid.md"), file)
      end

      configure_attempts(ctx.feature, 2, fn _ -> %{} end)

      result = run(ctx, start_phase: :assess)

      assert result.status == :done
      assert [assess | _] = bug_prompts()
      assert assess =~ "slug=014-login-timeout-2"
    end
  end

  describe "resume/2 of a bug fix (US5)" do
    @describetag :us5

    # The real dispatch: preflight, the recorded checkpoint and the kept worktree.
    setup ctx do
      for command <- ~w(assess fix test) do
        skill = Path.join(ctx.repo, ".claude/skills/speckit-bug-#{command}/SKILL.md")
        File.mkdir_p!(Path.dirname(skill))
        File.write!(skill, "# #{command}\n")
      end

      git!(ctx.repo, ["add", "-A"])
      git!(ctx.repo, ["commit", "-q", "-m", "bug extension"])
      git!(ctx.repo, ["remote", "add", "origin", "git@example.com:test/frb.git"])

      prior = for k <- [:repo, :worktree_root], do: {k, Application.fetch_env(:autonomous, k)}
      Application.put_env(:autonomous, :repo, ctx.repo)
      Application.put_env(:autonomous, :worktree_root, Path.dirname(ctx.worktree.path))

      on_exit(fn ->
        for {k, v} <- prior do
          case v do
            {:ok, value} -> Application.put_env(:autonomous, k, value)
            :error -> Application.delete_env(:autonomous, k)
          end
        end
      end)

      {:ok, segment} = Autonomous.RepoIdentity.resolve(ctx.repo)
      {:ok, layout} = Autonomous.Layout.build(ctx.repo, segment, :ad_hoc)
      layout = %{layout | worktree_root: Path.dirname(ctx.worktree.path)}

      seed =
        Path.join([
          ctx.worktree.path,
          Autonomous.Layout.in_repo_rel(layout),
          Path.basename(ctx.feature.path)
        ])

      File.mkdir_p!(Path.dirname(seed))
      File.write!(seed, "# 014 — Login times out\n")

      repo_id = Autonomous.RepoIdentity.partition(ctx.repo)

      {:ok, run_id} =
        Writer.open_run(repo_id, %{
          features: [
            %{
              feature_id: ctx.feature.id,
              slug: ctx.feature.slug,
              path: ctx.feature.path,
              number: ctx.feature.number,
              group: :ad_hoc,
              created_at: ctx.feature.created_at,
              workflow: :bugfix
            }
          ],
          settings: %{},
          scope: :ad_hoc,
          layout: layout
        })

      run_key = {repo_id, run_id}
      :ok = Writer.record_spec_number(run_key, ctx.feature.id, 14)

      %{run_key: run_key, layout: layout}
    end

    test "restarts at the named phase of the checkpointed attempt, with the guidance", ctx do
      configure_attempts(ctx.feature, 2, fn
        1 -> %{test: turn([report(ctx.feature, :test, "test_failed.md")])}
        2 -> %{review: turn([report(ctx.feature, :review, "review_reject.md", 2)])}
      end)

      escalated = run(ctx, run_key: ctx.run_key, layout: ctx.layout)
      assert {:bugfix_exhausted, 2, {:rejected, _}} = escalated.reason

      assert Autonomous.resume("014", from: :plan) == {:error, {:unknown_phase, :plan}}

      assert Autonomous.Report.format_reason({:unknown_phase, :plan}) =~
               "assess, review, fix, test"

      configure_attempts(ctx.feature, 2, fn _ -> %{} end)

      assert {:ok, pid} =
               Autonomous.resume("014",
                 from: :review,
                 prompt: "GUIDANCE: look at the token refresh",
                 owner: self(),
                 publisher: fn feature, _base -> {:ok, "https://example/pr/#{feature.id}"} end
               )

      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:run_complete, report}, 60_000
      assert report.done == ["014"]

      assert [review | _] = bug_prompts()
      assert review =~ "- **Slug**: 014-login-timeout-2\n"
      assert review =~ "GUIDANCE: look at the token refresh"
    end
  end

  describe "gates shared with the spec-driven loop (FR-017)" do
    test "a session that ends off the branch fails with no further session", ctx do
      configure(ctx.feature, %{
        assess:
          turn([
            report(ctx.feature, :assessment, "assessment_valid.md"),
            %{shell: ["git", "checkout", "-q", "-b", "elsewhere"]}
          ])
      })

      result = run(ctx)

      assert result.status == :failed
      assert {:branch_drift, :assess, _} = result.reason
      assert length(bug_prompts()) == 1
    end

    test "a session that dies is retried once, then reports the death", ctx do
      died = %{steps: [], exit_before_init: true, stderr: ["fatal: could not start"]}
      FakeAcp.configure([died])

      result = run(ctx)

      assert result.status == :failed
      assert {:session_died, :assess, %{kind: :start_failed}} = result.reason
      assert length(FakeAcp.received()) == 2
    end

    test "a backgrounded command fails the phase", ctx do
      configure(ctx.feature, %{
        assess: FakeAcp.scenario(:backgrounded).sessions |> hd() |> Map.fetch!(:steps)
      })

      result = run(ctx)

      assert result.status == :failed
      assert {:backgrounded_command, :assess, _} = result.reason
    end

    test "work still outstanding fails the phase", ctx do
      configure(ctx.feature, %{
        assess: FakeAcp.scenario(:stranded).sessions |> hd() |> Map.fetch!(:steps)
      })

      result = run(ctx)

      assert result.status == :failed
      assert length(bug_prompts()) == 2
    end

    test "a missing dependency named after fix escalates", ctx do
      configure(ctx.feature, %{
        fix:
          turn([
            %{
              write_file: %{
                path: BugDir.file(ctx.feature, 1, :needs_human),
                content: "## NEEDS HUMAN\n\n- `libpq-dev`\n"
              }
            }
          ])
      })

      result = run(ctx)

      assert result.status == :escalated
      assert result.reason == {:needs_human, {:missing_dependencies, ["libpq-dev"]}}
      assert length(bug_prompts()) == 3
    end
  end
end
