defmodule Autonomous.Actions.RunFeaturePhaseTest do
  # async: false — the fake ACP agent is installed through the global :jido_harness provider config.
  use ExUnit.Case, async: false

  alias Autonomous.Actions.RunFeaturePhase
  alias Autonomous.{Config, FakeAcp, Feature, PhaseRequest}

  setup do
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  defp use_scenario(name, opts \\ []), do: FakeAcp.use(name, opts)

  defp context(state_overrides \\ %{}) do
    base = %{
      feature: %Feature{id: "001", number: 1, slug: "s", path: "p.md"},
      worktree: nil,
      layout: nil,
      session_id: nil,
      ledger: nil,
      cost_total: 0.0,
      history: [],
      resume_phase: nil,
      resume_prompt: nil
    }

    %{agent: %{state: Map.merge(base, state_overrides)}}
  end

  test "resume_prompt re-injects on every retry of the resumed phase" do
    use_scenario(:default)

    ctx =
      context(%{
        resume_phase: :analyze,
        resume_prompt: "resolved: use integer cents"
      })

    assert {:ok, _} = RunFeaturePhase.run(%{phase: :analyze}, ctx)
    assert {:ok, _} = RunFeaturePhase.run(%{phase: :analyze}, ctx)
    assert [prompt1, prompt2] = FakeAcp.prompts()

    for prompt <- [prompt1, prompt2] do
      assert prompt =~ "Operator guidance (resume): resolved: use integer cents"
    end

    assert prompt1 == prompt2
  end

  # A chunked implement resume: guidance lands on the first dispatched
  # task-phase and on the sweep (the session that owns the leftovers an
  # operator is usually resuming for), never on the task-phases in between.
  test "resume_prompt reaches the first chunk and the sweep, not middle task-phases" do
    use_scenario(:default)

    ctx = context(%{resume_phase: :implement, resume_prompt: "T105: defer M3/M4/M7"})
    tp = %Autonomous.TaskPlan.TaskPhase{ordinal: 1, number: "1", title: "Setup", tasks: []}
    task = %Autonomous.TaskPlan.Task{id: "T105", text: "manual scenarios", line: 1}

    calls = [
      {%{phase: :implement, scope: {:task_phase, tp}, first_chunk: true}, true},
      {%{phase: :implement, scope: {:task_phase, tp}}, false},
      {%{phase: :implement, scope: {:sweep, [task]}}, true}
    ]

    for {params, expected?} <- calls do
      assert {:ok, _} = RunFeaturePhase.run(params, ctx)
      prompt = FakeAcp.last_prompt()
      assert prompt =~ "Operator guidance (resume): T105: defer M3/M4/M7" == expected?
    end
  end

  # 039: no session built for RunFeaturePhase carries the retired
  # AUTONOMOUS_ORCHESTRATED/AUTONOMOUS_CONTAINMENT_PROFILE markers — verified
  # end-to-end through the real PhaseRequest.build/3 and the harness, by what the
  # (fake) agent process actually received.
  describe "no containment env markers (039)" do
    setup do
      use_scenario(:default)
      :ok
    end

    test "a phase session carries neither retired marker" do
      assert {:ok, _} = RunFeaturePhase.run(%{phase: :analyze}, context(%{}))
      env = FakeAcp.last_env()
      refute Map.has_key?(env, "AUTONOMOUS_ORCHESTRATED")
      refute Map.has_key?(env, "AUTONOMOUS_CONTAINMENT_PROFILE")
    end

    test "an implement chunk session (scoped) carries neither either" do
      tp = %Autonomous.TaskPlan.TaskPhase{ordinal: 1, number: "1", title: "Setup", tasks: []}

      assert {:ok, _} =
               RunFeaturePhase.run(%{phase: :implement, scope: {:task_phase, tp}}, context(%{}))

      env = FakeAcp.last_env()
      refute Map.has_key?(env, "AUTONOMOUS_ORCHESTRATED")
      refute Map.has_key?(env, "AUTONOMOUS_CONTAINMENT_PROFILE")
    end
  end

  @all_phases [:specify, :clarify, :plan, :tasks, :analyze, :implement]

  test "resume guidance reaches only the resume phase, never downstream" do
    use_scenario(:default)

    ctx = context(%{resume_phase: :clarify, resume_prompt: "use REST, not GraphQL"})

    prompts =
      for phase <- @all_phases, into: %{} do
        assert {:ok, _} = RunFeaturePhase.run(%{phase: phase}, ctx)
        prompt = FakeAcp.last_prompt()
        {phase, prompt}
      end

    assert prompts[:clarify] =~ "Operator guidance (resume): use REST, not GraphQL"

    for phase <- @all_phases, phase != :clarify do
      refute prompts[phase] =~ "use REST, not GraphQL"
    end
  end

  test "a fresh run (no resume state) builds byte-identical prompts on every phase" do
    use_scenario(:default)

    ctx = context()
    feature = ctx.agent.state.feature

    for phase <- @all_phases do
      assert {:ok, _} = RunFeaturePhase.run(%{phase: phase}, ctx)
      prompt = FakeAcp.last_prompt()

      expected = PhaseRequest.build(feature, phase, cwd: Config.repo()).prompt
      assert prompt == expected
    end
  end

  test "a scoped implement request defers the artifact gate to ChunkRunner's roll-up" do
    use_scenario(:default)

    tmp = Path.join(System.tmp_dir!(), "rfp_scope_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    System.cmd("git", ["init"], cd: tmp)
    on_exit(fn -> File.rm_rf(tmp) end)

    ctx = context(%{worktree: %{path: tmp}})

    # no scope: the artifact gate reports the missing implementation
    assert {:ok, update} = RunFeaturePhase.run(%{phase: :implement}, ctx)
    assert update.last_signals == %{missing_artifact: "implementation changes"}

    tp = %Autonomous.TaskPlan.TaskPhase{
      ordinal: 1,
      number: "1",
      title: "Setup",
      tasks: []
    }

    # scoped: the gate is deferred — always {:ok, %{}}
    assert {:ok, update2} =
             RunFeaturePhase.run(%{phase: :implement, scope: {:task_phase, tp}}, ctx)

    assert update2.last_signals == %{}
  end

  # A stacked worktree carries every earlier feature's specs/ directory. These
  # cases pin that the gates ask about the feature being built, not about
  # whatever `specs/**` happens to match first (which is reliably the oldest
  # feature, since Path.wildcard/1 sorts).
  describe "gates in a stacked worktree" do
    defp stacked_worktree(opts) do
      tmp = Path.join(System.tmp_dir!(), "rfp_stack_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)

      # The inherited feature: complete, and carrying a NEEDS HUMAN marker
      # because it escalated when it ran.
      File.mkdir_p!(Path.join(tmp, "specs/001-core"))
      File.write!(Path.join(tmp, "specs/001-core/plan.md"), "# 001 plan\n")
      File.write!(Path.join(tmp, "specs/001-core/tasks.md"), "- [x] T001\n")

      File.write!(
        Path.join(tmp, "specs/001-core/spec.md"),
        "# 001\n\n## NEEDS HUMAN\n\nmonth-end proration is ambiguous\n"
      )

      Enum.each(Keyword.get(opts, :own_files, []), fn {leaf, body} ->
        File.mkdir_p!(Path.join(tmp, "specs/002-next"))
        File.write!(Path.join([tmp, "specs/002-next", leaf]), body)
      end)

      tmp
    end

    defp with_capturing_sdk do
      use_scenario(:default)
    end

    defp feature_002_ctx(tmp) do
      context(%{
        worktree: %{path: tmp},
        feature: %Feature{id: "002", number: 2, slug: "next", path: "002.md"}
      })
    end

    test "the plan gate is not satisfied by an inherited feature's plan.md" do
      with_capturing_sdk()
      tmp = stacked_worktree(own_files: [])

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :plan}, feature_002_ctx(tmp))

      # 001's plan.md exists and would have satisfied a specs/**/plan.md glob.
      assert File.regular?(Path.join(tmp, "specs/001-core/plan.md"))

      assert update.last_signals == %{
               missing_artifact: "plan.md",
               artifact_absent_at_start?: true
             }
    end

    test "the plan gate passes on the feature's own plan.md" do
      with_capturing_sdk()
      tmp = stacked_worktree(own_files: [{"plan.md", "# 002 plan\n"}])

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :plan}, feature_002_ctx(tmp))
      assert update.last_signals == %{artifact_absent_at_start?: false}
    end

    test "the tasks gate is not satisfied by an inherited feature's tasks.md" do
      with_capturing_sdk()
      tmp = stacked_worktree(own_files: [])

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :tasks}, feature_002_ctx(tmp))

      assert update.last_signals == %{
               missing_artifact: "tasks.md",
               artifact_absent_at_start?: true
             }
    end

    test "the clarify gate does not escalate on a marker left in another feature's spec" do
      with_capturing_sdk()
      tmp = stacked_worktree(own_files: [{"spec.md", "# 002\n\nall clear\n"}])

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :clarify}, feature_002_ctx(tmp))

      # 001's spec.md carries the marker; scanning specs/**/spec.md escalated
      # every descendant of an escalated feature forever.
      assert File.read!(Path.join(tmp, "specs/001-core/spec.md")) =~ "## NEEDS HUMAN"
      assert update.last_signals == %{needs_human?: false}
    end

    test "the clarify gate still escalates on a marker in the feature's own spec" do
      with_capturing_sdk()
      tmp = stacked_worktree(own_files: [{"spec.md", "# 002\n\n## NEEDS HUMAN\n\nwhich tz?\n"}])

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :clarify}, feature_002_ctx(tmp))
      assert update.last_signals == %{needs_human?: true}
    end
  end

  # Feature 022 net one (FR-009/FR-010/FR-011): an ambiguous own-prefix match
  # is unresolved, exactly like a wholly missing directory — it must never
  # settle on either candidate, even when one of them is a real, otherwise
  # legitimate-looking directory for this feature's own numeric prefix.
  describe "an ambiguous own-prefix match reads as unresolved (feature 022 net one)" do
    defp ambiguous_worktree(opts) do
      tmp = Path.join(System.tmp_dir!(), "rfp_ambiguous_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)

      # Two directories sharing the feature's "002-" prefix, neither the exact
      # `002-<slug>` name — candidate 1 never matches, candidate 3 sees two.
      File.mkdir_p!(Path.join(tmp, "specs/002-next"))
      File.mkdir_p!(Path.join(tmp, "specs/002-next-alt"))

      Enum.each(Keyword.get(opts, :files, []), fn {dir, leaf, body} ->
        File.write!(Path.join([tmp, "specs/#{dir}", leaf]), body)
      end)

      tmp
    end

    defp feature_orphan_ctx(tmp) do
      context(%{
        worktree: %{path: tmp},
        feature: %Feature{id: "002", number: 2, slug: "orphan", path: "002.md"}
      })
    end

    test "the plan gate treats it as missing, not as either candidate's file" do
      with_capturing_sdk()
      tmp = ambiguous_worktree(files: [{"002-next", "plan.md", "# plan\n"}])

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :plan}, feature_orphan_ctx(tmp))

      assert File.regular?(Path.join(tmp, "specs/002-next/plan.md"))

      assert update.last_signals == %{
               missing_artifact: "plan.md",
               artifact_absent_at_start?: true
             }
    end

    test "the clarify gate does not escalate on a marker in either ambiguous candidate" do
      with_capturing_sdk()

      tmp =
        ambiguous_worktree(
          files: [{"002-next-alt", "spec.md", "# spec\n\n## NEEDS HUMAN\n\nwhich one?\n"}]
        )

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :clarify}, feature_orphan_ctx(tmp))

      assert File.read!(Path.join(tmp, "specs/002-next-alt/spec.md")) =~ "## NEEDS HUMAN"
      assert update.last_signals == %{needs_human?: false}
    end
  end

  test "a session that cannot start is folded into an :error outcome carrying the death (no crash, no cost)" do
    use_scenario(:died_at_start)

    assert {:ok, update} = RunFeaturePhase.run(%{phase: :specify}, context())
    assert update.last_outcome == :error
    assert %{session_died: %{kind: :start_failed}} = update.last_signals
    assert update.last_result.error |> elem(0) == :session_died
    assert [%{phase: :specify, outcome: :error}] = update.history
  end

  describe "the plan gate reads substance, not just existence" do
    defp planned_worktree(plan_body, template_body) do
      tmp = Path.join(System.tmp_dir!(), "rfp_subst_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/001-s"))
      File.mkdir_p!(Path.join(tmp, ".specify/templates"))
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)

      File.write!(Path.join(tmp, ".specify/templates/plan-template.md"), template_body)
      if plan_body, do: File.write!(Path.join(tmp, "specs/001-s/plan.md"), plan_body)
      tmp
    end

    @template File.read!(Path.expand("../fixtures/templates/plan-template.md", __DIR__))

    test "an untouched template copy fails the gate as an unfilled artifact" do
      use_scenario(:default)

      tmp = planned_worktree(@template, @template)
      ctx = context(%{worktree: %{path: tmp}})

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :plan}, ctx)

      assert update.last_signals == %{
               missing_artifact: "plan.md (unfilled template)",
               unfilled_artifact?: true,
               artifact_absent_at_start?: false
             }
    end

    test "a real plan still passes, template on disk or not" do
      use_scenario(:default)

      tmp = planned_worktree("# Plan: real\n\nWe will use Elixir.\n", @template)
      ctx = context(%{worktree: %{path: tmp}})

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :plan}, ctx)
      assert update.last_signals == %{artifact_absent_at_start?: false}
    end
  end

  describe "the incomplete-session gate" do
    defp with_stranding_sdk do
      use_scenario(:stranded)
    end

    test "an ungated phase that ends with work outstanding is an error" do
      with_stranding_sdk()

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :clarify}, context())
      assert update.last_outcome == :error
      assert update.last_signals == %{outstanding_work?: true}
    end

    test "a gated phase whose artifact is filled in is left alone" do
      with_stranding_sdk()

      tmp = Path.join(System.tmp_dir!(), "rfp_strand_ok_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/001-s"))
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)
      File.write!(Path.join(tmp, "specs/001-s/plan.md"), "# Plan: real\n\nElixir.\n")

      assert {:ok, update} =
               RunFeaturePhase.run(%{phase: :plan}, context(%{worktree: %{path: tmp}}))

      assert update.last_outcome == :ok
      assert update.last_signals == %{artifact_absent_at_start?: false}
    end

    test "a gated phase whose artifact is missing reports the incomplete session" do
      with_stranding_sdk()

      tmp = Path.join(System.tmp_dir!(), "rfp_strand_bad_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/001-s"))
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)

      assert {:ok, update} =
               RunFeaturePhase.run(%{phase: :plan}, context(%{worktree: %{path: tmp}}))

      assert update.last_outcome == :error
      assert update.last_signals == %{outstanding_work?: true, artifact_absent_at_start?: true}
    end

    test "a scoped implement chunk is never pre-empted — the roll-up owns that gate" do
      with_stranding_sdk()

      tmp = Path.join(System.tmp_dir!(), "rfp_strand_chunk_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)

      tp = %Autonomous.TaskPlan.TaskPhase{
        ordinal: 1,
        number: "1",
        title: "Setup",
        tasks: []
      }

      assert {:ok, update} =
               RunFeaturePhase.run(
                 %{phase: :implement, scope: {:task_phase, tp}},
                 context(%{worktree: %{path: tmp}})
               )

      assert update.last_outcome == :ok
      assert update.last_signals == %{}
    end
  end

  describe "the background-wait gate (032, US1)" do
    defp with_backgrounding_sdk do
      use_scenario(:backgrounded, command: "npm run test:e2e")
    end

    defp tmp_repo(tag) do
      tmp = Path.join(System.tmp_dir!(), "rfp_bg_#{tag}_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/001-s"))
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)
      tmp
    end

    test "an ungated phase is an error carrying the stranded command" do
      with_backgrounding_sdk()

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :clarify}, context())
      assert update.last_outcome == :error
      assert update.last_signals == %{outstanding_work?: true, backgrounded: ["npm run test:e2e"]}
    end

    test "suppressed for plan when its artifact gate is satisfied" do
      with_backgrounding_sdk()
      tmp = tmp_repo("plan_ok")
      File.write!(Path.join(tmp, "specs/001-s/plan.md"), "# Plan: real\n\nElixir.\n")

      assert {:ok, update} =
               RunFeaturePhase.run(%{phase: :plan}, context(%{worktree: %{path: tmp}}))

      assert update.last_outcome == :ok
      refute Map.has_key?(update.last_signals, :backgrounded)
    end

    test "not suppressed for plan when its artifact is missing" do
      with_backgrounding_sdk()
      tmp = tmp_repo("plan_bad")

      assert {:ok, update} =
               RunFeaturePhase.run(%{phase: :plan}, context(%{worktree: %{path: tmp}}))

      assert update.last_outcome == :error
      assert update.last_signals.backgrounded == ["npm run test:e2e"]
    end

    test "never suppressed for a scoped implement chunk" do
      with_backgrounding_sdk()
      tmp = tmp_repo("chunk")

      tp = %Autonomous.TaskPlan.TaskPhase{ordinal: 1, number: "1", title: "Setup", tasks: []}

      assert {:ok, update} =
               RunFeaturePhase.run(
                 %{phase: :implement, scope: {:task_phase, tp}},
                 context(%{worktree: %{path: tmp}})
               )

      assert update.last_outcome == :error
      assert update.last_signals.backgrounded == ["npm run test:e2e"]
    end

    test "a session without backgrounding is unchanged" do
      use_scenario(:default)

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :clarify}, context())
      assert update.last_outcome == :ok
      assert update.last_signals == %{needs_human?: false}
    end

    test "background_retry reaches the prompt as the corrective note" do
      use_scenario(:default)

      assert {:ok, _} =
               RunFeaturePhase.run(
                 %{phase: :implement, background_retry: ["npm run test:e2e"]},
                 context()
               )

      prompt = FakeAcp.last_prompt()
      assert prompt =~ "Retry note"
      assert prompt =~ "- npm run test:e2e"
    end
  end

  describe "artifact_absent_at_start? probe (net two arming signal)" do
    setup do
      use_scenario(:default)
      :ok
    end

    for phase <- [:specify, :plan, :tasks] do
      test "set for armed phase #{phase} when the worktree exists and the artifact is absent" do
        tmp = Path.join(System.tmp_dir!(), "rfp_probe_#{System.unique_integer([:positive])}")
        File.mkdir_p!(tmp)
        System.cmd("git", ["init"], cd: tmp)
        on_exit(fn -> File.rm_rf(tmp) end)

        assert {:ok, update} =
                 RunFeaturePhase.run(%{phase: unquote(phase)}, context(%{worktree: %{path: tmp}}))

        assert update.last_signals.artifact_absent_at_start? == true
      end
    end

    for {phase, leaf} <- [specify: "spec.md", plan: "plan.md", tasks: "tasks.md"] do
      test "clear for armed phase #{phase} when the artifact is already present at start" do
        tmp = Path.join(System.tmp_dir!(), "rfp_probe_#{System.unique_integer([:positive])}")
        File.mkdir_p!(Path.join(tmp, "specs/001-s"))
        System.cmd("git", ["init"], cd: tmp)
        on_exit(fn -> File.rm_rf(tmp) end)
        File.write!(Path.join(tmp, "specs/001-s/#{unquote(leaf)}"), "content\n")

        assert {:ok, update} =
                 RunFeaturePhase.run(%{phase: unquote(phase)}, context(%{worktree: %{path: tmp}}))

        assert update.last_signals.artifact_absent_at_start? == false
      end
    end

    for phase <- [:clarify, :analyze, :implement, :converge] do
      test "never set for unarmed phase #{phase}, worktree or not" do
        tmp = Path.join(System.tmp_dir!(), "rfp_probe_#{System.unique_integer([:positive])}")
        File.mkdir_p!(tmp)
        System.cmd("git", ["init"], cd: tmp)
        on_exit(fn -> File.rm_rf(tmp) end)

        assert {:ok, with_wt} =
                 RunFeaturePhase.run(%{phase: unquote(phase)}, context(%{worktree: %{path: tmp}}))

        refute Map.has_key?(with_wt.last_signals, :artifact_absent_at_start?)

        assert {:ok, without_wt} = RunFeaturePhase.run(%{phase: unquote(phase)}, context())
        refute Map.has_key?(without_wt.last_signals, :artifact_absent_at_start?)
      end
    end

    test "not set for an armed phase when there is no worktree (dry run)" do
      assert {:ok, update} = RunFeaturePhase.run(%{phase: :plan}, context())
      refute Map.has_key?(update.last_signals, :artifact_absent_at_start?)
    end

    test "unaffected by the artifact gate's own verdict — set even when the gate fails" do
      tmp = Path.join(System.tmp_dir!(), "rfp_probe_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)

      assert {:ok, update} =
               RunFeaturePhase.run(%{phase: :tasks}, context(%{worktree: %{path: tmp}}))

      assert update.last_signals.missing_artifact == "tasks.md"
      assert update.last_signals.artifact_absent_at_start? == true
    end
  end

  describe "branch drift (027, US2)" do
    test "a session that leaves the orchestrator's branch fails the phase with drift naming both branches" do
      use_scenario(:default)

      tmp = Path.join(System.tmp_dir!(), "rfp_drift_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      {_, 0} = System.cmd("git", ["init", "-b", "feature/001-s"], cd: tmp)
      File.write!(Path.join(tmp, "README.md"), "seed\n")
      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "add", "-A"], cd: tmp)

      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-m", "seed"],
        cd: tmp
      )

      on_exit(fn -> File.rm_rf(tmp) end)

      # The stubbed harness session's own effect: it moved HEAD off the branch
      # the orchestrator expects — exactly what the mod-player incident's
      # target-side hook did mid-`specify`.
      {_, 0} = System.cmd("git", ["checkout", "-b", "other"], cd: tmp)

      worktree = %Autonomous.Worktree{
        path: tmp,
        branch: "feature/001-s",
        repo: tmp,
        feature_id: "001"
      }

      assert {:ok, update} =
               RunFeaturePhase.run(%{phase: :clarify}, context(%{worktree: worktree}))

      assert update.last_outcome == :error

      assert update.last_signals == %{
               branch_drift: %{expected: "feature/001-s", observed: "other"}
             }
    end

    test "a detached HEAD counts as drift too" do
      use_scenario(:default)

      tmp =
        Path.join(System.tmp_dir!(), "rfp_drift_detached_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp)
      {_, 0} = System.cmd("git", ["init", "-b", "feature/001-s"], cd: tmp)
      File.write!(Path.join(tmp, "README.md"), "seed\n")
      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "add", "-A"], cd: tmp)

      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-m", "seed"],
        cd: tmp
      )

      on_exit(fn -> File.rm_rf(tmp) end)
      {_, 0} = System.cmd("git", ["checkout", "--detach", "HEAD"], cd: tmp)

      worktree = %Autonomous.Worktree{
        path: tmp,
        branch: "feature/001-s",
        repo: tmp,
        feature_id: "001"
      }

      assert {:ok, update} =
               RunFeaturePhase.run(%{phase: :clarify}, context(%{worktree: worktree}))

      assert update.last_outcome == :error

      assert %{branch_drift: %{expected: "feature/001-s", observed: {:detached, _sha}}} =
               update.last_signals
    end

    test "a session that stayed on the expected branch is unaffected" do
      use_scenario(:default)

      tmp = Path.join(System.tmp_dir!(), "rfp_no_drift_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      System.cmd("git", ["init", "-b", "feature/001-s"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)

      worktree = %Autonomous.Worktree{
        path: tmp,
        branch: "feature/001-s",
        repo: tmp,
        feature_id: "001"
      }

      assert {:ok, update} =
               RunFeaturePhase.run(%{phase: :clarify}, context(%{worktree: worktree}))

      refute Map.has_key?(update.last_signals, :branch_drift)
      assert update.last_outcome == :ok
    end
  end

  describe "the missing-dependency gate (063)" do
    defp md_worktree(body) do
      tmp = Path.join(System.tmp_dir!(), "rfp_md_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/001-s"))
      File.write!(Path.join(tmp, "specs/001-s/spec.md"), body)
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)
      %{path: tmp}
    end

    defp use_capturing_sdk(name \\ :default) do
      if name == :backgrounded,
        do: use_scenario(:backgrounded, command: "npm run test:e2e"),
        else: use_scenario(name)
    end

    @md_body "# spec\n\n## NEEDS HUMAN\n\n- `libpq-dev` — headers\n"

    test "a whole-list implement session that left the section signals the names" do
      use_capturing_sdk()
      ctx = context(%{worktree: md_worktree(@md_body)})

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :implement}, ctx)
      assert update.last_outcome == :ok
      assert update.last_signals == %{missing_dependencies: ["libpq-dev"]}
    end

    test "a scoped implement chunk signals it too (the chunk's deferred gate does not hide it)" do
      use_capturing_sdk()
      ctx = context(%{worktree: md_worktree(@md_body)})

      tp = %Autonomous.TaskPlan.TaskPhase{ordinal: 1, number: "1", title: "Setup", tasks: []}

      assert {:ok, update} =
               RunFeaturePhase.run(%{phase: :implement, scope: {:task_phase, tp}}, ctx)

      assert update.last_signals == %{missing_dependencies: ["libpq-dev"]}
    end

    test "067: a declared capability is annotated" do
      Autonomous.DeclaredEnvFixture.declare(web: "1.65.2")
      use_capturing_sdk()
      ctx = context(%{worktree: md_worktree("## NEEDS HUMAN\n\n- `playwright`\n")})

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :converge}, ctx)

      assert update.last_signals == %{
               missing_dependencies: ["playwright"],
               declared_capabilities: [{"playwright", :web}]
             }
    end

    test "converge signals it" do
      use_capturing_sdk()
      ctx = context(%{worktree: md_worktree(@md_body)})

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :converge}, ctx)
      assert update.last_signals == %{missing_dependencies: ["libpq-dev"]}
    end

    test "a hit wins over a stranded background command" do
      use_capturing_sdk(:backgrounded)
      ctx = context(%{worktree: md_worktree(@md_body)})

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :implement}, ctx)
      assert update.last_signals == %{missing_dependencies: ["libpq-dev"]}
    end

    test "other phases never scan after their session (plan keeps its own gate)" do
      use_capturing_sdk()
      ctx = context(%{worktree: md_worktree(@md_body)})

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :plan}, ctx)
      refute Map.has_key?(update.last_signals, :missing_dependencies)
    end

    test "no marker leaves implement classification untouched" do
      use_capturing_sdk()
      ctx = context(%{worktree: md_worktree("# spec\n\nclean\n")})

      assert {:ok, update} = RunFeaturePhase.run(%{phase: :implement}, ctx)
      assert update.last_signals == %{missing_artifact: "implementation changes"}
    end
  end
end
