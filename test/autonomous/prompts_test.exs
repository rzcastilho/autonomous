defmodule Autonomous.PromptsTest do
  use ExUnit.Case, async: true

  alias Autonomous.Prompts

  test "loads each embedded prompt pack" do
    assert Prompts.load("clarify") =~ "NEEDS HUMAN"
    assert Prompts.load("analyze") =~ "findings"
    assert Prompts.load("converge") =~ "ready for human PR review"
    assert Prompts.load("plan") =~ "no template scaffolding"
  end

  test "raises on an unknown pack" do
    assert_raise ArgumentError, ~r/no prompt pack/, fn -> Prompts.load("bogus") end
  end

  describe "deadline awareness (071)" do
    alias Autonomous.{BugDir, Feature, PhaseRequest, PromptText}
    alias Autonomous.TaskPlan.TaskPhase

    @now ~U[2026-12-19 14:52:30Z]

    defp feature,
      do: %Feature{id: "001", number: 1, slug: "core", path: "/abs/docs/breakdown/001-core.md"}

    defp bug,
      do: %Feature{
        id: "014",
        number: 14,
        spec_number: 14,
        slug: "login-timeout",
        path: "/abs/docs/breakdown/014-login-timeout.md",
        workflow: :bugfix
      }

    defp every_prompt do
      opts = [now: @now, deadline_ms: 3_000_000]
      task_phase = %TaskPhase{number: 1, title: "Setup", tasks: []}

      sdd =
        for phase <- [
              :specify,
              :clarify,
              :plan,
              :tasks,
              :analyze,
              :implement,
              :converge,
              :describe
            ],
            do: {phase, PhaseRequest.build(feature(), phase, opts).prompt}

      bugfix =
        for phase <- [:assess, :review, :fix, :test],
            do: {phase, PhaseRequest.build(bug(), phase, opts).prompt}

      sdd ++
        bugfix ++
        [
          {:chunk,
           PhaseRequest.build(feature(), :implement, [scope: {:task_phase, task_phase}] ++ opts).prompt},
          {:whole_list,
           PhaseRequest.build(feature(), :implement, [scope: :whole_list] ++ opts).prompt},
          {:retry,
           PhaseRequest.build(
             feature(),
             :implement,
             [scope: :whole_list, background_retry: ["npm run test:e2e"]] ++ opts
           ).prompt},
          {:remediation,
           PhaseRequest.build_remediation(feature(), "sonnet", [prompt: "fix it"] ++ opts).prompt},
          {:init, PhaseRequest.build_init([cwd: "/wt/init"] ++ opts).prompt}
        ]
    end

    test "session_budget and report_draft are registered, with every placeholder filled" do
      budget = Prompts.load("session_budget")
      draft = Prompts.load("report_draft")

      assert PromptText.placeholders(budget) == []
      assert budget =~ "{{END_UTC}}" and budget =~ "{{BUDGET_MIN}}"
      assert draft =~ "{{REPORT_FILE}}"

      for {name, prompt} <- every_prompt() do
        refute prompt =~ "{{END_UTC}}", "#{name}"
        refute prompt =~ "{{BUDGET_MIN}}", "#{name}"
        refute prompt =~ "{{REPORT_FILE}}", "#{name}"
      end
    end

    test "the headless note holds the one-third rule and the never-start rule" do
      note = Prompts.render("headless_rule")

      assert note =~ "about a third of the time left"
      assert note =~ "write (or update) this phase's report or artifact first"
      assert note =~ "Never start a command that cannot finish before the end time"
      assert note =~ "keep it below the time left"
      assert note =~ "`timeout` on\n  the Bash call"
      assert note =~ "Never use `run_in_background`"
    end

    test "no rendered prompt advises an explicit long timeout (SC-003)" do
      for {name, prompt} <- every_prompt() do
        refute prompt =~ "explicit long", "#{name} prompt"
      end

      for path <- Path.wildcard("priv/prompts/**/*.md") do
        refute File.read!(path) =~ "explicit long", path
      end
    end

    test "the background-retry note keeps its command list and states the time-left rule" do
      prompt =
        PhaseRequest.build(feature(), :implement,
          scope: :whole_list,
          background_retry: ["npm run test:e2e", "make check"],
          now: @now,
          deadline_ms: 3_000_000
        ).prompt

      assert prompt =~ "Retry note:"
      assert prompt =~ "- npm run test:e2e\n- make check"
      assert prompt =~ "Run each of these in the\nforeground"
      assert prompt =~ "keep it below the time left before the end time"
    end

    test "bugfix assess, review, fix and test carry the draft block naming their report file" do
      for phase <- [:assess, :review, :fix, :test] do
        prompt = PhaseRequest.build(bug(), phase, now: @now, deadline_ms: 3_000_000).prompt
        file = BugDir.file(bug(), 1, BugDir.report_kind(phase))

        assert prompt =~ "Write a draft of `#{file}` early", "#{phase}"
        {draft, _} = :binary.match(prompt, "Write a draft of")
        {headless, _} = :binary.match(prompt, "This session is headless. Ending your turn")
        assert draft < headless, "#{phase}: draft block comes before the headless note"
      end
    end

    test "analyze has no draft block, only the budget (it is read-only)" do
      prompt = PhaseRequest.build(feature(), :analyze, now: @now, deadline_ms: 3_000_000).prompt

      refute prompt =~ "Write a draft of"
      assert prompt =~ "Time budget:"
    end

    test "sdd phases carry no draft block" do
      for {name, prompt} <- every_prompt(),
          name in [:specify, :plan, :tasks, :implement, :converge] do
        refute prompt =~ "Write a draft of", "#{name}"
      end
    end

    test "{{tool:Bash}} resolves in every rendered prompt" do
      for {name, prompt} <- every_prompt() do
        refute prompt =~ "{{tool:", "#{name}"
      end
    end
  end

  describe "bugfix routing prompts (072)" do
    alias Autonomous.{Feature, PhaseRequest}

    @now ~U[2026-12-19 14:52:30Z]

    defp bugfeature,
      do: %Feature{
        id: "014",
        number: 14,
        spec_number: 14,
        slug: "login-timeout",
        path: "/abs/docs/breakdown/014-login-timeout.md",
        workflow: :bugfix
      }

    defp build(phase, opts),
      do:
        PhaseRequest.build(bugfeature(), phase, [now: @now, deadline_ms: 3_000_000] ++ opts).prompt

    test "both settings off: every bugfix prompt is byte-identical to the 071 build" do
      for phase <- [:assess, :review, :fix, :test] do
        plain = build(phase, [])

        assert build(phase, bugfix_max_refixes: 0, bugfix_accept_deferred: false) == plain
        refute plain =~ "Test report markers", "#{phase}"
        refute plain =~ "Checks that cannot run before merge", "#{phase}"
        refute plain =~ "Test files in the fix report", "#{phase}"
      end
    end

    test "re-fix on: test learns the markers, fix learns to list its test files" do
      test = build(:test, bugfix_max_refixes: 1)
      assert test =~ "Test report markers"
      assert test =~ "[fix-test: <path>]"
      assert test =~ ".specify/bugs/014-login-timeout/test.md"
      refute test =~ "Checks that cannot run before merge"

      fix = build(:fix, bugfix_max_refixes: 1)
      assert fix =~ "Test files in the fix report"
      assert fix =~ ".specify/bugs/014-login-timeout/fix.md"
      refute fix =~ "Re-fix 1"

      for phase <- [:assess, :review] do
        refute build(phase, bugfix_max_refixes: 3) =~ "Test report markers"
        refute build(phase, bugfix_max_refixes: 3) =~ "Test files in the fix report"
      end
    end

    test "a re-fix fix session names the archived reports of its re-fix" do
      prompt = build(:fix, bugfix_max_refixes: 2, bugfix_refix: 2)

      assert prompt =~ "Re-fix 2"
      assert prompt =~ ".specify/bugs/014-login-timeout/test.refix-2.md"
      assert prompt =~ ".specify/bugs/014-login-timeout/fix.refix-2.md"
      refute build(:fix, bugfix_max_refixes: 2, bugfix_refix: 0) =~ "Re-fix"
      refute build(:test, bugfix_max_refixes: 2, bugfix_refix: 2) =~ "Re-fix 2"
    end

    test "the deferral fragment only with verify-after-merge, only for test" do
      with = build(:test, bugfix_accept_deferred: true)
      assert with =~ "Checks that cannot run before merge"
      assert with =~ "[deferred: <category>: <reason>]"
      assert with =~ "never deferred"
      refute with =~ "Test report markers"

      refute build(:fix, bugfix_accept_deferred: true) =~ "cannot run before merge"
    end

    test "every fragment sits before the time budget, which stays last" do
      prompt = build(:test, bugfix_max_refixes: 1, bugfix_accept_deferred: true)
      {budget, _} = :binary.match(prompt, "Time budget:")

      for marker <- ["Test report markers", "Checks that cannot run before merge"] do
        {at, _} = :binary.match(prompt, marker)
        assert at < budget, marker
      end

      refute prompt =~ "{{"
    end

    test "a spec-driven feature never gets a routing fragment" do
      sdd = %Feature{id: "001", number: 1, slug: "core", path: "/abs/docs/breakdown/001-core.md"}

      for phase <- [:specify, :plan, :implement, :converge] do
        prompt =
          PhaseRequest.build(sdd, phase,
            now: @now,
            deadline_ms: 3_000_000,
            bugfix_max_refixes: 3,
            bugfix_accept_deferred: true
          ).prompt

        refute prompt =~ "Test report markers", "#{phase}"
        refute prompt =~ "Re-fix", "#{phase}"
      end
    end
  end
end
