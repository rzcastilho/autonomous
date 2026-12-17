defmodule Autonomous.ConfigTest do
  use ExUnit.Case, async: false

  alias Autonomous.Config

  test "accessors read the configured values" do
    assert Config.repo() == "."
    assert Config.breakdown_dir() == "docs/breakdown"
    assert Config.worktree_root() == "../.speckit-worktrees"
    assert Config.implement_no_progress_limit() == 3

    # Empty by default: plan derives the stack from the target's own
    # constitution/manifest. Set per-target via run.plan_stack in .autonomous.toml — a stack that
    # contradicts the target makes plan refuse and ask an unanswerable question.
    assert Config.plan_stack() == []

    assert Config.speckit_version() == "v1.4.2"
    assert is_map(Config.models())
  end

  describe "conversation stderr caps" do
    for {fun, key} <- [
          {:conversation_stderr_head, :conversation_stderr_head},
          {:conversation_stderr_tail, :conversation_stderr_tail}
        ] do
      test "#{fun}/0 defaults to 1000, honours an override, raises on bad values" do
        key = unquote(key)
        fun = unquote(fun)
        prior = Application.fetch_env(:autonomous, key)

        on_exit(fn ->
          case prior do
            {:ok, v} -> Application.put_env(:autonomous, key, v)
            :error -> Application.delete_env(:autonomous, key)
          end
        end)

        Application.delete_env(:autonomous, key)
        assert apply(Config, fun, []) == 1000

        Application.put_env(:autonomous, key, 5)
        assert apply(Config, fun, []) == 5

        for bad <- [0, -1, "10", 1.5, nil] do
          Application.put_env(:autonomous, key, bad)

          assert_raise ArgumentError, ~r/must be a positive integer/, fn ->
            apply(Config, fun, [])
          end
        end
      end
    end
  end

  describe "issue limits (051)" do
    @issue_keys [:issue_body_max_bytes, :issue_read_timeout_ms]

    setup do
      prior = for k <- @issue_keys, do: {k, Application.fetch_env(:autonomous, k)}

      on_exit(fn ->
        for {k, v} <- prior do
          case v do
            {:ok, val} -> Application.put_env(:autonomous, k, val)
            :error -> Application.delete_env(:autonomous, k)
          end
        end
      end)

      for k <- @issue_keys, do: Application.delete_env(:autonomous, k)
      :ok
    end

    test "defaults, override and bad value" do
      assert Config.issue_body_max_bytes() == 65_536
      assert Config.issue_read_timeout_ms() == 15_000

      Application.put_env(:autonomous, :issue_body_max_bytes, 100)
      assert Config.issue_body_max_bytes() == 100

      for k <- @issue_keys, bad <- [0, -1, "10", nil] do
        Application.put_env(:autonomous, k, bad)

        assert_raise ArgumentError, ~r/#{k}.*must be a positive integer/, fn ->
          apply(Config, k, [])
        end
      end
    end
  end

  describe "attachment limits (047)" do
    @limits [
      {:attachment_max_files, 10},
      {:attachment_max_file_bytes, 6_000_000},
      {:attachment_max_total_bytes, 25_000_000}
    ]

    setup do
      prior = for {k, _} <- @limits, do: {k, Application.fetch_env(:autonomous, k)}

      on_exit(fn ->
        for {k, v} <- prior do
          case v do
            {:ok, val} -> Application.put_env(:autonomous, k, val)
            :error -> Application.delete_env(:autonomous, k)
          end
        end
      end)

      for {k, _} <- @limits, do: Application.delete_env(:autonomous, k)
      :ok
    end

    test "defaults, override and bad value" do
      assert Config.attachment_max_files() == 10
      assert Config.attachment_max_file_bytes() == 6_000_000
      assert Config.attachment_max_total_bytes() == 25_000_000

      Application.put_env(:autonomous, :attachment_max_files, 3)
      assert Config.attachment_max_files() == 3

      for {k, fun} <- [
            {:attachment_max_files, :attachment_max_files},
            {:attachment_max_file_bytes, :attachment_max_file_bytes},
            {:attachment_max_total_bytes, :attachment_max_total_bytes}
          ],
          bad <- [0, -1, "10", nil] do
        Application.put_env(:autonomous, k, bad)

        assert_raise ArgumentError, ~r/must be a positive integer/, fn ->
          apply(Config, fun, [])
        end
      end
    end

    test "acp_frame_bytes reads the harness frame limit" do
      assert Config.acp_frame_bytes() == 16_777_216
    end

    test "per-file maximum derives from the frame limit and clamps (065, R10)" do
      # floor((16 MiB - 512 KiB) / 2 * 3/4)
      assert Autonomous.Attachments.Limits.max_file_bytes(16_777_216) == 6_094_848
      assert Config.attachment_max_file_bytes() == 6_000_000

      Application.put_env(:autonomous, :attachment_max_file_bytes, 10_000_000)
      assert Config.attachment_max_file_bytes() == 6_094_848
    end
  end

  test "model_for/1 returns the model alias per phase" do
    assert Config.model_for(:clarify) == "opus"
    assert Config.model_for(:implement) == "sonnet"
  end

  test "model_for/1 raises on an unconfigured phase" do
    assert_raise ArgumentError, ~r/no model configured for phase :bogus/, fn ->
      Config.model_for(:bogus)
    end
  end

  describe ":init route (feature 061)" do
    setup do
      prior_models = Application.fetch_env(:autonomous, :models)
      prior_costs = Application.fetch_env(:autonomous, :cost_estimates)

      on_exit(fn ->
        restore(:models, prior_models)
        restore(:cost_estimates, prior_costs)
      end)
    end

    defp restore(key, {:ok, v}), do: Application.put_env(:autonomous, key, v)
    defp restore(key, :error), do: Application.delete_env(:autonomous, key)

    test "model_for(:init) defaults to opus and follows a configured route" do
      assert Config.model_for(:init) == "opus"

      Application.put_env(:autonomous, :models, Map.put(Config.models(), :init, "sonnet"))
      assert Config.model_for(:init) == "sonnet"
    end

    test "cost_estimate(:init) defaults to 0.60 and follows a configured value" do
      assert Config.cost_estimate(:init) == 0.60

      Application.put_env(
        :autonomous,
        :cost_estimates,
        Map.put(Application.fetch_env!(:autonomous, :cost_estimates), :init, 1.25)
      )

      assert Config.cost_estimate(:init) == 1.25
    end

    test "the shared models map has no :init key by default" do
      refute Map.has_key?(Config.models(), :init)
    end

    test "Cost.for_phase(:init, …) falls back to the :init estimate" do
      assert Autonomous.Cost.for_phase(:init, %Autonomous.PhaseResult{cost_usd: nil}) ==
               {0.60, :estimate}
    end
  end

  test "put_env override is honored" do
    original = Application.get_env(:autonomous, :pr_remote)
    Application.put_env(:autonomous, :pr_remote, "upstream-override")

    on_exit(fn ->
      if original,
        do: Application.put_env(:autonomous, :pr_remote, original),
        else: Application.delete_env(:autonomous, :pr_remote)
    end)

    assert Config.pr_remote() == "upstream-override"
  end

  test "defaults apply when a key is unset" do
    original = Application.get_env(:autonomous, :plan_stack)
    Application.delete_env(:autonomous, :plan_stack)
    on_exit(fn -> Application.put_env(:autonomous, :plan_stack, original) end)
    assert Config.plan_stack() == []
  end

  test "the bugfix phases are routed to their harness defaults (070)" do
    for {phase, model} <- [assess: "opus", review: "opus", fix: "sonnet", test: "sonnet"] do
      assert Config.default_model("claude", phase) == model
      assert Config.models()[phase] == model
    end
  end
end
