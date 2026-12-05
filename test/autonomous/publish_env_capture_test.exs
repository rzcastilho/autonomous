defmodule Autonomous.PublishEnvCaptureTest do
  @moduledoc """
  Feature 048, FR-011a: `config/runtime.exs` captures the four publishing
  variables into app env and removes them from the VM's OS environment, so no
  agent session (a child of `erlexec`, which starts after config) inherits them.
  """
  # Mutates the process environment.
  use ExUnit.Case, async: false

  @names ~w(SSH_AUTH_SOCK GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN)
  @runtime Path.expand("../../config/runtime.exs", __DIR__)

  setup do
    previous = Map.new(@names, &{&1, System.get_env(&1)})

    on_exit(fn ->
      for {name, value} <- previous do
        if value, do: System.put_env(name, value), else: System.delete_env(name)
      end
    end)
  end

  defp evaluate do
    @runtime
    |> Config.Reader.read!(env: :test, target: :host)
    |> get_in([:autonomous, :publish_env])
  end

  test "the booted test VM carries none of the four variables" do
    for name <- @names, do: assert(System.get_env(name) == nil, "#{name} leaked into the VM")
  end

  test "the booted app env holds a value or nil for each variable" do
    env = Application.fetch_env!(:autonomous, :publish_env)
    assert Enum.sort(Map.keys(env)) == Enum.sort(@names)
  end

  test "evaluating runtime.exs moves each value into :publish_env and deletes it from the OS env" do
    System.put_env("SSH_AUTH_SOCK", "/run/autonomous/ssh-agent.sock")
    System.put_env("GH_CONFIG_DIR", "/run/autonomous/gh")
    System.put_env("GH_TOKEN", "ghp_example_token_value")
    System.put_env("GITHUB_TOKEN", "ghs_other_token_value")

    assert evaluate() == %{
             "SSH_AUTH_SOCK" => "/run/autonomous/ssh-agent.sock",
             "GH_CONFIG_DIR" => "/run/autonomous/gh",
             "GH_TOKEN" => "ghp_example_token_value",
             "GITHUB_TOKEN" => "ghs_other_token_value"
           }

    for name <- @names, do: assert(System.get_env(name) == nil)
  end

  test "absent and empty variables become nil" do
    System.put_env("GH_TOKEN", "")
    for name <- @names -- ["GH_TOKEN"], do: System.delete_env(name)

    assert evaluate() == Map.new(@names, &{&1, nil})
  end

  describe "declared environment (feature 054)" do
    setup do
      previous = System.get_env("AUTONOMOUS_DECLARED_ENV")

      on_exit(fn ->
        if previous,
          do: System.put_env("AUTONOMOUS_DECLARED_ENV", previous),
          else: System.delete_env("AUTONOMOUS_DECLARED_ENV")
      end)
    end

    defp declared do
      @runtime
      |> Config.Reader.read!(env: :test, target: :host)
      |> get_in([:autonomous, :declared_environment])
    end

    test "the booted test VM does not hold the variable" do
      assert System.get_env("AUTONOMOUS_DECLARED_ENV") == nil
    end

    test "evaluating runtime.exs captures it into :declared_environment and deletes it" do
      System.put_env("AUTONOMOUS_DECLARED_ENV", ~s({"version":1}))
      assert declared() == ~s({"version":1})
      assert System.get_env("AUTONOMOUS_DECLARED_ENV") == nil
    end

    test "unset and empty give nil" do
      System.delete_env("AUTONOMOUS_DECLARED_ENV")
      assert declared() == nil

      System.put_env("AUTONOMOUS_DECLARED_ENV", "")
      assert declared() == nil
    end
  end

  describe "run defaults (feature 059)" do
    setup do
      previous = System.get_env("AUTONOMOUS_RUN_DEFAULTS")

      on_exit(fn ->
        if previous,
          do: System.put_env("AUTONOMOUS_RUN_DEFAULTS", previous),
          else: System.delete_env("AUTONOMOUS_RUN_DEFAULTS")
      end)
    end

    defp run_defaults_raw do
      @runtime
      |> Config.Reader.read!(env: :test, target: :host)
      |> get_in([:autonomous, :run_defaults_raw])
    end

    test "evaluating runtime.exs captures it into :run_defaults_raw and deletes it" do
      System.put_env("AUTONOMOUS_RUN_DEFAULTS", ~s({"version":1,"run":{}}))
      assert run_defaults_raw() == ~s({"version":1,"run":{}})
      assert System.get_env("AUTONOMOUS_RUN_DEFAULTS") == nil
    end

    test "unset and empty give nil" do
      System.delete_env("AUTONOMOUS_RUN_DEFAULTS")
      assert run_defaults_raw() == nil

      System.put_env("AUTONOMOUS_RUN_DEFAULTS", "")
      assert run_defaults_raw() == nil
    end
  end
end
