defmodule Autonomous.Actions.RunAutoRemediation do
  @moduledoc """
  Run one corrective step of the analyze auto-remediation loop (feature 017)
  and fold the result into agent state. Routed by the `"auto_remediation.run"`
  signal (`data: %{prompt:, model:, attempt:}`).

  The request is built by the **existing** `PhaseRequest.build_remediation/3`,
  so the step inherits `permission_mode: :accept_edits`, the
  `Read Write Edit Bash Grep Glob` tool set, and the worktree `cwd` unchanged —
  no new request builder, no new permission (FR-014). Cost is charged under the
  dedicated `:auto_remediation` tag so an attempt with no reported actual is
  never free (FR-009b, SC-008).

  Like `RunRemediation`, it decides **no** control flow: `AnalyzeRunner` owns
  the loop's proceed/stop decision via `Remediation.next/2`.

  See `specs/017-analyze-auto-remediation/contracts/analyze_loop.md` §7.
  """

  use Jido.Action,
    name: "run_auto_remediation",
    description: "Run one analyze auto-remediation attempt and record it into agent state",
    schema: [
      prompt: [type: :string, required: true],
      model: [type: :string, required: true],
      attempt: [type: :pos_integer, required: true]
    ]

  require Logger

  @step "auto-remediation"

  alias Autonomous.{
    BranchGuard,
    Capability,
    Config,
    ConversationSite,
    Cost,
    HarnessRoute,
    Ledger,
    NeedsHuman,
    PhaseRequest,
    PhaseResult,
    PhaseSession,
    WorkspaceTrust,
    Worktree
  }

  @impl true
  def run(%{prompt: prompt, model: model, attempt: attempt}, context) do
    state = context[:agent].state

    collector = WorkspaceTrust.Collector.start()

    request =
      PhaseRequest.build_remediation(state.feature, model,
        cwd: worktree_path(state.worktree),
        layout: state.layout,
        prompt: prompt,
        deadline_ms: Config.phase_timeout(),
        harness: HarnessRoute.resolve(:auto_remediation, Map.get(state, :run_context))
      )

    {capture, request} =
      ConversationSite.open(
        ConversationSite.identity(state, :auto_remediation,
          kind: :auto_remediation,
          ordinal: attempt,
          attempt: attempt
        ),
        request
      )

    {result, refs} =
      ConversationSite.reduce(capture, fn ->
        PhaseSession.run(
          request,
          Config.phase_timeout(),
          ConversationSite.session_opts(capture, collector)
        )
      end)

    result = WorkspaceTrust.settle(result, collector)

    {outcome, signals} = classify(state.worktree, state.feature, result)

    {amount, kind} = Cost.for_phase(:auto_remediation, result)
    record_cost(state.ledger, amount, kind)

    {:ok,
     %{
       last_result: result,
       last_outcome: outcome,
       last_signals:
         signals
         |> PhaseResult.reset_background(Map.get(state, :last_signals))
         |> PhaseResult.reset_session_died(Map.get(state, :last_signals))
         |> PhaseResult.put_deadline(result)
         |> PhaseResult.reset_deadline(Map.get(state, :last_signals)),
       session_id: result.session_id || state.session_id,
       conversations: refs,
       cost_total: (state.cost_total || 0.0) + amount,
       history: [entry(attempt, outcome, amount, kind, result) | state.history]
     }}
  end

  # Branch-drift gate (027, US2) — same rule as RunFeaturePhase: a drifted
  # session's outcome is always an error, regardless of what the transcript
  # itself reported.
  defp classify(worktree, feature, result) do
    case branch_drift(worktree) do
      nil -> classify_died(worktree, feature, result)
      drift -> {:error, %{branch_drift: drift}}
    end
  end

  # Session-death gate (034) — after drift, ahead of the background-wait gate.
  defp classify_died(_worktree, _feature, %PhaseResult{error: {:session_died, _, _}} = result),
    do: {:error, %{session_died: PhaseResult.session_died(result)}}

  # Missing-dependency gate (063) — after drift and session death, ahead of the
  # background-wait gate. An unresolved `## NEEDS HUMAN` section in this
  # feature's `spec.md` means the session could not proceed in the fixed
  # environment; its own outcome is passed through.
  defp classify_died(worktree, feature, result) do
    case NeedsHuman.Scan.classify(worktree, feature, Capability.declared()) do
      nil -> classify_background(result)
      signals -> {outcome_of(result), signals}
    end
  end

  # Background-wait gate (032, US1): a session that ended while a command the CLI
  # moved to the background was still running is an incomplete session, never a
  # success. No suppression here — remediation has no artifact gate to vouch for it.
  defp classify_background(result) do
    case PhaseResult.stranded_background(result) do
      [_ | _] = cmds ->
        Logger.warning(
          "#{@step} ended waiting on backgrounded command(s): " <>
            "#{Enum.join(cmds, "; ")} — treating as incomplete"
        )

        {:error, %{outstanding_work?: true, backgrounded: cmds}}

      [] ->
        {outcome_of(result), %{}}
    end
  end

  defp branch_drift(%Worktree{branch: expected} = worktree) do
    case Worktree.current_branch(worktree) do
      {:ok, observed} ->
        case BranchGuard.check(expected, observed) do
          :ok -> nil
          {:drift, d} -> d
        end

      {:error, _reason} ->
        %{expected: expected, observed: {:detached, "unknown"}}
    end
  end

  defp branch_drift(_worktree), do: nil

  # A run that did not reach a successful terminal event is an error outcome
  # (covers :error and :incomplete) — same rule as RunFeaturePhase.
  defp outcome_of(%PhaseResult{status: :ok}), do: :ok
  defp outcome_of(%PhaseResult{}), do: :error

  defp entry(attempt, outcome, amount, kind, %PhaseResult{error: {:session_died, _, _} = error}),
    do: %{
      phase: :auto_remediation,
      attempt: attempt,
      outcome: outcome,
      cost: amount,
      cost_kind: kind,
      error: error
    }

  defp entry(attempt, outcome, amount, kind, _result),
    do: %{
      phase: :auto_remediation,
      attempt: attempt,
      outcome: outcome,
      cost: amount,
      cost_kind: kind
    }

  defp worktree_path(%{path: path}), do: path
  defp worktree_path(_), do: Config.repo()

  defp record_cost(nil, _amount, _kind), do: :ok
  defp record_cost(ledger, amount, kind), do: Ledger.record(ledger, nil, amount, kind)
end
