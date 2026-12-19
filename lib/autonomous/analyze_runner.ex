defmodule Autonomous.AnalyzeRunner do
  @moduledoc """
  Edge module that drives the `:analyze` step's auto-remediation loop (017).

  Wraps `Remediation.next/2` (the pure decision surface) and dispatches one
  harness call per step — an analyze run through `PhaseStep`, a corrective step
  through the `"auto_remediation.run"` signal — so the per-action timeout,
  telemetry span shape, and per-step transcript/cost accounting all keep their
  meaning. Not a process: called synchronously from the same supervised `Task`
  `FeatureRunner` already runs in, exactly as `ChunkRunner` is for `:implement`.

  The loop sits strictly **below** the analyze gate: `FeatureRunner` still calls
  `Pipeline.next(:analyze, last_outcome, last_signals)` exactly once, against
  the **final** analyze run, so a gate diversion is structurally never retried
  (FR-007). With the loop disabled, `run/1` short-circuits to a single
  `PhaseStep` call with today's label, meta and cost — byte-identical to pre-017
  (FR-010, SC-004, SC-007a).

  See `specs/017-analyze-auto-remediation/contracts/analyze_loop.md`.
  """

  require Logger

  alias Jido.{AgentServer, Signal}

  alias Autonomous.{
    AnalyzeResult,
    Cost,
    HarnessRoute,
    NeedsHuman,
    PhaseResult,
    PhaseSession,
    PhaseStep,
    Prompts,
    Remediation,
    SessionRetry,
    Severity,
    Telemetry,
    Workers
  }

  alias Autonomous.Store.Writer

  alias Autonomous.Remediation.Settings

  @type opts :: %{
          required(:pid) => pid(),
          required(:feature) => Autonomous.Feature.t(),
          required(:worktree) => Autonomous.Worktree.t() | nil,
          required(:layout) => Autonomous.Layout.t() | nil,
          required(:timeout) => timeout(),
          required(:step) => pos_integer(),
          required(:settings) => Settings.t(),
          optional(:run_key) => {binary(), binary()} | nil
        }

  @doc """
  Drive the analyze step to completion for one feature, returning the
  `AgentServer`-shaped `agent` `FeatureRunner` expects — the same shape a
  normal phase call returns, plus `state.terminal_reason` when the loop ended
  in a remediation-specific failure/halt `Pipeline.next/3` has no vocabulary
  for, and `state.analyze_remediation` carrying the attempt provenance for the
  checkpoint (contracts/analyze_loop.md §3).

  `last_outcome`/`last_signals` always come from the **final** analyze run
  (FR-005), so the gate decides from the most recent evidence and from nothing
  else.
  """
  @spec run(opts()) :: struct()

  # Disabled short-circuit (FR-010, SC-004): one analyze run, plain `analyze`
  # label, no extra span meta, no `Remediation.next/2` call, no extra
  # transcript, no cost beyond that one run.
  def run(%{settings: %Settings{enabled?: false}} = ctx) do
    PhaseStep.run(ctx.pid, ctx.feature, :analyze,
      step: ctx.step,
      timeout: ctx.timeout
    )
  end

  def run(%{settings: %Settings{} = settings} = ctx) do
    state = %{
      settings: settings,
      attempts_used: 0,
      analyze_runs: 0,
      analyze_started_at: nil,
      last_result: nil,
      last_outcome: nil
    }

    {agent, state} = analyze(ctx, state)
    loop(ctx, state, agent)
  end

  # ---- loop -----------------------------------------------------------------

  # 069: `PhaseStep` halts a retry the drain suppressed (`terminal_reason:
  # {:halted, :superseded}`). That analyze run is the final one — no gate, no
  # remediation — and `FeatureRunner` records it as the attempt at its ordinal.
  defp loop(ctx, state, %{state: %{terminal_reason: {:halted, :superseded}}} = agent) do
    Logger.info(
      "feature #{ctx.feature.id} analyze auto-remediation halted — #{halt_log_reason(:superseded)}"
    )

    patch(agent,
      analyze_remediation: provenance(state),
      analyze_runs: state.analyze_runs
    )
  end

  defp loop(ctx, state, agent) do
    signals = %{
      step: :analyze,
      outcome: agent.state.last_outcome,
      result: parsed_result(agent),
      drain?: Workers.drain_requested?()
    }

    case Remediation.next(state, signals) do
      {:gate, state1} ->
        finish(ctx, state1, agent, nil)

      {:gate, {:exhausted, n}, state1} ->
        finish(ctx, state1, agent, n)

      {:halted, :superseded, state1} ->
        halt(ctx, state1, agent, :superseded)

      {:remediate, findings, state1} ->
        # This analyze run is not the final one — the loop is about to run a
        # corrective step and re-analyze — so record it here, at its own
        # ordinal. The final run is recorded by `FeatureRunner` at the phase
        # boundary, together with the checkpoint it leaves (FR-012a,
        # Constitution Principle V: every analyze re-run individually
        # recorded).
        record_analyze_run(ctx, state1, agent)
        remediate_then_reanalyze(ctx, state1, findings)
    end
  end

  defp remediate_then_reanalyze(ctx, state, findings) do
    {agent, outcome} = remediate(ctx, state, findings)

    # 063: a remediation session that named a missing dependency in `spec.md`
    # escalates the feature, whatever its own outcome. Analyze is not re-run.
    case agent.state.last_signals do
      %{missing_dependencies: _} = signals ->
        escalate(ctx, state, agent, NeedsHuman.missing_dependencies_reason(signals))

      _ ->
        continue_after_remediation(ctx, state, agent, outcome)
    end
  end

  defp continue_after_remediation(ctx, state, agent, outcome) do
    # The remediation step's own outcome goes back through the pure table so
    # rows 3 (remediation failed) and 4 (drain) — and their documented
    # 3-before-4 order — are decided in one place. Any other row is the
    # table's findings-based tail evaluated against the *stale* analyze result
    # and is deliberately ignored: only a fresh analyze run may consume the
    # next attempt, so the loop continues from `state` unchanged.
    case Remediation.next(state, %{
           step: :remediation,
           outcome: outcome,
           drain?: Workers.drain_requested?()
         }) do
      {:failed, :remediation_failed, state1} ->
        fail(ctx, state1, agent)

      {:halted, :superseded, state1} ->
        halt(ctx, state1, agent, :superseded)

      _continue ->
        {agent1, state1} = analyze(ctx, state)
        loop(ctx, state1, agent1)
    end
  end

  # ---- one analyze run --------------------------------------------------------

  # Every analyze run is durably recorded as its own attempt-numbered
  # `:analyze` phase attempt, and no run overwrites an earlier one (FR-012a,
  # Constitution Principle V). Runs that the loop supersedes are recorded here
  # in `loop/3`'s `{:remediate, ...}` branch; the **final** run is recorded by
  # `FeatureRunner` at the phase boundary — at ordinal `analyze_runs`, carried
  # up through the agent state — so it lands in the same transaction as the
  # checkpoint that boundary leaves (FR-006). Each remediation attempt's own
  # findings/outcome/cost stay individually durable via
  # `record_remediation_attempt/8` below.
  defp analyze(ctx, state) do
    k = state.analyze_runs + 1
    started_at = DateTime.utc_now()

    agent =
      PhaseStep.run(ctx.pid, ctx.feature, :analyze,
        step: ctx.step,
        timeout: ctx.timeout,
        ordinal: k,
        span_meta: %{attempt: k, limit: state.settings.attempt_limit}
      )

    {agent, %{state | analyze_runs: k, analyze_started_at: started_at}}
  end

  # One superseded analyze run, at its own ordinal. No checkpoint: an
  # intermediate run is not a phase boundary, so the only durable resume
  # pointer stays the one the final run writes.
  defp record_analyze_run(%{run_key: run_key} = ctx, state, agent) when not is_nil(run_key) do
    result = agent.state.last_result
    ended_at = DateTime.utc_now()
    {cost_amount, cost_kind} = Cost.for_phase(:analyze, result || %PhaseResult{})

    attempt = %{
      feature_id: ctx.feature.id,
      phase: :analyze,
      ordinal: state.analyze_runs,
      step: ctx.step,
      label: "analyze-a#{state.analyze_runs}",
      started_at: state.analyze_started_at,
      ended_at: ended_at,
      duration_ms: DateTime.diff(ended_at, state.analyze_started_at, :millisecond),
      outcome: agent.state.last_outcome,
      model: HarnessRoute.model_for(:analyze, Map.get(agent.state, :run_context)),
      harness: HarnessRoute.resolve(:analyze, Map.get(agent.state, :run_context)),
      cost_usd: cost_amount,
      cost_kind: cost_kind,
      session_id: agent.state.session_id,
      error: result && result.error,
      conversations: agent.state.conversations || []
    }

    _ =
      Writer.record_phase_attempt(run_key, %{
        attempt: attempt,
        cost: %{amount_usd: cost_amount, kind: cost_kind},
        transcript: result && result.final_text
      })

    :ok
  end

  defp record_analyze_run(_ctx, _state, _agent), do: :ok

  # `RunFeaturePhase` extracts only the gate booleans; the loop needs the
  # findings themselves, so the transcript is re-parsed here (pure, cheap). A
  # transcript that does not parse is already an `:error` outcome upstream, and
  # row 2 of the decision table gates on that before any finding is read.
  defp parsed_result(agent) do
    case agent.state.last_result do
      %PhaseResult{final_text: text} when is_binary(text) ->
        case AnalyzeResult.parse(text) do
          {:ok, parsed} -> parsed
          {:error, _reason} -> nil
        end

      _ ->
        nil
    end
  end

  # ---- one remediation attempt ------------------------------------------------

  defp remediate(ctx, state, findings) do
    attempt = state.attempts_used
    limit = state.settings.attempt_limit
    threshold = state.settings.threshold

    instruction =
      Remediation.instruction(findings, attempt: attempt, limit: limit, threshold: threshold)

    harness = HarnessRoute.resolve(:auto_remediation, Map.get(ctx, :run_context))
    prompt = Prompts.render("analyze_remediation", harness) <> "\n\n---\n" <> instruction
    meta = remediation_meta(ctx, state, findings)
    started_at = DateTime.utc_now()

    Telemetry.remediation_span()
    |> :telemetry.span(meta, fn ->
      signal =
        Signal.new!(
          "auto_remediation.run",
          %{prompt: prompt, model: state.settings.model, attempt: attempt},
          source: "/analyze_runner"
        )

      # `ctx.timeout` is the session deadline `RunAutoRemediation` enforces
      # through `PhaseSession` (as `Config.phase_timeout/0`); the call waits
      # strictly longer so that deadline, not this call, ends a runaway session.
      agent = call_remediation(ctx, signal, attempt, false, [])
      entry = List.first(agent.state.history) || %{}
      outcome = Map.get(entry, :outcome, agent.state.last_outcome)
      cost = Map.get(entry, :cost, 0.0)

      record_remediation_attempt(ctx, state, findings, attempt, outcome, started_at, agent)

      Logger.info(
        "feature #{ctx.feature.id} auto-remediation attempt #{attempt}/#{limit} -> " <>
          inspect(outcome)
      )

      {{agent, outcome}, Map.merge(meta, %{outcome: outcome, cost: cost})}
    end)
  end

  # 034: one fresh session when the first one died; a requested drain
  # suppresses it (`SessionRetry.once/2`). Every dead attempt
  # still has its own history entry (the action appends one per call).
  defp call_remediation(ctx, signal, attempt, retried?, carried) do
    Workers.session_started(ctx.timeout)
    {:ok, agent} = AgentServer.call(ctx.pid, signal, PhaseSession.call_timeout(ctx.timeout))

    # 040 (FR-020): one ref per session across the died-retry.
    refs = carried ++ (agent.state.conversations || [])
    agent = %{agent | state: Map.put(agent.state, :conversations, refs)}

    verdict =
      SessionRetry.once(agent.state.last_signals, %{
        retried?: retried?,
        drain?: Workers.drain_requested?()
      })

    case verdict do
      :retry ->
        died = agent.state.last_signals[:session_died]

        Logger.warning(
          "feature #{ctx.feature.id} auto-remediation attempt #{attempt} session died " <>
            "(#{died.kind}): #{died.excerpt} — retrying once"
        )

        call_remediation(ctx, signal, attempt, true, refs)

      :accept ->
        agent
    end
  end

  defp remediation_meta(ctx, state, findings) do
    %{
      feature_id: ctx.feature.id,
      phase: :analyze,
      attempt: state.attempts_used,
      limit: state.settings.attempt_limit,
      threshold: state.settings.threshold,
      findings_count: length(findings),
      max_severity: findings |> Enum.map(&Severity.parse_finding/1) |> Severity.max(),
      model: state.settings.model
    }
  end

  # ---- records (FR-012, FR-012a, contracts/analyze_loop.md §4) ----------------
  #
  # One `Store.Writer.record_remediation_attempt/2` transaction per attempt
  # (018): the corrective step's own `phase_attempt` (`phase: :remediation`),
  # the `remediation_attempt` row (findings/outcome/cost/limit/threshold
  # verbatim), and its transcript — a no-op when this run isn't store-backed.
  defp record_remediation_attempt(ctx, state, findings, attempt, outcome, started_at, agent) do
    case Map.get(ctx, :run_key) do
      nil ->
        :ok

      run_key ->
        do_record_remediation_attempt(
          run_key,
          ctx,
          state,
          findings,
          attempt,
          outcome,
          started_at,
          agent
        )
    end
  end

  defp do_record_remediation_attempt(
         run_key,
         ctx,
         state,
         findings,
         attempt,
         outcome,
         started_at,
         agent
       ) do
    result = agent.state.last_result
    ended_at = DateTime.utc_now()
    {cost_amount, cost_kind} = Cost.for_phase(:auto_remediation, result || %PhaseResult{})

    max_severity = findings |> Enum.map(&Severity.parse_finding/1) |> Severity.max()

    phase_attempt = %{
      step: ctx.step,
      label: "remediation-a#{attempt}",
      started_at: started_at,
      ended_at: ended_at,
      duration_ms: DateTime.diff(ended_at, started_at, :millisecond),
      outcome: outcome,
      model: state.settings.model,
      harness: HarnessRoute.resolve(:auto_remediation, Map.get(ctx, :run_context)),
      cost_usd: cost_amount,
      cost_kind: cost_kind,
      session_id: agent.state.session_id,
      error: result && result.error,
      conversations: agent.state.conversations || []
    }

    remediation = %{
      feature_id: ctx.feature.id,
      ordinal: attempt,
      findings: findings,
      max_severity: max_severity,
      outcome: outcome,
      cost_usd: cost_amount,
      attempt_limit: state.settings.attempt_limit,
      threshold: state.settings.threshold,
      model: state.settings.model
    }

    _ =
      Writer.record_remediation_attempt(run_key, %{
        remediation: remediation,
        phase_attempt: phase_attempt,
        cost: %{amount_usd: cost_amount, kind: cost_kind},
        transcript: result && result.final_text
      })

    :ok
  end

  # ---- terminal handling -------------------------------------------------------

  # Converged / below threshold / exhausted: the final analyze run governs, and
  # `Pipeline.next/3` evaluates it exactly as it would an un-looped run. Only the
  # *reason* is later decorated, by `Remediation.terminal_reason/2`.
  defp finish(_ctx, state, agent, exhausted) do
    patch(agent,
      last_signals: exhaustion_signals(agent.state.last_signals || %{}, state, exhausted),
      terminal_reason: nil,
      analyze_remediation: provenance(state),
      analyze_runs: state.analyze_runs
    )
  end

  defp exhaustion_signals(signals, _state, nil), do: signals

  defp exhaustion_signals(signals, state, attempts) do
    signals
    |> Map.put(:remediation, %{
      attempts: attempts,
      limit: state.settings.attempt_limit,
      exhausted?: true
    })
    |> Map.put(:exhausted?, true)
    |> Map.put(:analyze_residual_findings, residual_findings(state))
  end

  # Feature 021, contracts/advanced-record.md §1.2: the same call the loop
  # already makes to decide whether to remediate, evaluated against the
  # FINAL analyze run — findings carried verbatim, never reshaped.
  defp residual_findings(%{last_result: %AnalyzeResult{} = result, settings: settings}) do
    AnalyzeResult.findings_at_or_above(result, settings.threshold)
  end

  defp residual_findings(_state), do: []

  # A halt/failure below has no `Pipeline.next/3` vocabulary of its own
  # (`Pipeline` stays untouched) — `terminal_reason` is the existing seam
  # `FeatureRunner` reads to short-circuit straight to the specific reason,
  # shared with `ChunkRunner`.
  #
  # Both paths are reachable only from `remediate_then_reanalyze/3`, i.e. only
  # after the `{:remediate, …}` branch already recorded the analyze run that
  # triggered the corrective step — and the agent they return is the
  # **remediation** agent, not that analyze run. So both flag
  # `analyze_attempt_recorded?`, telling `FeatureRunner` to write the
  # checkpoint alone rather than record this agent as the `:analyze` attempt.
  # Without it the remediation step's outcome, cost and transcript overwrite
  # the analyze run at the same `attempt_id`, and analyze's own record is lost.
  defp halt(ctx, state, agent, reason) do
    Logger.info(
      "feature #{ctx.feature.id} analyze auto-remediation halted — #{halt_log_reason(reason)}"
    )

    patch(agent,
      last_outcome: :error,
      last_signals: %{},
      terminal_reason: {:halted, reason},
      analyze_remediation: provenance(state),
      analyze_runs: state.analyze_runs,
      analyze_attempt_recorded?: true
    )
  end

  defp halt_log_reason(:superseded), do: "superseded by a new run"

  # 063: same shape as `halt/4`, but the feature ends `:escalated`.
  defp escalate(ctx, state, agent, reason) do
    Logger.info(
      "feature #{ctx.feature.id} analyze auto-remediation escalated — " <>
        Autonomous.Report.format_reason(reason)
    )

    patch(agent,
      last_outcome: :error,
      last_signals: %{},
      terminal_reason: {:escalated, reason},
      analyze_remediation: provenance(state),
      analyze_runs: state.analyze_runs,
      analyze_attempt_recorded?: true
    )
  end

  defp fail(ctx, state, agent) do
    Logger.warning(
      "feature #{ctx.feature.id} analyze auto-remediation failed — remediation step errored " <>
        "on attempt #{state.attempts_used}/#{state.settings.attempt_limit}"
    )

    patch(agent,
      last_outcome: :error,
      last_signals: %{},
      terminal_reason: {:failed, remediation_failure(agent, state)},
      analyze_remediation: provenance(state),
      analyze_runs: state.analyze_runs,
      analyze_attempt_recorded?: true
    )
  end

  # 034: a remediation session that died on both attempts names the CLI's own
  # message; any other remediation failure keeps its historical reason.
  defp remediation_failure(%{state: %{last_signals: %{session_died: %{} = d}}}, state),
    do: {:session_died, {:remediation, state.attempts_used}, d}

  # 071: a remediation session cut at its deadline names the deadline and the command still
  # running (a session death takes precedence). Same cell, same status, same retry.
  defp remediation_failure(%{state: %{last_signals: %{deadline: %{} = d}}}, state),
    do: {:deadline_exceeded, {:remediation, state.attempts_used}, d}

  defp remediation_failure(_agent, _state), do: :remediation_failed

  # Provenance, never budget (FR-015): recorded so an operator can see what was
  # already tried. Absent when the loop made no attempt.
  defp provenance(%{attempts_used: 0}), do: nil

  defp provenance(state) do
    %{
      attempts_used: state.attempts_used,
      limit: state.settings.attempt_limit,
      threshold: Atom.to_string(state.settings.threshold),
      enabled: true
    }
  end

  defp patch(agent, kvs), do: %{agent | state: Map.merge(agent.state, Map.new(kvs))}
end
