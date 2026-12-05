defmodule Autonomous.CostTest do
  # Mutates app env and the process environment (model ids, prices).
  use ExUnit.Case, async: false

  alias Autonomous.{Cost, PhaseResult}

  @prices %{
    "claude-opus-5-5" => %{input: 4.0, output: 20.0, cache_read: 0.20, cache_write: 5.0},
    "claude-sonnet-5-5" => %{input: 2.0, output: 10.0, cache_read: 0.10, cache_write: 2.5},
    "claude-partial" => %{input: 1.0, output: 5.0}
  }
  @tokens %{input: 1000, output: 500, cache_read: 2000, cache_write: 300}
  # (1000×4 + 500×20 + 2000×0.2 + 300×5) / 1e6 for claude-opus-5-5
  @opus_usd (1000 * 4 + 500 * 20 + 2000 * 0.2 + 300 * 5) / 1_000_000

  setup do
    prices = Application.fetch_env(:autonomous, :model_prices)
    sonnet = System.get_env("ANTHROPIC_DEFAULT_SONNET_MODEL")
    opus = System.get_env("ANTHROPIC_DEFAULT_OPUS_MODEL")

    Application.put_env(:autonomous, :model_prices, @prices)
    System.delete_env("ANTHROPIC_DEFAULT_SONNET_MODEL")
    System.delete_env("ANTHROPIC_DEFAULT_OPUS_MODEL")

    on_exit(fn ->
      case prices do
        {:ok, v} -> Application.put_env(:autonomous, :model_prices, v)
        :error -> Application.delete_env(:autonomous, :model_prices)
      end

      restore("ANTHROPIC_DEFAULT_SONNET_MODEL", sonnet)
      restore("ANTHROPIC_DEFAULT_OPUS_MODEL", opus)
    end)
  end

  defp restore(name, nil), do: System.delete_env(name)
  defp restore(name, value), do: System.put_env(name, value)

  describe "reported cost" do
    test "a reported cost is :actual, labelled reported" do
      assert Cost.for_phase(:implement, %PhaseResult{cost_usd: 1.23}) == {1.23, :actual}
      assert Cost.label(:actual) == "reported"
    end

    test "a reported cost wins over tokens that could be priced" do
      pr = %PhaseResult{cost_usd: 0.42, tokens: @tokens}
      assert Cost.for_phase(:implement, pr, "claude-opus-5-5") == {0.42, :actual}
    end

    test "an ended-early session with a reported cost reports it (034)" do
      pr = %PhaseResult{cost_usd: 0.4, error: {:session_died, :ended_early, "boom"}}
      assert Cost.for_phase(:specify, pr) == {0.4, :actual}
    end
  end

  describe "priced tokens" do
    test "tokens × the full model id's price, per million" do
      pr = %PhaseResult{tokens: @tokens}
      assert {usd, :tokens} = Cost.for_phase(:implement, pr, "claude-opus-5-5")
      assert_in_delta usd, @opus_usd, 1.0e-12
      assert Cost.label(:tokens) == "from tokens"
    end

    test "the session's own model is used when none is passed" do
      pr = %PhaseResult{tokens: @tokens, model: "claude-sonnet-5-5"}
      assert {usd, :tokens} = Cost.for_phase(:implement, pr)
      assert_in_delta usd, (1000 * 2 + 500 * 10 + 2000 * 0.1 + 300 * 2.5) / 1_000_000, 1.0e-12
    end

    test "an alias resolves through ANTHROPIC_DEFAULT_*_MODEL to the full id" do
      System.put_env("ANTHROPIC_DEFAULT_OPUS_MODEL", "claude-opus-5-5")
      assert {usd, :tokens} = Cost.for_phase(:plan, %PhaseResult{tokens: @tokens}, "opus")
      assert_in_delta usd, @opus_usd, 1.0e-12
    end

    test "an alias with no pinned id has no price: estimate" do
      assert {_amount, :estimate} = Cost.for_phase(:plan, %PhaseResult{tokens: @tokens}, "opus")
    end

    test "an alias key in the price table is never consulted" do
      Application.put_env(:autonomous, :model_prices, %{
        "opus" => %{input: 1.0, output: 1.0, cache_read: 1.0, cache_write: 1.0}
      })

      System.delete_env("ANTHROPIC_DEFAULT_OPUS_MODEL")
      assert {_amount, :estimate} = Cost.for_phase(:plan, %PhaseResult{tokens: @tokens}, "opus")
    end
  end

  describe "estimate" do
    test "no cost and no tokens falls back to the per-phase estimate" do
      assert Cost.for_phase(:implement, %PhaseResult{cost_usd: nil}) == {7.88, :estimate}
      assert Cost.for_phase(:specify, %PhaseResult{}) == {0.63, :estimate}
      assert Cost.label(:estimate) == "estimate"
    end

    test "zero cost is treated as no cost" do
      assert {_amount, :estimate} = Cost.for_phase(:analyze, %PhaseResult{cost_usd: 0})
    end

    test "tokens for an unpriced model are estimated" do
      pr = %PhaseResult{tokens: @tokens}
      assert {_amount, :estimate} = Cost.for_phase(:implement, pr, "claude-unknown")
    end

    test "a partial price yields nil, so the figure is estimated, not partial" do
      assert Autonomous.Config.model_price("claude-partial") == nil
      pr = %PhaseResult{tokens: @tokens}
      assert {_amount, :estimate} = Cost.for_phase(:implement, pr, "claude-partial")
    end

    test "priced model but no tokens is estimated" do
      assert {_amount, :estimate} = Cost.for_phase(:implement, %PhaseResult{}, "claude-opus-5-5")
    end

    test "a session that ended early keeps the estimate fallback (034)" do
      pr = %PhaseResult{error: {:session_died, :ended_early, "boom"}}
      assert {amount, :estimate} = Cost.for_phase(:specify, pr)
      assert amount > 0
    end

    test "a session that never started costs {0.0, :estimate}, never reported (034/065)" do
      pr = %PhaseResult{error: {:session_died, :start_failed, "boom"}}
      assert Cost.for_phase(:specify, pr) == {0.0, :estimate}
      assert Cost.label(:estimate) == "estimate"
    end
  end

  describe "labels and roll-up kind" do
    test "pre-065 records keep their original labels" do
      assert Cost.label(:actual) == "reported"
      assert Cost.label(:estimate) == "estimate"
      assert Cost.label(nil) == "reported"
    end

    test "weakest/1 orders estimate < tokens < actual" do
      assert Cost.weakest([:actual, :actual]) == :actual
      assert Cost.weakest([:actual, :tokens]) == :tokens
      assert Cost.weakest([:actual, :tokens, :estimate]) == :estimate
      assert Cost.weakest([]) == :estimate
    end

    test "a roll-up result carries its weakest kind" do
      pr = %PhaseResult{cost_usd: 3.5, cost_kind: :tokens}
      assert Cost.for_phase(:implement, pr) == {3.5, :tokens}
      assert Cost.for_phase(:implement, %{pr | cost_kind: :estimate}) == {3.5, :estimate}
      assert Cost.for_phase(:implement, %{pr | cost_kind: nil}) == {3.5, :actual}
    end
  end
end
