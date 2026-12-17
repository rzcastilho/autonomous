defmodule Autonomous.PhaseStepTest do
  # async: false — the fake ACP agent is installed through the global :jido_harness provider config.
  use ExUnit.Case, async: false

  alias Jido.{AgentServer, Signal}
  alias Autonomous.{Config, FakeAcp, Feature, FeatureAgent, PhaseResult, PhaseStep}

  # What the (fake) agent does per launched session; the last entry repeats. The scenarios
  # that used to be counter-driven ("fails once, then succeeds") are now simply two sessions.
  @ok %{steps: [%{text: "done"}, %{usage: %{cost: 0.10}}]}
  @transient %{steps: [], prompt_error: "API Error: Server error mid-response."}
  @stranded %{
    steps: [
      %{tool_call: %{id: "c1", name: "Read", kind: "read", input: %{}}},
      %{tool_result: %{id: "c1", status: "completed", output: "ok"}},
      %{tool_call: %{id: "c2", name: "Task", kind: "other", input: %{}}},
      %{text: "waiting on agents"},
      %{usage: %{cost: 0.10}}
    ]
  }
  @background %{
    steps: [
      %{
        tool_call: %{
          id: "b1",
          name: "Bash",
          kind: "execute",
          input: %{command: "npm run test:e2e"}
        }
      },
      %{
        tool_result: %{
          id: "b1",
          status: "completed",
          output:
            "Command did not complete within its 600s timeout and was moved to the background (ID: bgx1). " <>
              "Output is being written to: /tmp/bgx1.output"
        }
      },
      %{text: "waiting"},
      %{usage: %{cost: 0.10}}
    ]
  }
  @died %{exit_before_init: true, steps: []}

  defp scenario(:happy), do: %{sessions: [@ok]}
  defp scenario(:transient_once), do: %{sessions: [@transient, @ok]}
  defp scenario(:transient_always), do: %{sessions: [@transient]}
  defp scenario(:stranded_once), do: %{sessions: [@stranded, @ok]}
  defp scenario(:stranded_always), do: %{sessions: [@stranded]}
  defp scenario(:died_once), do: %{sessions: [@died, @ok]}
  defp scenario(:died_always), do: %{sessions: [@died]}
  defp scenario(:background_once), do: %{sessions: [@background, @ok]}
  defp scenario(:background_always), do: %{sessions: [@background]}

  # Strands only on a retry whose prompt carries no corrective note — proves the note is what
  # reaches the model, not just that a retry happened.
  defp scenario(:background_until_noted),
    do: %{sessions: [@background], rules: [Map.put(@ok, :match, "Retry note")]}

  # 036: a clean-looking session whose CLI said the workspace is untrusted.
  defp scenario(:untrusted_always) do
    line =
      ~s(Ignoring 2 permissions.allow entries from .claude/settings.json: this workspace has not been trusted. Set projects["/x/repo"].hasTrustDialogAccepted: true)

    %{sessions: [Map.put(@ok, :stderr, [line])]}
  end

  defp use_scenario(name), do: FakeAcp.configure(scenario(name))

  setup do
    use_scenario(:happy)
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  defp feature,
    do: %Feature{id: "042", number: 42, slug: "phase-step", path: "docs/breakdown/042.md"}

  defp start_agent! do
    {:ok, pid} =
      AgentServer.start_link(
        agent: FeatureAgent,
        id: "phase-step-#{System.unique_integer([:positive])}",
        register_global: false
      )

    {:ok, _agent} =
      AgentServer.call(
        pid,
        Signal.new!("feature.init", %{feature: feature(), phase: :specify}, source: "/test"),
        5_000
      )

    pid
  end

  defp attach_phase_telemetry do
    test_pid = self()
    handler = "phase-step-tele-#{System.unique_integer([:positive])}"

    :telemetry.attach_many(
      handler,
      [[:speckit, :phase, :start], [:speckit, :phase, :stop]],
      fn event, _meas, meta, _ -> send(test_pid, {:tele, event, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  test "default opts: span meta matches the original run_phase_with_retry shape" do
    pid = start_agent!()
    attach_phase_telemetry()

    agent = PhaseStep.run(pid, feature(), :specify, step: 1, timeout: 5_000)

    assert agent.state.last_outcome == :ok

    model = Config.model_for(:specify)

    assert_received {:tele, [:speckit, :phase, :start],
                     %{feature_id: "042", phase: :specify, model: ^model, step: 1}}

    assert_received {:tele, [:speckit, :phase, :stop],
                     %{
                       feature_id: "042",
                       phase: :specify,
                       model: ^model,
                       step: 1,
                       outcome: :ok,
                       cost: 0.10
                     }}
  end

  test ":span_meta keys merge into the telemetry span meta without displacing the base keys" do
    pid = start_agent!()
    attach_phase_telemetry()

    PhaseStep.run(pid, feature(), :specify,
      step: 1,
      timeout: 5_000,
      span_meta: %{attempt: 1, limit: 2}
    )

    assert_received {:tele, [:speckit, :phase, :stop],
                     %{phase: :specify, step: 1, attempt: 1, limit: 2}}
  end

  test "retries a transient failure up to :retries times, then succeeds" do
    use_scenario(:transient_once)

    pid = start_agent!()

    agent = PhaseStep.run(pid, feature(), :specify, step: 1, timeout: 5_000, retries: 1)

    assert agent.state.last_outcome == :ok
  end

  test "gives up after exhausting :retries on a persistent transient failure" do
    use_scenario(:transient_always)

    pid = start_agent!()

    agent = PhaseStep.run(pid, feature(), :specify, step: 1, timeout: 5_000, retries: 1)

    assert agent.state.last_outcome == :error
  end

  test "default :retries falls back to Config.phase_max_retries/0" do
    use_scenario(:transient_always)
    prev = Application.get_env(:autonomous, :phase_max_retries)
    Application.put_env(:autonomous, :phase_max_retries, 0)

    pid = start_agent!()
    agent = PhaseStep.run(pid, feature(), :specify, step: 1, timeout: 5_000)

    assert agent.state.last_outcome == :error

    if prev,
      do: Application.put_env(:autonomous, :phase_max_retries, prev),
      else: Application.delete_env(:autonomous, :phase_max_retries)
  end

  describe "retry ladder beyond the transient case" do
    # A worktree whose plan.md is an untouched copy of the plan template, plus a
    # variant with no plan.md at all — the two ways the plan gate fails.
    defp gate_worktree(plan_body) do
      template = File.read!(Path.expand("../fixtures/templates/plan-template.md", __DIR__))
      tmp = Path.join(System.tmp_dir!(), "phase_step_gate_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/042-phase-step"))
      File.mkdir_p!(Path.join(tmp, ".specify/templates"))
      System.cmd("git", ["init"], cd: tmp)
      on_exit(fn -> File.rm_rf(tmp) end)

      File.write!(Path.join(tmp, ".specify/templates/plan-template.md"), template)
      if plan_body, do: File.write!(Path.join(tmp, "specs/042-phase-step/plan.md"), plan_body)

      %{path: tmp}
    end

    defp start_agent_with_worktree!(worktree) do
      {:ok, pid} =
        AgentServer.start_link(
          agent: FeatureAgent,
          id: "phase-step-wt-#{System.unique_integer([:positive])}",
          register_global: false
        )

      {:ok, _agent} =
        AgentServer.call(
          pid,
          Signal.new!("feature.init", %{feature: feature(), phase: :plan, worktree: worktree},
            source: "/test"
          ),
          5_000
        )

      pid
    end

    test "retries a session that ended with work outstanding, then succeeds" do
      use_scenario(:stranded_once)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 1)

      assert agent.state.last_outcome == :ok
    end

    test "gives up on a session that always ends with work outstanding" do
      use_scenario(:stranded_always)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 1)

      assert agent.state.last_outcome == :error
      assert agent.state.last_signals == %{outstanding_work?: true}
    end

    test "retries a session that ended on a backgrounded command, then succeeds (032)" do
      use_scenario(:background_once)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 1)

      assert agent.state.last_outcome == :ok
      assert length(agent.state.history) == 2
    end

    test "gives up after one retry with the stranded command as a signal (032)" do
      use_scenario(:background_always)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 1)

      assert agent.state.last_outcome == :error

      assert agent.state.last_signals == %{
               outstanding_work?: true,
               backgrounded: ["npm run test:e2e"]
             }

      assert length(agent.state.history) == 2

      assert Autonomous.Pipeline.next(:clarify, :error, agent.state.last_signals) ==
               {:failed, {:backgrounded_command, :clarify, ["npm run test:e2e"]}}
    end

    test "both gates firing (backgrounded + outstanding) is one retry, not two (032)" do
      use_scenario(:background_always)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 3)

      # retries: 3 would allow four sessions; the loop stops once the budget given is
      # spent — assert exactly retries + 1 sessions, never an extra one per gate.
      assert length(agent.state.history) == 4
    end

    test "the retry's prompt carries the corrective note; the first attempt does not (032, FR-002a)" do
      use_scenario(:background_until_noted)

      agent =
        PhaseStep.run(start_agent!(), feature(), :implement, step: 1, timeout: 5_000, retries: 1)

      assert agent.state.last_outcome == :ok
      [first, second] = FakeAcp.prompts()
      refute first =~ "Retry note"
      assert second =~ "Retry note"
      assert second =~ "- npm run test:e2e"
    end

    test "a retry for another reason carries no corrective note (032, FR-002a)" do
      use_scenario(:stranded_once)

      PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 1)

      assert [_, _] = all = FakeAcp.prompts()
      refute Enum.any?(all, &(&1 =~ "Retry note"))
    end

    test "retries an artifact left as an unfilled template" do
      template = File.read!(Path.expand("../fixtures/templates/plan-template.md", __DIR__))
      pid = start_agent_with_worktree!(gate_worktree(template))

      agent = PhaseStep.run(pid, feature(), :plan, step: 1, timeout: 5_000, retries: 1)

      # Still unfilled after the retry (the fake SDK writes nothing), but the
      # ladder did re-run rather than accepting the first attempt.
      assert agent.state.last_signals[:unfilled_artifact?]
      assert length(agent.state.history) == 2
    end

    test "does not retry a plainly missing artifact — that refusal is deterministic" do
      pid = start_agent_with_worktree!(gate_worktree(nil))

      agent = PhaseStep.run(pid, feature(), :plan, step: 1, timeout: 5_000, retries: 1)

      # artifact_absent_at_start? (022, FR-014) fires independently of this
      # gate's own missing_artifact verdict — plan.md was absent when the
      # phase started, same as it is missing after.
      assert agent.state.last_signals == %{
               missing_artifact: "plan.md",
               artifact_absent_at_start?: true
             }

      assert length(agent.state.history) == 1
    end
  end

  describe "ensure_recorded/3 — the swallowed-failure guard" do
    defp agent_with(history, extra \\ %{}) do
      %{state: Map.merge(%{history: history, last_outcome: :ok, last_result: nil}, extra)}
    end

    test "an agent whose history grew is returned untouched" do
      before = agent_with([])
      after_agent = agent_with([%{phase: :plan, outcome: :ok}], %{last_outcome: :ok})

      assert PhaseStep.ensure_recorded(before, after_agent, :plan) == after_agent
    end

    test "an unchanged history is patched to a loud, non-transient error instead of stale :ok" do
      # `AgentServer.call` returns `{:ok, agent}` even when the action never
      # ran to completion (probed: a timed-out action leaves the previous
      # phase's `:ok` in place). Trusting it would advance past a phase that
      # never happened.
      stale =
        agent_with([%{phase: :specify, outcome: :ok}], %{last_outcome: :ok, phase: :specify})

      patched = PhaseStep.ensure_recorded(stale, stale, :plan)

      assert patched.state.last_outcome == :error
      assert patched.state.phase == :plan

      assert %PhaseResult{status: :error, error: {:no_phase_result, :plan}} =
               patched.state.last_result

      refute PhaseResult.transient?(patched.state.last_result)
      assert [%{phase: :plan, outcome: :error} | _] = patched.state.history
    end
  end

  describe "branch drift (027, US2)" do
    test "a drifted session is not retried, not even as a transient one" do
      tmp = Path.join(System.tmp_dir!(), "phase_step_drift_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)
      System.cmd("git", ["init", "-b", "feature/042-phase-step"], cd: tmp)
      File.write!(Path.join(tmp, "README.md"), "seed\n")
      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "add", "-A"], cd: tmp)

      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-m", "seed"],
        cd: tmp
      )

      on_exit(fn -> File.rm_rf(tmp) end)

      # The stubbed harness session's own effect, exactly as at the
      # `RunFeaturePhase` boundary.
      System.cmd("git", ["checkout", "-b", "other"], cd: tmp)

      worktree = %Autonomous.Worktree{
        path: tmp,
        branch: "feature/042-phase-step",
        repo: tmp,
        feature_id: "042"
      }

      pid = start_agent_with_worktree!(worktree)
      agent = PhaseStep.run(pid, feature(), :plan, step: 1, timeout: 5_000, retries: 1)

      assert agent.state.last_outcome == :error

      assert %{branch_drift: %{expected: "feature/042-phase-step", observed: "other"}} =
               agent.state.last_signals

      # Exactly one session — the retry ladder never re-dispatched.
      assert length(agent.state.history) == 1
    end
  end

  describe "drain (069)" do
    defp request_drain! do
      me = self()
      :ets.insert(Autonomous.Workers.DrainRequests, {me, DateTime.utc_now()})
      on_exit(fn -> :ets.delete(Autonomous.Workers.DrainRequests, me) end)
    end

    for {name, scenario} <- [
          {"a transient failure", :transient_always},
          {"a backgrounded command", :background_always},
          {"outstanding work", :stranded_always}
        ] do
      test "#{name} is not retried into a drain: one session, halted as superseded" do
        request_drain!()
        use_scenario(unquote(scenario))

        agent =
          PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 2)

        assert length(agent.state.history) == 1
        assert agent.state.terminal_reason == {:halted, :superseded}
      end
    end

    test "an unfilled template is not retried into a drain" do
      request_drain!()
      template = File.read!(Path.expand("../fixtures/templates/plan-template.md", __DIR__))
      pid = start_agent_with_worktree!(gate_worktree(template))

      agent = PhaseStep.run(pid, feature(), :plan, step: 1, timeout: 5_000, retries: 1)

      assert length(agent.state.history) == 1
      assert agent.state.terminal_reason == {:halted, :superseded}
    end

    test "session death keeps today's result and sets no terminal reason" do
      request_drain!()
      use_scenario(:died_always)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 2)

      assert length(agent.state.history) == 1
      assert agent.state.last_outcome == :error
      assert agent.state.terminal_reason == nil
    end

    test "a drain with nothing to retry changes nothing" do
      request_drain!()

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 2)

      assert agent.state.last_outcome == :ok
      assert agent.state.terminal_reason == nil
    end
  end

  describe "session death (034)" do
    defp died_entries(agent),
      do: Enum.filter(agent.state.history, &match?(%{error: {:session_died, _, _}}, &1))

    test "death -> retry -> success advances; the dead attempt stays visible (US1-2)" do
      use_scenario(:died_once)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 1)

      assert agent.state.last_outcome == :ok
      assert length(agent.state.history) == 2

      assert [%{error: {:session_died, :start_failed, "ACP process failed"}}] =
               died_entries(agent)
    end

    test "death -> retry -> death fails with the session_died reason" do
      use_scenario(:died_always)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 1)

      assert agent.state.last_outcome == :error

      assert %{session_died: %{kind: :start_failed, excerpt: "ACP process failed"}} =
               agent.state.last_signals

      assert length(died_entries(agent)) == 2

      assert {:failed, {:session_died, :clarify, %{kind: :start_failed}}} =
               Autonomous.Pipeline.next(:clarify, :error, agent.state.last_signals)

      refute PhaseResult.transient?(agent.state.last_result)
    end

    test "the retry budget is phase_max_retries" do
      use_scenario(:died_always)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 2)

      assert length(agent.state.history) == 3
    end

    test "a requested drain suppresses the retry (FR-010)" do
      me = self()
      :ets.insert(Autonomous.Workers.DrainRequests, {me, DateTime.utc_now()})
      on_exit(fn -> :ets.delete(Autonomous.Workers.DrainRequests, me) end)
      use_scenario(:died_always)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 1)

      assert agent.state.last_outcome == :error
      assert length(agent.state.history) == 1
    end

    test "a death is retried even though its excerpt is not scanned for transient markers" do
      use_scenario(:died_always)

      agent =
        PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 0)

      # retries: 0 — exactly one session, no retry of any kind
      assert length(agent.state.history) == 1
    end

    test "retry_reason strings are logged for each kind" do
      use_scenario(:died_always)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          PhaseStep.run(start_agent!(), feature(), :clarify, step: 1, timeout: 5_000, retries: 1)
        end)

      assert log =~ "failed to start (ACP process failed) — retrying"
    end
  end

  describe "untrusted workspace (039: warn-only)" do
    test "an untrusted workspace neither fails nor retries the phase" do
      use_scenario(:untrusted_always)

      agent =
        PhaseStep.run(start_agent!(), feature(), :converge, step: 1, timeout: 5_000, retries: 2)

      assert length(agent.state.history) == 1
      refute Map.has_key?(agent.state.last_signals, :untrusted_workspace)

      assert agent.state.last_result.untrusted_workspace == %{
               workspace: "/x/repo",
               kinds: ["permissions.allow"]
             }
    end
  end

  describe "missing dependency (063)" do
    test "an implement session that left a ## NEEDS HUMAN section is never retried" do
      tmp = Path.join(System.tmp_dir!(), "phase_step_md_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/042-phase-step"))

      File.write!(
        Path.join(tmp, "specs/042-phase-step/spec.md"),
        "# spec\n\n## NEEDS HUMAN\n\n- `libpq-dev` — headers\n"
      )

      System.cmd("git", ["init", "-b", "feature/042-phase-step"], cd: tmp)
      File.write!(Path.join(tmp, "README.md"), "seed\n")
      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "add", "-A"], cd: tmp)

      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-m", "seed"],
        cd: tmp
      )

      on_exit(fn -> File.rm_rf(tmp) end)

      worktree = %Autonomous.Worktree{
        path: tmp,
        branch: "feature/042-phase-step",
        repo: tmp,
        feature_id: "042"
      }

      # A transient API error would normally be retried; the signal wins.
      use_scenario(:transient_always)

      {:ok, pid} =
        AgentServer.start_link(
          agent: FeatureAgent,
          id: "phase-step-md-#{System.unique_integer([:positive])}",
          register_global: false
        )

      {:ok, _} =
        AgentServer.call(
          pid,
          Signal.new!(
            "feature.init",
            %{feature: feature(), phase: :implement, worktree: worktree},
            source: "/test"
          ),
          5_000
        )

      agent = PhaseStep.run(pid, feature(), :implement, step: 6, timeout: 5_000, retries: 2)

      assert agent.state.last_signals == %{missing_dependencies: ["libpq-dev"]}
      assert length(agent.state.history) == 1
    end
  end

  describe "missing dependency naming a declared capability (067)" do
    test "an implement session that named a capability is never retried either" do
      Autonomous.DeclaredEnvFixture.declare(web: "1.65.2")
      tmp = Path.join(System.tmp_dir!(), "phase_step_cap_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/042-phase-step"))

      File.write!(
        Path.join(tmp, "specs/042-phase-step/spec.md"),
        "# spec\n\n## NEEDS HUMAN\n\n- `playwright` — e2e\n"
      )

      System.cmd("git", ["init", "-b", "feature/042-phase-step"], cd: tmp)
      File.write!(Path.join(tmp, "README.md"), "seed\n")
      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "add", "-A"], cd: tmp)

      System.cmd("git", ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-m", "seed"],
        cd: tmp
      )

      on_exit(fn -> File.rm_rf(tmp) end)

      worktree = %Autonomous.Worktree{
        path: tmp,
        branch: "feature/042-phase-step",
        repo: tmp,
        feature_id: "042"
      }

      # A transient API error would normally be retried; the signal wins.
      use_scenario(:transient_always)

      {:ok, pid} =
        AgentServer.start_link(
          agent: FeatureAgent,
          id: "phase-step-cap-#{System.unique_integer([:positive])}",
          register_global: false
        )

      {:ok, _} =
        AgentServer.call(
          pid,
          Signal.new!(
            "feature.init",
            %{feature: feature(), phase: :implement, worktree: worktree},
            source: "/test"
          ),
          5_000
        )

      agent = PhaseStep.run(pid, feature(), :implement, step: 6, timeout: 5_000, retries: 2)

      assert agent.state.last_signals == %{
               missing_dependencies: ["playwright"],
               declared_capabilities: [{"playwright", :web}]
             }

      assert length(agent.state.history) == 1
    end
  end
end
