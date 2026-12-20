defmodule Autonomous.Actions.RunFeaturePhaseBugfixTest do
  @moduledoc """
  Feature 070 (T027–T030): the four bugfix phases' gate signals, the report clearing before a
  session, and the source-change check of assess and review.
  """
  # async: false — the fake ACP agent is installed through the global :jido_harness provider config.
  use ExUnit.Case, async: false

  alias Autonomous.Actions.RunFeaturePhase
  alias Autonomous.{BugDir, FakeAcp, Feature, Worktree}

  @fixtures Path.expand("../fixtures/bug_reports", __DIR__)

  setup do
    repo = Path.join(System.tmp_dir!(), "rfp_bug_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "feature/014-login-timeout"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    File.mkdir_p!(Path.join(repo, "lib"))
    File.write!(Path.join(repo, "lib/login.ex"), "old\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "init"])

    on_exit(fn ->
      FakeAcp.reset()
      File.rm_rf(repo)
    end)

    feature = %Feature{
      id: "014",
      number: 14,
      spec_number: 14,
      slug: "login-timeout",
      path: "specs/autonomous/ad-hoc/014-login-timeout.md",
      workflow: :bugfix
    }

    worktree = %Worktree{
      path: repo,
      branch: "feature/014-login-timeout",
      repo: repo,
      feature_id: "014"
    }

    %{repo: repo, feature: feature, worktree: worktree}
  end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp fixture(name), do: File.read!(Path.join(@fixtures, name))

  defp scripted(steps), do: FakeAcp.configure([%{steps: steps ++ [%{text: "done"}]}])

  defp write(feature, kind, fixture, attempt \\ 1),
    do: %{write_file: %{path: BugDir.file(feature, attempt, kind), content: fixture(fixture)}}

  defp run(ctx, phase, params \\ %{}) do
    {extra, params} = Map.pop(params, :state, %{})

    state =
      Map.merge(
        %{
          feature: ctx.feature,
          worktree: ctx.worktree,
          layout: nil,
          session_id: nil,
          ledger: nil,
          cost_total: 0.0,
          history: [],
          resume_phase: nil,
          resume_prompt: nil
        },
        extra
      )

    {:ok, update} =
      RunFeaturePhase.run(Map.merge(%{phase: phase, bugfix_attempt: 1}, params), %{
        agent: %{state: state}
      })

    update
  end

  defp put_report(ctx, kind, name, attempt \\ 1) do
    path = Path.join(ctx.repo, BugDir.file(ctx.feature, attempt, kind))
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, fixture(name))
    path
  end

  describe "report signals (T027)" do
    for {phase, kind, name, key, value} <- [
          {:assess, :assessment, "assessment_valid.md", :verdict, :valid},
          {:review, :review, "review_approve.md", :decision, :approve},
          {:fix, :fix, "fix_applied.md", :status, :applied},
          {:test, :test, "test_verified.md", :result, :verified}
        ] do
      test "#{phase} reads its attempt's report into signals.bug", ctx do
        scripted([write(ctx.feature, unquote(kind), unquote(name))])
        update = run(ctx, unquote(phase))

        assert update.last_outcome == :ok
        assert update.last_signals.bug[unquote(key)] == unquote(value)
        refute Map.has_key?(update.last_signals, :missing_artifact)
      end
    end

    test "the second attempt reads the second attempt's directory", ctx do
      scripted([write(ctx.feature, :assessment, "assessment_invalid.md", 2)])
      update = run(ctx, :assess, %{bugfix_attempt: 2})

      assert update.last_signals.bug.verdict == :invalid
    end

    test "a missing report is a missing artifact, not an unfilled one", ctx do
      scripted([])
      update = run(ctx, :assess)

      assert update.last_signals.missing_artifact ==
               ".specify/bugs/014-login-timeout/assessment.md"

      refute Map.has_key?(update.last_signals, :unfilled_artifact?)
    end

    test "a skeleton report is an unfilled artifact", ctx do
      scripted([write(ctx.feature, :assessment, "assessment_skeleton.md")])
      update = run(ctx, :assess)

      assert update.last_signals.unfilled_artifact?

      assert update.last_signals.missing_artifact ==
               ".specify/bugs/014-login-timeout/assessment.md (unfilled template)"

      refute Map.has_key?(update.last_signals, :bug)
    end
  end

  describe "missing dependencies (063, research R6)" do
    for phase <- [:assess, :fix, :test] do
      test "#{phase} reads them from the attempt's needs-human.md", ctx do
        scripted([
          %{
            write_file: %{
              path: BugDir.file(ctx.feature, 1, :needs_human),
              content: "## NEEDS HUMAN\n\n- `libpq-dev` — headers\n"
            }
          }
        ])

        update = run(ctx, unquote(phase))
        assert update.last_signals.missing_dependencies == ["libpq-dev"]
      end
    end

    test "the session is told to write there, not to a spec", ctx do
      scripted([])
      run(ctx, :fix)
      prompt = FakeAcp.last_prompt()

      assert prompt =~ ".specify/bugs/014-login-timeout/needs-human.md"
      refute prompt =~ "feature's `spec.md`"
    end
  end

  describe "report clearing before a session (T029, FR-020a)" do
    test "removes this phase's and later reports, keeps earlier ones", ctx do
      assessment = put_report(ctx, :assessment, "assessment_valid.md")
      review = put_report(ctx, :review, "review_approve.md")
      fix = put_report(ctx, :fix, "fix_applied.md")
      test_report = put_report(ctx, :test, "test_verified.md")

      scripted([])
      run(ctx, :fix)

      assert File.exists?(assessment)
      assert File.exists?(review)
      refute File.exists?(fix)
      refute File.exists?(test_report)
    end

    test "a retry after an unfilled assessment starts with no report of the attempt", ctx do
      assessment = put_report(ctx, :assessment, "assessment_skeleton.md")
      scripted([])
      update = run(ctx, :assess)

      refute File.exists?(assessment)
      refute Map.has_key?(update.last_signals, :unfilled_artifact?)
    end

    test "leaves another attempt's reports alone", ctx do
      earlier = put_report(ctx, :assessment, "assessment_valid.md", 1)
      scripted([])
      run(ctx, :assess, %{bugfix_attempt: 2})

      assert File.exists?(earlier)
    end
  end

  describe "guidance scope (072, FR-022)" do
    @guidance "the timeout is in the proxy, not the client"

    defp guided(ctx, phase, resume_phase, resume_attempt, params \\ %{}) do
      kind = BugDir.report_kind(phase)

      fixture =
        Map.fetch!(
          %{
            assessment: "assessment_valid.md",
            review: "review_approve.md",
            fix: "fix_applied.md",
            test: "test_verified.md"
          },
          kind
        )

      attempt = Map.get(params, :bugfix_attempt, 1)

      FakeAcp.configure([%{steps: [write(ctx.feature, kind, fixture, attempt), %{text: "done"}]}])

      run(
        ctx,
        phase,
        Map.merge(
          %{
            state: %{
              resume_phase: resume_phase,
              resume_prompt: @guidance,
              resume_attempt: resume_attempt
            }
          },
          params
        )
      )

      List.last(FakeAcp.prompts())
    end

    test "resumed at test of attempt 1: the test session gets it, and so does a re-fix fix",
         ctx do
      assert guided(ctx, :test, :test, 1) =~ @guidance

      assert guided(ctx, :fix, :test, 1, %{bugfix_refix: 1, bugfix_max_refixes: 1}) =~ @guidance
    end

    test "resumed at test: the attempt's fix before any re-fix, and its assess, get none", ctx do
      refute guided(ctx, :fix, :test, 1) =~ @guidance
      refute guided(ctx, :assess, :test, 1) =~ @guidance
    end

    test "resumed at fix: every fix session of that attempt gets it, re-fixes included", ctx do
      assert guided(ctx, :fix, :fix, 1) =~ @guidance
      assert guided(ctx, :fix, :fix, 1, %{bugfix_refix: 1, bugfix_max_refixes: 1}) =~ @guidance
      refute guided(ctx, :test, :fix, 1) =~ @guidance
    end

    test "no session of a later attempt gets it, even for the resumed phase", ctx do
      for phase <- [:assess, :review, :fix, :test] do
        refute guided(ctx, phase, phase, 1, %{bugfix_attempt: 2}) =~ @guidance, "#{phase}"
      end
    end

    test "resumed at assess of attempt 2: that attempt's assess gets it, no other phase", ctx do
      assert guided(ctx, :assess, :assess, 2, %{bugfix_attempt: 2}) =~ @guidance
      refute guided(ctx, :review, :assess, 2, %{bugfix_attempt: 2}) =~ @guidance
    end

    test "a resume with no attempt recorded is attempt 1, as for a fresh bug fix", ctx do
      assert guided(ctx, :assess, :assess, nil) =~ @guidance
    end
  end

  describe "re-fix sessions (072, T029)" do
    test "a fix clears the canonical reports but leaves the archived ones of the re-fix", ctx do
      fix = put_report(ctx, :fix, "fix_applied.md")
      test_report = put_report(ctx, :test, "test_only_new_test.md")

      [{_, archived_fix}, {_, archived_test}] = BugDir.archive_names(ctx.feature, 1, 1)
      File.rename!(fix, Path.join(ctx.repo, archived_fix))
      File.rename!(test_report, Path.join(ctx.repo, archived_test))

      # A session that reads the archive before it writes: the canonical names are gone.
      put_report(ctx, :fix, "fix_applied.md")
      put_report(ctx, :test, "test_only_new_test.md")

      scripted([])
      run(ctx, :fix, %{bugfix_refix: 1, bugfix_max_refixes: 1})

      refute File.exists?(fix)
      refute File.exists?(test_report)
      assert File.exists?(Path.join(ctx.repo, archived_fix))
      assert File.exists?(Path.join(ctx.repo, archived_test))
    end

    test "the re-fix evidence block names the archived reports of that re-fix", ctx do
      scripted([write(ctx.feature, :fix, "fix_applied.md")])
      update = run(ctx, :fix, %{bugfix_refix: 2, bugfix_max_refixes: 3})

      assert update.last_outcome == :ok
      [prompt] = FakeAcp.prompts()
      assert prompt =~ "Re-fix 2"
      assert prompt =~ ".specify/bugs/014-login-timeout/test.refix-2.md"
      assert prompt =~ ".specify/bugs/014-login-timeout/fix.refix-2.md"
    end

    test "a session with no re-fix and the settings off gets no routing fragment", ctx do
      scripted([write(ctx.feature, :fix, "fix_applied.md")])
      run(ctx, :fix)

      [prompt] = FakeAcp.prompts()
      refute prompt =~ "Re-fix"
      refute prompt =~ "Test files in the fix report"
    end

    test "the test report's markers are read into the signal", ctx do
      scripted([write(ctx.feature, :test, "test_only_new_test.md")])
      update = run(ctx, :test, %{bugfix_max_refixes: 1})

      assert %{reassess: :no, checks: checks} = update.last_signals.bug
      assert Enum.find(checks, &(&1.kind == :new_tests)).fix_tests == ["tests/test_retry.py"]
    end
  end

  describe "source changes by assess and review (T030, FR-009a)" do
    for {phase, kind, name} <- [
          {:assess, :assessment, "assessment_valid.md"},
          {:review, :review, "review_approve.md"}
        ] do
      test "#{phase}: writing only the report is in scope, seed left uncommitted", ctx do
        seed = Path.join(ctx.repo, ctx.feature.path)
        File.mkdir_p!(Path.dirname(seed))
        File.write!(seed, "seed\n")

        scripted([write(ctx.feature, unquote(kind), unquote(name))])
        update = run(ctx, unquote(phase))

        assert update.last_signals.out_of_scope == []
      end

      test "#{phase}: an edit, a new file and a commit outside the reports are listed", ctx do
        scripted([
          write(ctx.feature, unquote(kind), unquote(name)),
          %{write_file: %{path: "lib/login.ex", content: "new\n"}},
          %{write_file: %{path: "lib/added.ex", content: "x\n"}},
          %{write_file: %{path: "committed.txt", content: "x\n"}},
          %{shell: ["git", "add", "committed.txt"]},
          %{shell: ["git", "commit", "-q", "-m", "stray"]}
        ])

        update = run(ctx, unquote(phase))

        assert update.last_signals.out_of_scope ==
                 ["committed.txt", "lib/added.ex", "lib/login.ex"]
      end
    end

    test "a further edit to an already-dirty file is seen", ctx do
      File.write!(Path.join(ctx.repo, "lib/login.ex"), "dirty before\n")
      scripted([%{write_file: %{path: "lib/login.ex", content: "dirtier\n"}}])

      assert run(ctx, :assess).last_signals.out_of_scope == ["lib/login.ex"]
    end

    test "fix is not checked", ctx do
      scripted([
        write(ctx.feature, :fix, "fix_applied.md"),
        %{write_file: %{path: "lib/login.ex", content: "new\n"}}
      ])

      refute Map.has_key?(run(ctx, :fix).last_signals, :out_of_scope)
    end
  end
end
