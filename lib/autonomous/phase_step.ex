defmodule Autonomous.PhaseStep do
  @moduledoc """
  Run one phase: `[:speckit, :phase]` telemetry span, transient-retry policy.
  Extracted from `FeatureRunner` (research R8) so `AnalyzeRunner`'s
  attempt-numbered analyze/remediation records can share this exact machinery
  via `:span_meta` without duplicating it.

  Returns the agent so the caller (`FeatureRunner`, `AnalyzeRunner`) can
  persist the attempt/checkpoint/transcript through `Store.Writer` in its own
  boundary transaction (018).
  """

  require Logger

  alias Jido.{AgentServer, Signal}

  alias Autonomous.{
    Config,
    Feature,
    HarnessRoute,
    PhaseResult,
    PhaseSession,
    Pipeline,
    Workers
  }

  @doc """
  Run `phase` for `feature` via the agent at `pid`, retrying transient
  failures. Options:

    * `:step` (required) — the pipeline step number, for the span meta.
    * `:timeout` (required) — the session's wall-clock **deadline** (ms),
      enforced inside the action by `PhaseSession`; the `AgentServer.call/3`
      timeout is derived from it (`PhaseSession.call_timeout/1`).
    * `:retries` — transient-retry budget (default `Config.phase_max_retries/0`).
    * `:span_meta` — extra keys merged into the `[:speckit, :phase]` span
      meta (e.g. `%{attempt:, limit:}`).
    * `:operator_answers` — (029) the rendered "Operator answers" block for
      an interactive-clarify re-run; threaded into every retry of this same
      call, `nil` (default) is a no-op everywhere else.
  """
  @spec run(pid(), Feature.t(), Pipeline.phase(), keyword()) :: struct()
  def run(pid, feature, phase, opts) do
    step = Keyword.fetch!(opts, :step)
    timeout = Keyword.fetch!(opts, :timeout)
    retries = Keyword.get(opts, :retries, Config.phase_max_retries())
    span_meta = Keyword.get(opts, :span_meta, %{})
    operator_answers = Keyword.get(opts, :operator_answers)
    # 070: travels with `span_meta`, so every retry and the span carry the attempt (and the
    # limit, which only the console reads).
    span_meta =
      case Keyword.get(opts, :bugfix_attempt) do
        nil ->
          span_meta

        attempt ->
          Map.merge(span_meta, %{
            bugfix_attempt: attempt,
            bugfix_max_attempts: Keyword.get(opts, :bugfix_max_attempts),
            # 072: the re-fix in progress and the two routing settings ride with the attempt.
            bugfix_refix: Keyword.get(opts, :bugfix_refix, 0),
            bugfix_max_refixes: Keyword.get(opts, :bugfix_max_refixes, 0),
            bugfix_accept_deferred: Keyword.get(opts, :bugfix_accept_deferred, false)
          })
      end

    # 040: ordinal of the attempt row this call becomes (analyze run `k`).
    ordinal = Keyword.get(opts, :ordinal, 1)

    run_with_retry(
      pid,
      feature,
      phase,
      step,
      timeout,
      span_meta,
      retries,
      operator_answers,
      nil,
      ordinal,
      []
    )
  end

  # Re-run a phase that failed transiently (a server/API drop, not a real
  # error) up to `retries` times before giving up. Real errors and most gate
  # outcomes (signals, not `:error`) fall straight through.
  #
  # `background_retry` (032, FR-002a) is the stranded-command list from the
  # previous attempt when — and only when — that attempt was retried for ending
  # on a backgrounded command; it rides the retry's `"phase.run"` signal so the
  # prompt carries the corrective note. Every other retry passes `nil`.
  defp run_with_retry(
         pid,
         feature,
         phase,
         step,
         timeout,
         span_meta,
         retries,
         operator_answers,
         background_retry,
         ordinal,
         carried
       ) do
    agent =
      run_once(
        pid,
        feature,
        phase,
        step,
        timeout,
        span_meta,
        operator_answers,
        background_retry,
        ordinal
      )

    # 040 (FR-020): a retried phase keeps one ref per session, in order.
    refs = carried ++ (agent.state.conversations || [])
    agent = %{agent | state: Map.put(agent.state, :conversations, refs)}
    st = agent.state

    case retries > 0 and retry_reason(st) do
      false ->
        agent

      nil ->
        agent

      reason ->
        if Workers.drain_requested?() do
          # 069: a retry is a new session; a requested drain replaces it with a
          # superseded halt (session death already returned `nil` above).
          Logger.info(
            "feature #{feature.id} phase #{phase} #{reason} — drain requested, not retrying"
          )

          %{agent | state: Map.put(agent.state, :terminal_reason, {:halted, :superseded})}
        else
          retry(
            pid,
            feature,
            phase,
            step,
            timeout,
            span_meta,
            retries,
            operator_answers,
            ordinal,
            refs,
            st,
            reason
          )
        end
    end
  end

  defp retry(
         pid,
         feature,
         phase,
         step,
         timeout,
         span_meta,
         retries,
         operator_answers,
         ordinal,
         refs,
         st,
         reason
       ) do
    Logger.warning(
      "feature #{feature.id} phase #{phase} #{reason}#{died_detail(st)} — retrying (#{retries} left)"
    )

    run_with_retry(
      pid,
      feature,
      phase,
      step,
      timeout,
      span_meta,
      retries - 1,
      operator_answers,
      background_cmds(st),
      ordinal,
      refs
    )
  end

  # Why this attempt is worth repeating, or `nil` to accept it as final.
  #
  # Beyond the original transient case, these outcomes are retried because both
  # are evidence the model *started* and stopped rather than deliberately
  # refusing, and neither reproduces deterministically — a fresh session is the
  # single most likely thing to fix them:
  #
  #   * `backgrounded` (032) — the session ended while a command the CLI moved to
  #     the background was still running; a retry carries a corrective note.
  #   * `outstanding_work?` — the session reported success with tool calls still
  #     unreturned, i.e. it ended its turn mid-flight.
  #   * `unfilled_artifact?` — the artifact exists but is the untouched Spec Kit
  #     template.
  #
  # A *plain* missing artifact is deliberately NOT retried: a phase that wrote
  # nothing at all usually refused for a deterministic reason (a contradictory
  # `plan_stack` being the common one), so a second session burns the same
  # model for the same refusal.
  defp retry_reason(st) do
    signals = st.last_signals || %{}

    cond do
      # Branch drift (027, US2) is checked first, ahead of every other test:
      # a drifted session is never retried, not even as a transient one — a
      # fresh session would only write to the same wrong branch again.
      Map.has_key?(signals, :branch_drift) ->
        nil

      # Missing dependency (063): the environment is fixed, so a fresh session
      # would meet the same gap. Never retried, whatever the outcome.
      Map.has_key?(signals, :missing_dependencies) ->
        nil

      # Session death (034): the CLI died before or without a result. A fresh
      # session is the likely fix (e.g. a transient torn config read); a drain
      # suppresses it like every other session start.
      died = session_died(signals) ->
        if retry_allowed?(), do: died_reason(died), else: nil

      st.last_outcome == :error and background_cmds(st) != nil ->
        "ended waiting on a backgrounded command"

      st.last_outcome != :error and not Map.get(signals, :unfilled_artifact?, false) ->
        nil

      PhaseResult.transient?(st.last_result) and st.last_outcome == :error ->
        "failed transiently"

      Map.get(signals, :outstanding_work?, false) ->
        "ended with work outstanding"

      Map.get(signals, :unfilled_artifact?, false) ->
        "left its artifact as an unfilled template"

      true ->
        nil
    end
  end

  defp session_died(signals) do
    case Map.get(signals, :session_died) do
      %{kind: _} = d -> d
      _ -> nil
    end
  end

  # FR-013: the retry warning carries the CLI's own message.
  defp died_detail(st) do
    case session_died(st.last_signals || %{}) do
      %{excerpt: excerpt} -> " (#{excerpt})"
      nil -> ""
    end
  end

  defp died_reason(%{kind: :start_failed}), do: "failed to start"
  defp died_reason(%{kind: :ended_early}), do: "ended without a result"

  # FR-010: never start another session into a drain.
  defp retry_allowed?, do: not Workers.drain_requested?()

  # The stranded-command list, or `nil` when the attempt did not strand any.
  defp background_cmds(st) do
    case Map.get(st.last_signals || %{}, :backgrounded) do
      [_ | _] = cmds -> cmds
      _ -> nil
    end
  end

  defp run_once(
         pid,
         feature,
         phase,
         step,
         timeout,
         span_meta,
         operator_answers,
         background_retry,
         ordinal
       ) do
    {:ok, %{agent: current}} = AgentServer.state(pid)
    model = HarnessRoute.model_for(phase, Map.get(current.state, :run_context))

    meta =
      %{feature_id: feature.id, phase: phase, model: model, step: step}
      |> Map.merge(span_meta)

    :telemetry.span([:speckit, :phase], meta, fn ->
      {:ok, %{agent: before}} = AgentServer.state(pid)

      Workers.session_started(timeout)

      signal_data =
        %{phase: phase, deadline_ms: timeout, conversation: [ordinal: ordinal]}
        |> Map.merge(
          Map.take(span_meta, [
            :bugfix_attempt,
            :bugfix_refix,
            :bugfix_max_refixes,
            :bugfix_accept_deferred
          ])
        )

      signal_data =
        if operator_answers,
          do: Map.put(signal_data, :operator_answers, operator_answers),
          else: signal_data

      signal_data =
        if background_retry,
          do: Map.put(signal_data, :background_retry, background_retry),
          else: signal_data

      {:ok, agent} = call(pid, "phase.run", signal_data, PhaseSession.call_timeout(timeout))

      agent = ensure_recorded(before, agent, phase)
      entry = List.first(agent.state.history) || %{}
      Logger.info("feature #{feature.id} phase #{phase} -> #{inspect(Map.get(entry, :outcome))}")

      {agent,
       Map.merge(meta, %{outcome: Map.get(entry, :outcome), cost: Map.get(entry, :cost, 0.0)})}
    end)
  end

  defp call(pid, type, data, timeout) do
    AgentServer.call(pid, Signal.new!(type, data, source: "/runner"), timeout)
  end

  @doc """
  Guard against a phase call that returned without recording anything.

  `Jido.AgentServer.call/3` replies `{:ok, agent}` even when the routed
  action never produced a state update — an action that raised, or that
  jido_action's executor turned into an error, surfaces only as a logged
  `Directive.Error`, and the agent comes back with the **previous** phase's
  `last_outcome`/`last_result` still in place. Read naively, a stale `:ok`
  would advance the pipeline past a phase that never ran (probed live: a
  timed-out-then-retried action returns exactly this shape).

  Every phase action appends one `history` entry on every path (success,
  harness error, gate divert), so "history did not grow" is the mechanical
  signature of a swallowed failure. When it fires the agent is patched to an
  unambiguous error result — `{:no_phase_result, phase}`, non-transient — so
  the caller fails the phase loudly instead of trusting the stale state.
  """
  @spec ensure_recorded(struct(), struct(), atom()) :: struct()
  def ensure_recorded(%{state: before}, %{state: after_state} = agent, phase) do
    if length(after_state.history || []) > length(before.history || []) do
      agent
    else
      Logger.error(
        "phase #{phase} call returned without recording a result — " <>
          "the action did not run to completion; failing the phase rather than trusting stale state"
      )

      result = %PhaseResult{status: :error, error: {:no_phase_result, phase}}

      %{
        agent
        | state:
            Map.merge(after_state, %{
              phase: phase,
              last_outcome: :error,
              last_signals: %{},
              last_result: result,
              conversations: [],
              history: [
                %{phase: phase, outcome: :error, error: result.error} | after_state.history || []
              ]
            })
      }
    end
  end
end
