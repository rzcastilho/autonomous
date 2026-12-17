defmodule Autonomous.AnalyzeRunnerTest do
  # async: false — the fake ACP agent is installed through the global :jido_harness provider
  # config; StoreCase (018) clears every store table before each test.
  use Autonomous.StoreCase, async: false

  alias Jido.{AgentServer, Signal}
  alias Autonomous.{AnalyzeRunner, FakeAcp, Feature, FeatureAgent, Ledger}
  alias Autonomous.Remediation.Settings

  # Checked *before* the analyze branch and matched on a phrase unique to the pack:
  # `priv/prompts/analyze_remediation.md` deliberately mentions `/speckit-analyze` (telling the
  # step not to re-run it), so a naive analyze-first match would classify a corrective step as
  # an analyze run.
  @remediation_marker "analyze auto-remediation loop"

  # The loop launches sessions strictly alternately: analyze pass 1, corrective step 1,
  # analyze pass 2, ... — so the scenario is the launch-ordered `sessions` list. It is long
  # enough for the largest attempt limit used here (4); the last analyze pass repeats if the
  # loop asks for more than the fixture scripts.
  @max_attempts 4

  setup do
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  # ---- harness --------------------------------------------------------------

  defp script(fixture, remediation \\ :ok) do
    passes =
      ["test", "fixtures", "analyze", "#{fixture}.json"]
      |> Path.join()
      |> File.read!()
      |> Jason.decode!()

    sessions =
      Enum.flat_map(0..@max_attempts, fn n ->
        pass = Enum.at(passes, n, List.last(passes))
        text = if is_binary(pass), do: pass, else: Jason.encode!(pass)
        analyze = %{steps: [%{text: text}, %{usage: %{cost: 0.10}}]}
        if n == @max_attempts, do: [analyze], else: [analyze, remediation_session(remediation)]
      end)

    FakeAcp.configure(%{sessions: sessions})
  end

  defp remediation_session(:ok), do: %{steps: [%{text: "Fixed."}, %{usage: %{cost: 0.10}}]}

  # A deterministic (non-transient) failure, so `PhaseStep`'s retry ladder does not mask it as
  # a retryable server drop.
  defp remediation_session(:error),
    do: %{steps: [], prompt_error: "Refused: the finding needs a product decision."}

  defp remediation_session(:missing_capability) do
    %{
      steps: [
        %{
          write_file: %{
            path: "specs/017-auto-remediation/spec.md",
            content: "## NEEDS HUMAN\n\n- `playwright` — e2e\n"
          }
        },
        %{text: "Fixed."},
        %{usage: %{cost: 0.10}}
      ]
    }
  end

  # 063: the corrective session cannot proceed in the fixed environment and says so in this
  # feature's spec.md.
  defp remediation_session(:missing_dependency) do
    %{
      steps: [
        %{
          write_file: %{
            path: "specs/017-auto-remediation/spec.md",
            content: "## NEEDS HUMAN\n\n- `protoc` — codegen\n"
          }
        },
        %{text: "Fixed."},
        %{usage: %{cost: 0.10}}
      ]
    }
  end

  defp calls(:remediation),
    do: Enum.filter(FakeAcp.prompts(), &String.contains?(&1, @remediation_marker))

  defp calls(:analyze) do
    Enum.filter(FakeAcp.prompts(), fn p ->
      String.contains?(p, "/speckit-analyze") and not String.contains?(p, @remediation_marker)
    end)
  end

  defp feature,
    do: %Feature{id: "017", number: 17, slug: "auto-remediation", path: "docs/breakdown/017.md"}

  defp start_agent!(ledger \\ nil, worktree \\ nil) do
    {:ok, pid} =
      AgentServer.start_link(
        agent: FeatureAgent,
        id: "analyze-runner-#{System.unique_integer([:positive])}",
        register_global: false
      )

    {:ok, _agent} =
      AgentServer.call(
        pid,
        Signal.new!(
          "feature.init",
          %{feature: feature(), phase: :analyze, ledger: ledger, worktree: worktree},
          source: "/test"
        ),
        5_000
      )

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid, :normal) end)

    pid
  end

  defp settings(opts \\ []) do
    {:ok, settings} =
      Settings.validate(%{
        enabled?: Keyword.get(opts, :enabled?, true),
        threshold: Keyword.get(opts, :threshold, :high),
        attempt_limit: Keyword.get(opts, :attempt_limit, 2)
      })

    settings
  end

  defp tmp_dir do
    dir = Path.join(System.tmp_dir!(), "analyze_runner_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp run(opts) do
    AnalyzeRunner.run(%{
      pid: Keyword.fetch!(opts, :pid),
      feature: feature(),
      worktree: Keyword.get(opts, :worktree),
      layout: nil,
      timeout: 5_000,
      step: 5,
      ledger: Keyword.get(opts, :ledger),
      settings: Keyword.get(opts, :settings) || settings(),
      run_key: Keyword.get(opts, :run_key)
    })
  end

  # A store run scoped to this feature (018) — every remediation attempt
  # AnalyzeRunner records (`Store.Writer.record_remediation_attempt/2`) lands
  # here when `run/1` is given the returned `run_key`.
  defp open_store_run do
    repo_id = "o:analyze-runner-test"

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: feature().id,
            slug: feature().slug,
            path: feature().path,
            number: 17,
            group: :backlog,
            created_at: nil
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    {repo_id, run_id}
  end

  defp store_feature(run_key) do
    {:ok, detail} = Store.run(run_key)
    [feature_detail] = detail.features
    feature_detail
  end

  # ---- US1: self-heal without waking a human --------------------------------

  test "converges: remediates the first pass and advances on a clean second" do
    script("high-then-clean")
    pid = start_agent!()
    dir = tmp_dir()

    result = run(pid: pid, worktree: dir)

    assert result.state.last_outcome == :ok
    assert result.state.last_signals == %{critical?: false, high?: false}
    assert result.state.terminal_reason == nil

    assert result.state.analyze_remediation == %{
             attempts_used: 1,
             limit: 2,
             threshold: "high",
             enabled: true
           }

    assert length(calls(:analyze)) == 2
    assert length(calls(:remediation)) == 1
  end

  # 069: a drain suppresses `PhaseStep`'s retry of a transient analyze failure; the loop
  # then ends the phase as superseded — no gate decision, no corrective step.
  describe "drain on an analyze retry (069)" do
    setup do
      me = self()
      :ets.insert(Autonomous.Workers.DrainRequests, {me, DateTime.utc_now()})
      on_exit(fn -> :ets.delete(Autonomous.Workers.DrainRequests, me) end)

      FakeAcp.configure(%{
        sessions: [%{steps: [], prompt_error: "API Error: Server error mid-response."}]
      })

      :ok
    end

    test "the loop halts as superseded without a gate or a remediation" do
      result = run(pid: start_agent!(), worktree: tmp_dir())

      assert result.state.terminal_reason == {:halted, :superseded}
      assert result.state.analyze_runs == 1
      assert length(calls(:analyze)) == 1
      assert calls(:remediation) == []
    end

    test "with the loop disabled the single run halts as superseded too" do
      result = run(pid: start_agent!(), worktree: tmp_dir(), settings: settings(enabled?: false))

      assert result.state.terminal_reason == {:halted, :superseded}
      assert length(calls(:analyze)) == 1
    end
  end

  test "records every attempt via the store, without consuming a pipeline step number" do
    script("high-then-clean")
    pid = start_agent!()
    run_key = open_store_run()

    run(pid: pid, run_key: run_key)

    feature_detail = store_feature(run_key)
    assert Enum.map(feature_detail.remediation_attempts, & &1.ordinal) == [1]

    # Every superseded analyze run is individually recorded at its own ordinal
    # (FR-012a, Constitution Principle V) — never collapsed onto one key. The
    # *final* analyze run is recorded by `FeatureRunner` at the phase
    # boundary, so driving `AnalyzeRunner` directly (as here) leaves exactly
    # the superseded run #1 plus the corrective step, in execution order.
    assert Enum.map(feature_detail.phase_attempts, &{&1.phase, &1.ordinal}) == [
             {:analyze, 1},
             {:auto_remediation, 1}
           ]

    # Neither consumes a pipeline step number — both sit under analyze's.
    assert Enum.map(feature_detail.phase_attempts, & &1.step) == [5, 5]
  end

  test "the roll-up carries the FINAL analyze run's result, not an earlier pass (FR-005)" do
    script("high-then-clean")
    pid = start_agent!()

    result = run(pid: pid)

    assert result.state.last_result.final_text =~ ~s("summary":"Clean — no findings.")
    refute result.state.last_result.final_text =~ "tasks.md has no task for FR-004"
  end

  test "the remediation attempt records the triggering findings verbatim, not below-threshold ones" do
    script("high-then-clean")
    pid = start_agent!()
    run_key = open_store_run()

    run(pid: pid, run_key: run_key)

    [attempt] = store_feature(run_key).remediation_attempts
    findings = Enum.map(attempt.findings, &inspect/1)

    assert Enum.any?(findings, &(&1 =~ "tasks.md has no task for FR-004"))
    refute Enum.any?(findings, &(&1 =~ "plan.md wording nit"))
    assert attempt.threshold == :high
    assert attempt.attempt_limit == 2
  end

  test "the corrective instruction is scoped to at-or-above-threshold findings" do
    script("high-then-clean")
    pid = start_agent!()

    run(pid: pid)

    [prompt] = calls(:remediation)
    assert prompt =~ "tasks.md has no task for FR-004"
    refute prompt =~ "plan.md wording nit"
  end

  test "disabled: one analyze run, no second harness call, no extra record (FR-016/SC-004)" do
    script("high-then-clean")
    pid = start_agent!()
    run_key = open_store_run()

    result = run(pid: pid, run_key: run_key, settings: settings(enabled?: false))

    assert result.state.last_signals == %{critical?: false, high?: true}
    assert result.state.analyze_remediation == nil
    assert length(calls(:analyze)) == 1
    assert calls(:remediation) == []
    assert store_feature(run_key).remediation_attempts == []
  end

  test "below-threshold findings make no harness call beyond the first analyze run" do
    script("medium-only")
    pid = start_agent!()
    run_key = open_store_run()

    result = run(pid: pid, run_key: run_key)

    assert result.state.last_outcome == :ok
    assert result.state.analyze_remediation == nil
    assert length(calls(:analyze)) == 1
    assert calls(:remediation) == []
    assert store_feature(run_key).remediation_attempts == []
  end

  test "an unrecognized severity matches no threshold, so no attempt runs (research R3)" do
    script("unknown-severity")
    pid = start_agent!()

    result = run(pid: pid)

    assert result.state.last_outcome == :ok
    assert calls(:remediation) == []
  end

  test "a malformed analyze report is a phase failure, never a loop entry" do
    script("malformed")
    pid = start_agent!()

    result = run(pid: pid)

    assert result.state.last_outcome == :error
    assert result.state.terminal_reason == nil
    assert result.state.analyze_remediation == nil
    assert calls(:remediation) == []
  end

  # ---- US2: give up safely, with a full history -----------------------------

  test "spends exactly `attempt_limit` attempts, never one more (SC-003)" do
    script("persistent-high")
    pid = start_agent!()
    run_key = open_store_run()

    result = run(pid: pid, run_key: run_key, settings: settings(attempt_limit: 2))

    assert length(calls(:remediation)) == 2
    assert length(calls(:analyze)) == 3

    assert Enum.map(store_feature(run_key).remediation_attempts, & &1.ordinal) == [1, 2]

    assert result.state.last_signals[:remediation] == %{attempts: 2, limit: 2, exhausted?: true}

    assert result.state.analyze_remediation == %{
             attempts_used: 2,
             limit: 2,
             threshold: "high",
             enabled: true
           }
  end

  test "a remediation session that names a declared capability carries the annotation (067)" do
    Autonomous.DeclaredEnvFixture.declare(web: "1.65.2")
    script("persistent-high", :missing_capability)
    dir = tmp_dir()
    File.mkdir_p!(dir)
    worktree = %{path: dir}
    pid = start_agent!(nil, worktree)

    result = run(pid: pid, worktree: worktree, settings: settings(attempt_limit: 4))

    assert result.state.terminal_reason ==
             {:escalated,
              {:needs_human,
               {:missing_dependencies, ["playwright"],
                [declared_capabilities: [{"playwright", :web}]]}}}

    assert length(calls(:remediation)) == 1
  end

  test "a remediation session that names a missing dependency escalates and analyze is not re-run (063)" do
    script("persistent-high", :missing_dependency)
    dir = tmp_dir()
    File.mkdir_p!(dir)
    worktree = %{path: dir}
    pid = start_agent!(nil, worktree)

    result = run(pid: pid, worktree: worktree, settings: settings(attempt_limit: 4))

    assert result.state.terminal_reason ==
             {:escalated, {:needs_human, {:missing_dependencies, ["protoc"]}}}

    assert result.state.last_outcome == :error
    assert result.state.last_signals == %{}
    assert result.state.analyze_attempt_recorded? == true
    assert length(calls(:remediation)) == 1
    assert length(calls(:analyze)) == 1
  end

  test "the same bound holds at a different attempt limit" do
    script("persistent-high")
    pid = start_agent!()

    run(pid: pid, settings: settings(attempt_limit: 4))

    assert length(calls(:remediation)) == 4
    assert length(calls(:analyze)) == 5
  end

  test "exhaustion still hands the gate the final run's own signals" do
    script("persistent-high")
    pid = start_agent!()

    result = run(pid: pid)

    assert result.state.last_outcome == :ok
    assert result.state.last_signals[:critical?] == false
    assert result.state.last_signals[:high?] == true
    assert result.state.terminal_reason == nil
  end

  test "a failed remediation step stops immediately without consuming the rest (FR-008)" do
    script("persistent-high", :error)
    pid = start_agent!()
    run_key = open_store_run()

    result = run(pid: pid, run_key: run_key, settings: settings(attempt_limit: 4))

    assert result.state.terminal_reason == {:failed, :remediation_failed}
    assert result.state.last_outcome == :error
    assert result.state.last_signals == %{}

    # one attempt burned, three left unspent
    assert length(calls(:remediation)) == 1
    assert length(calls(:analyze)) == 1
    assert Enum.map(store_feature(run_key).remediation_attempts, & &1.ordinal) == [1]

    assert result.state.analyze_remediation.attempts_used == 1

    # The analyze run that triggered the corrective step keeps its OWN record:
    # it succeeded, and its cost/transcript are analyze's, not the failed
    # remediation's. The agent handed back here is the remediation agent, so
    # it flags that the analyze attempt is already committed and `FeatureRunner`
    # must not re-record it over the top.
    assert result.state.analyze_attempt_recorded? == true

    attempts = store_feature(run_key).phase_attempts
    analyze = Enum.find(attempts, &(&1.phase == :analyze and &1.ordinal == 1))
    remediation = Enum.find(attempts, &(&1.phase == :auto_remediation and &1.ordinal == 1))

    assert analyze.outcome == :ok
    assert remediation.outcome == :error
  end

  test "039: large spend never halts the loop — every attempt runs" do
    script("persistent-high")

    {:ok, ledger} = Ledger.start_link(name: nil)
    Ledger.record(ledger, nil, 10_000.0)
    pid = start_agent!(ledger)

    result = run(pid: pid, ledger: ledger, settings: settings(attempt_limit: 2))

    refute match?({:halted, _}, result.state.terminal_reason)
    assert result.state.last_signals[:exhausted?] == true
    assert length(calls(:remediation)) == 2
    assert length(calls(:analyze)) == 3
  end

  # ---- feature 021: exhaustion signal + residual findings -------------------

  test "exhaustion sets signals.exhausted? and carries the FINAL run's residual findings verbatim" do
    script("persistent-high")
    pid = start_agent!()

    result = run(pid: pid, settings: settings(attempt_limit: 2))

    assert result.state.last_signals[:exhausted?] == true

    assert result.state.last_signals[:analyze_residual_findings] == [
             %{
               "severity" => "high",
               "title" => "tasks.md has no task for FR-004",
               "detail" => "Pass 3."
             }
           ]
  end

  test "a converged (non-exhausted) run carries no exhaustion signal or residual findings" do
    script("high-then-clean")
    pid = start_agent!()

    result = run(pid: pid)

    refute Map.has_key?(result.state.last_signals, :exhausted?)
    refute Map.has_key?(result.state.last_signals, :analyze_residual_findings)
  end

  test "disabled: no exhaustion signal is ever produced (FR-015 — the policy is inert)" do
    script("persistent-high")
    pid = start_agent!()

    result = run(pid: pid, settings: settings(enabled?: false))

    refute Map.has_key?(result.state.last_signals, :exhausted?)
    refute Map.has_key?(result.state.last_signals, :analyze_residual_findings)
  end

  test "worsening findings are decided by the FINAL run only (High -> Critical)" do
    script("worsening")
    pid = start_agent!()

    result = run(pid: pid, settings: settings(attempt_limit: 2))

    # the gate sees pass 3's Critical, not pass 1's High
    assert result.state.last_signals[:critical?] == true
    assert result.state.last_signals[:high?] == false
    assert length(calls(:analyze)) == 3
    assert length(calls(:remediation)) == 2
  end

  test "every attempt is Ledger-accounted, with no exemption (FR-009)" do
    script("persistent-high")
    {:ok, ledger} = Ledger.start_link(name: nil)
    pid = start_agent!(ledger)

    run(pid: pid, ledger: ledger, settings: settings(attempt_limit: 2))

    # 3 analyze runs + 2 attempts, 0.10 each
    assert_in_delta Ledger.spent(ledger), 0.50, 0.0001
  end

  test "emits one [:speckit, :remediation] span per attempt" do
    script("persistent-high")
    pid = start_agent!()

    test_pid = self()
    handler = "remediation-tele-#{System.unique_integer([:positive])}"

    :telemetry.attach_many(
      handler,
      [[:speckit, :remediation, :start], [:speckit, :remediation, :stop]],
      fn event, _meas, meta, _ -> send(test_pid, {:tele, event, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    run(pid: pid, settings: settings(attempt_limit: 2))

    assert_received {:tele, [:speckit, :remediation, :start],
                     %{
                       feature_id: "017",
                       phase: :analyze,
                       attempt: 1,
                       limit: 2,
                       threshold: :high,
                       findings_count: 1,
                       max_severity: :high
                     }}

    assert_received {:tele, [:speckit, :remediation, :stop],
                     %{attempt: 1, outcome: :ok, cost: 0.10}}

    assert_received {:tele, [:speckit, :remediation, :start], %{attempt: 2, limit: 2}}
    assert_received {:tele, [:speckit, :remediation, :stop], %{attempt: 2, outcome: :ok}}
  end

  test "the analyze phase span carries attempt/limit while the loop is enabled" do
    script("high-then-clean")
    pid = start_agent!()

    test_pid = self()
    handler = "analyze-tele-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :phase, :stop],
      fn event, _meas, meta, _ -> send(test_pid, {:tele, event, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    run(pid: pid)

    assert_received {:tele, [:speckit, :phase, :stop], %{phase: :analyze, attempt: 1, limit: 2}}
    assert_received {:tele, [:speckit, :phase, :stop], %{phase: :analyze, attempt: 2, limit: 2}}
  end

  test "with the loop off the analyze span meta is byte-identical to pre-017 (SC-007a)" do
    script("high-then-clean")
    pid = start_agent!()

    test_pid = self()
    handler = "analyze-off-tele-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :phase, :stop],
      fn event, _meas, meta, _ -> send(test_pid, {:tele, event, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    run(pid: pid, settings: settings(enabled?: false))

    assert_received {:tele, [:speckit, :phase, :stop], meta}

    keys = meta |> Map.delete(:telemetry_span_context) |> Map.keys() |> Enum.sort()
    assert keys == [:cost, :feature_id, :model, :outcome, :phase, :step]
  end
end
