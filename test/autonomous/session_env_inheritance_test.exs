defmodule Autonomous.SessionEnvInheritanceTest do
  @moduledoc """
  Feature 041 FR-014 / 053 / 048 / 054 / 059 / 060, rewritten for the v3 harness (065, FR-012):
  what a session's agent process receives.

  The agent gets the VM's OS environment plus the request's `env` overlay
  (`SessionRequest.env`, `env_mode: :overlay`). The overlay carries the shell limits and, when a
  volume or target `PATH` is declared, the prefixed `PATH` — nothing else. Variables the VM
  deletes at boot (publishing credentials, declared environment, run defaults) never reach the
  agent. These tests read the env the fake ACP agent actually received
  (`FakeAcp.received/0`), not the request struct alone.

  Observed (065): the agent inherits the OS environment the VM was *started* with, not one
  changed by `System.put_env/2` afterwards. In the container that is the compose env, so a
  variable declared there reaches every session; a test cannot add one at run time, so
  inheritance is checked on a variable present at VM start (`HOME`).

  Feature 068: the container env is still inherited, except the orchestrator-only list in
  `Autonomous.SessionEnv` (`MIX_ENV`, `PHX_SERVER`, Erlang start and `RELEASE_*` variables),
  which the overlay unsets; `session_env_isolation_test.exs` guards that exclusion.
  """
  # Mutates the process environment.
  use ExUnit.Case, async: false

  alias Autonomous.{FakeAcp, Feature, PhaseRequest, PhaseSession}

  @moduletag :tmp_dir

  @declared "CARGO_TARGET_DIR"
  @prefixed_path "/var/lib/autonomous/volumes/rust/cargo/bin:" <>
                   (System.get_env("PATH") || "/usr/bin")

  @prefix_vars ~w(AUTONOMOUS_VOLUME_PATH AUTONOMOUS_TARGET_PATH)
  @publishing ~w(SSH_AUTH_SOCK GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN)
  @captured ~w(AUTONOMOUS_DECLARED_ENV AUTONOMOUS_RUN_DEFAULTS)

  setup do
    previous = Map.new([@declared, "PATH" | @prefix_vars], &{&1, System.get_env(&1)})

    System.put_env(@declared, "/var/lib/autonomous/volumes/cargo-target")
    System.put_env("PATH", @prefixed_path)
    Enum.each(@prefix_vars, &System.delete_env/1)

    on_exit(fn ->
      FakeAcp.reset()

      for {key, value} <- previous do
        if value, do: System.put_env(key, value), else: System.delete_env(key)
      end
    end)
  end

  defp feature do
    %Feature{
      id: "001",
      number: 1,
      slug: "core-ledger",
      path: "/abs/docs/breakdown/001-core-ledger.md"
    }
  end

  # Every request builder a session goes through: phase, implement chunk,
  # remediation, PR describe.
  defp requests do
    [
      PhaseRequest.build(feature(), :plan),
      PhaseRequest.build(feature(), :implement),
      PhaseRequest.build_remediation(feature(), "sonnet", prompt: "fix it"),
      PhaseRequest.build(feature(), :describe)
    ]
  end

  # Run `request` through a real session against the fake agent; return the env it received.
  defp received_env(request, dir) do
    FakeAcp.configure(FakeAcp.scenario(:default))
    result = PhaseSession.run(%{request | cwd: dir}, 20_000)
    assert result.status == :ok
    FakeAcp.last_env()
  end

  test "no request builder sets or overrides the declared variable or PATH (nothing declared)" do
    for %{env: env} <- requests() do
      refute Map.has_key?(env, @declared)
      refute Map.has_key?(env, "PATH")
    end
  end

  test "no request launch env carries an agent-root marker (063)" do
    for %{env: env} <- requests() do
      refute Map.has_key?(env, "AUTONOMOUS_AGENT_ROOT")
      refute Map.has_key?(env, "AUTONOMOUS_CONTAINER")
    end
  end

  test "the agent receives the shell limits and what the VM started with", %{tmp_dir: dir} do
    request = PhaseRequest.build(feature(), :implement)
    env = received_env(request, dir)

    assert env["HOME"] == System.get_env("HOME")
    assert env["PATH"] not in [nil, ""]

    # shell limits travel in the overlay
    assert request.env != %{}

    # 068: a `false` overlay value unsets the variable (MIX_ARCHIVES: re-set by the mise
    # `python3` shim that launches the fake agent, see session_env_isolation_test); every
    # other value must arrive as set.
    for {name, value} <- request.env, name != "MIX_ARCHIVES" do
      if value == false,
        do: refute(Map.has_key?(env, name), "#{name} reached the agent"),
        else: assert(env[name] == value, "#{name} did not reach the agent")
    end
  end

  describe "target image PATH prefix (feature 053)" do
    @target "/opt/mise/shims:/opt/mise/bin"

    test "every builder puts the target dirs first in the launch env PATH" do
      System.put_env("AUTONOMOUS_TARGET_PATH", @target)
      expected = @target <> ":" <> @prefixed_path

      for request <- requests(), do: assert(request.env["PATH"] == expected)
    end

    test "volume dirs stay ahead of the target dirs" do
      System.put_env("AUTONOMOUS_VOLUME_PATH", "/v/go/bin")
      System.put_env("AUTONOMOUS_TARGET_PATH", @target)

      for request <- requests() do
        assert request.env["PATH"] =~ ~r{^/v/go/bin:/opt/mise/shims:/opt/mise/bin:}
      end
    end

    test "the agent receives the prefixed PATH", %{tmp_dir: dir} do
      System.put_env("AUTONOMOUS_TARGET_PATH", @target)
      request = PhaseRequest.build(feature(), :plan)
      env = received_env(request, dir)

      assert String.starts_with?(env["PATH"], @target <> ":")
      # the VM's own erts dir is the only entry the launch path drops
      assert String.starts_with?(request.env["PATH"], @target <> ":")
    end
  end

  # FR-012: the VM deletes these at boot (`config/runtime.exs`); no builder sets them, so no
  # agent can receive them.
  test "the agent receives no publishing credential, declared environment or run defaults",
       %{tmp_dir: dir} do
    for request <- requests() do
      for name <- @publishing ++ @captured do
        refute Map.has_key?(request.env, name), "#{name} set by a request builder"
      end
    end

    env = received_env(PhaseRequest.build(feature(), :plan), dir)

    for name <- @publishing ++ @captured do
      refute Map.has_key?(env, name), "#{name} reaches the agent"
    end
  end

  test "the VM OS env does not hold the run defaults or declared environment after boot capture" do
    assert System.get_env("AUTONOMOUS_RUN_DEFAULTS") == nil
    assert System.get_env("AUTONOMOUS_DECLARED_ENV") == nil
  end

  # Feature 060, FR-011/FR-015: registry tokens are the one credential class every session
  # inherits. The VM keeps them in its OS env; no builder sets, filters or overrides one.
  describe "registry tokens (feature 060)" do
    @registry_var "AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM"

    setup do
      previous = System.get_env(@registry_var)
      System.put_env(@registry_var, "npm-secret-1234")

      on_exit(fn ->
        if previous,
          do: System.put_env(@registry_var, previous),
          else: System.delete_env(@registry_var)
      end)
    end

    test "the token is not removed from the VM OS env by boot configuration" do
      assert System.get_env(@registry_var) == "npm-secret-1234"
    end

    test "no request builder sets, filters or overrides a registry token" do
      for request <- requests(), {name, _} <- request.env do
        refute String.starts_with?(to_string(name), "AUTONOMOUS_REGISTRY_TOKEN_"),
               "#{name} is set by a request builder"
      end
    end

    test "boot configuration neither captures nor deletes registry variables" do
      refute File.read!("config/runtime.exs") =~ "REGISTRY_TOKEN"
    end

    test "the other captured variables stay uninherited", %{tmp_dir: dir} do
      env = received_env(PhaseRequest.build(feature(), :plan), dir)

      for name <- @captured ++ @publishing, do: refute(Map.has_key?(env, name))
    end
  end

  # Feature 066, FR-011: the credential variables of every catalogued harness reach a session
  # the way the registry tokens do (the VM's OS environment, untouched) and reach no helper that
  # does not need them.
  describe "harness credential variables (feature 066)" do
    defp credential_vars,
      do: for(d <- Autonomous.HarnessCatalog.all(), name <- d.credentials.env, do: name)

    test "the catalog names credential variables for each harness" do
      assert "ANTHROPIC_API_KEY" in credential_vars()
      assert "STUB_API_KEY" in credential_vars()
    end

    test "no request builder sets, filters or overrides one, for any routed harness" do
      requests =
        for harness <- Autonomous.HarnessCatalog.names(),
            do: PhaseRequest.build(feature(), :plan, harness: harness)

      for request <- requests, name <- credential_vars() do
        refute Map.has_key?(request.env, name), "#{name} is set by a request builder"
      end
    end

    test "boot configuration neither captures nor deletes one" do
      runtime = File.read!("config/runtime.exs")

      for name <- credential_vars() do
        refute runtime =~ name, "config/runtime.exs handles #{name}"
      end
    end

    test "no helper environment the orchestrator builds carries one" do
      publish = %{
        "SSH_AUTH_SOCK" => "/s",
        "GH_CONFIG_DIR" => "/c",
        "GH_TOKEN" => "t",
        "GITHUB_TOKEN" => "t"
      }

      for tool <- [:git, :gh], mode <- [:ssh_agent, :https_token] do
        {_args, env} = Autonomous.PublishAuth.command_env(publish, tool, mode)

        for {name, _value} <- env, credential <- credential_vars() do
          refute name == credential, "#{credential} passed to #{tool}"
        end
      end
    end

    test "the credential variables are masked in conversation text, every harness" do
      for name <- credential_vars(), do: assert(name in Autonomous.CredentialMask.names())
    end
  end

  # Opt-in: the real CLI starts under the overlay env (costs nothing, needs `claude` on PATH).
  @tag :integration
  test "the real claude CLI starts under the request env overlay" do
    request = PhaseRequest.build(feature(), :plan)
    {out, status} = System.cmd("claude", ["--version"], env: Map.to_list(request.env))

    assert status == 0
    assert out =~ ~r/\d+\.\d+/
  end
end
