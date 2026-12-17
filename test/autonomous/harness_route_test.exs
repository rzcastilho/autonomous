defmodule Autonomous.HarnessRouteTest do
  # Feature 066, T020 / FR-003, FR-006: route resolution, the routed set, and model rules.
  use ExUnit.Case, async: false

  alias Autonomous.{HarnessRoute, RunContext}

  setup do
    prior = Application.fetch_env(:autonomous, :models)
    on_exit(fn -> restore(:models, prior) end)
    Application.delete_env(:autonomous, :models)
    :ok
  end

  defp restore(key, {:ok, v}), do: Application.put_env(:autonomous, key, v)
  defp restore(key, :error), do: Application.delete_env(:autonomous, key)

  defp ctx(default, routes), do: %RunContext{harness_default: default, harness_routes: routes}

  describe "resolve/2" do
    test "no route anywhere is the built-in default harness" do
      for key <- HarnessRoute.routable_keys(),
          do: assert(HarnessRoute.resolve(key, nil) == "claude")

      assert HarnessRoute.resolve(:implement, %RunContext{}) == "claude"
    end

    test "a key's own route wins over the default route, which wins over the built-in default" do
      c = ctx("stub", %{"plan" => "claude"})
      assert HarnessRoute.resolve(:plan, c) == "claude"
      assert HarnessRoute.resolve(:implement, c) == "stub"
      assert HarnessRoute.resolve("implement", c) == "stub"
    end

    test "a route without a default leaves the other keys on the built-in default" do
      c = ctx(nil, %{"implement" => "stub"})
      assert HarnessRoute.resolve(:implement, c) == "stub"
      assert HarnessRoute.resolve(:plan, c) == "claude"
    end

    test "remediation and auto_remediation are routable keys of their own" do
      c = ctx(nil, %{"remediation" => "stub", "auto_remediation" => "stub"})
      assert HarnessRoute.resolve(:remediation, c) == "stub"
      assert HarnessRoute.resolve(:auto_remediation, c) == "stub"
      assert HarnessRoute.resolve(:analyze, c) == "claude"
    end

    test "init is not routable" do
      refute :init in HarnessRoute.routable_keys()
    end
  end

  describe "routed/1" do
    test "the default plus every per-key route, deduplicated and sorted" do
      assert HarnessRoute.routed(nil) == ["claude"]
      assert HarnessRoute.routed(ctx(nil, %{"implement" => "stub"})) == ["claude", "stub"]

      assert HarnessRoute.routed(ctx("stub", %{"plan" => "claude", "tasks" => "stub"})) == [
               "claude",
               "stub"
             ]

      assert HarnessRoute.routed(ctx("stub", %{})) == ["stub"]
    end
  end

  describe "model/4" do
    test "an explicit model must be accepted by the routed harness" do
      c = ctx(nil, %{"implement" => "stub"})
      assert HarnessRoute.model(:implement, c, "fast") == {:ok, "fast"}
      assert HarnessRoute.model(:implement, c, "stub-x1") == {:ok, "stub-x1"}

      assert HarnessRoute.model(:implement, c, "opus") ==
               {:error, {:model_not_accepted, :implement, "opus", "stub"}}

      # the same model is fine where the harness is claude
      assert HarnessRoute.model(:plan, c, "opus") == {:ok, "opus"}

      assert HarnessRoute.model(:plan, c, "haiku") ==
               {:error, {:model_not_accepted, :plan, "haiku", "claude"}}
    end

    test "no explicit model: the routed harness's own default, never another's (FR-003)" do
      c = ctx(nil, %{"implement" => "stub"})
      assert HarnessRoute.model(:implement, c, nil) == {:ok, "stub-impl"}
      assert HarnessRoute.model(:plan, c, nil) == {:ok, "opus"}
      assert HarnessRoute.model(:specify, c, nil) == {:ok, "sonnet"}
      assert HarnessRoute.model(:specify, ctx("stub", %{}), nil) == {:ok, "fast"}
    end

    test "remediation takes the routed harness's default for the target phase" do
      assert HarnessRoute.model(:remediation, nil, nil, target: :plan) == {:ok, "opus"}
      assert HarnessRoute.model(:remediation, nil, nil, target: :tasks) == {:ok, "sonnet"}
      c = ctx(nil, %{"remediation" => "stub"})
      assert HarnessRoute.model(:remediation, c, nil, target: :implement) == {:ok, "stub-impl"}
      assert HarnessRoute.model(:remediation, c, nil, target: :plan) == {:ok, "deep"}
    end

    test "auto_remediation: the harness's default, or an explicit analyze model it accepts" do
      assert HarnessRoute.model(:auto_remediation, nil, nil) == {:ok, "opus"}

      Application.put_env(:autonomous, :models, %{analyze: "sonnet"})
      assert HarnessRoute.model(:auto_remediation, nil, nil) == {:ok, "sonnet"}

      # an analyze model another harness accepts is not carried over to the loop's harness
      Application.put_env(:autonomous, :models, %{analyze: "fast"})
      assert HarnessRoute.model(:auto_remediation, nil, nil) == {:ok, "opus"}
    end

    test "an explicit model in app env applies to the phase whichever harness it routes to" do
      Application.put_env(:autonomous, :models, %{plan: "deep"})
      c = ctx(nil, %{"plan" => "stub"})

      assert HarnessRoute.model(:plan, c, Autonomous.Config.explicit_models()[:plan]) ==
               {:ok, "deep"}

      assert HarnessRoute.model(:tasks, c, nil) == {:ok, "sonnet"}
    end
  end

  test "the four bugfix phases are routable keys (070)" do
    for key <- [:assess, :review, :fix, :test] do
      assert key in HarnessRoute.routable_keys()
      assert HarnessRoute.resolve(key, ctx(nil, %{Atom.to_string(key) => "stub"})) == "stub"
      assert HarnessRoute.resolve(key, nil) == "claude"
    end
  end
end
