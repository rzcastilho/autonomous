defmodule Autonomous.RetiredPlanStack059Test do
  @moduledoc """
  Feature 059, US5: `AUTONOMOUS_PLAN_STACK` is a retired variable. `config/runtime.exs`
  refuses it at any value (empty included) outside `:test`, naming `run.plan_stack`.
  """
  # Mutates the process environment.
  use ExUnit.Case, async: false

  @runtime Path.expand("../../config/runtime.exs", __DIR__)

  setup do
    previous = System.get_env("AUTONOMOUS_PLAN_STACK")

    on_exit(fn ->
      if previous,
        do: System.put_env("AUTONOMOUS_PLAN_STACK", previous),
        else: System.delete_env("AUTONOMOUS_PLAN_STACK")
    end)

    System.delete_env("AUTONOMOUS_PLAN_STACK")
    :ok
  end

  defp evaluate(env), do: Config.Reader.read!(@runtime, env: env, target: :host)

  for value <- ["Python 3", "", "0"] do
    test "set to #{inspect(value)} raises naming the variable and run.plan_stack" do
      System.put_env("AUTONOMOUS_PLAN_STACK", unquote(value))

      error = assert_raise RuntimeError, fn -> evaluate(:dev) end
      assert error.message =~ "AUTONOMOUS_PLAN_STACK is retired (059)"
      assert error.message =~ "run.plan_stack"
    end
  end

  test "unset boots unchanged and sets no plan_stack" do
    config = evaluate(:dev)
    refute config |> Keyword.get(:autonomous, []) |> Keyword.has_key?(:plan_stack)
  end

  test "the :test env stays unsteered by the variable" do
    System.put_env("AUTONOMOUS_PLAN_STACK", "Python 3")
    assert evaluate(:test)
  end
end
