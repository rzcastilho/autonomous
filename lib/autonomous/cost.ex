defmodule Autonomous.Cost do
  @moduledoc """
  Resolve the cost to record in the `Ledger` for a completed phase
  (informational — 039: cost never gates work), and say how it was known (065).

  Three kinds, strongest first:

    * `:actual` — the provider reported a cost (`usage` `cost_usd`; stored value kept so
      pre-065 records need no mapping). Label `reported`.
    * `:tokens` — no reported cost, but per-class token counts and a configured price for the
      model: Σ tokens(class) × price(class) / 1 000 000. Label `from tokens`.
    * `:estimate` — the flat per-phase figure from config. Label `estimate`.
  """

  alias Autonomous.{Config, PhaseResult}

  @type kind :: :actual | :tokens | :estimate

  @classes [:input, :output, :cache_read, :cache_write]

  @doc """
  Return `{amount_usd, kind}` for `phase`'s result.

  `model` (an alias or a full id) is the model to price tokens with; it defaults to the one
  the session was started with (`PhaseResult.model`), then to the phase's routed model.

  A session that never started (034) spent nothing: `{0.0, :estimate}` — never `:actual`,
  because nothing was reported. One that ended early may have spent tokens it never
  reported, so it keeps the fallbacks.
  """
  @spec for_phase(atom(), PhaseResult.t(), String.t() | nil) :: {number(), kind()}
  def for_phase(phase, result, model \\ nil)

  def for_phase(_phase, %PhaseResult{error: {:session_died, :start_failed, _}}, _model),
    do: {0.0, :estimate}

  # A roll-up (the chunked implement step) carries the weakest kind of its parts.
  def for_phase(_phase, %PhaseResult{cost_usd: cost, cost_kind: kind}, _model)
      when is_number(cost) and cost > 0 and kind in [:tokens, :estimate],
      do: {cost, kind}

  def for_phase(_phase, %PhaseResult{cost_usd: cost}, _model) when is_number(cost) and cost > 0,
    do: {cost, :actual}

  def for_phase(phase, %PhaseResult{} = result, model) do
    case from_tokens(
           result,
           model || result.model || routed_model(phase, result.harness),
           result.harness
         ) do
      nil -> {Config.cost_estimate(phase), :estimate}
      usd -> {usd, :tokens}
    end
  end

  @doc "The operator-facing label of a cost kind (`nil` renders as `reported`, the pre-065 default)."
  @spec label(kind() | atom() | nil) :: String.t()
  def label(:tokens), do: "from tokens"
  def label(:estimate), do: "estimate"
  def label(_actual), do: "reported"

  @doc """
  The weakest of `kinds` (`:estimate` < `:tokens` < `:actual`); `:estimate` for none. A
  roll-up that includes an estimated part never reads as reported.
  """
  @spec weakest([kind() | atom()]) :: kind()
  def weakest(kinds) do
    cond do
      kinds == [] -> :estimate
      Enum.any?(kinds, &(&1 not in [:actual, :tokens])) -> :estimate
      :tokens in kinds -> :tokens
      true -> :actual
    end
  end

  defp routed_model(phase, harness) do
    Config.model_for(phase, harness)
  rescue
    _ -> nil
  end

  # `nil` when no tokens were reported or the model has no complete price.
  defp from_tokens(result, model, harness) do
    tokens = PhaseResult.tokens(result)

    with price when is_map(price) <- Config.model_price(model, harness),
         true <- Enum.sum(Enum.map(@classes, &Map.fetch!(tokens, &1))) > 0 do
      Enum.reduce(@classes, 0.0, fn class, acc ->
        acc + Map.fetch!(tokens, class) * Map.fetch!(price, class) / 1_000_000
      end)
    else
      _ -> nil
    end
  end
end
