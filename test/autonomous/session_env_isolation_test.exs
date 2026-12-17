defmodule Autonomous.SessionEnvIsolationTest do
  @moduledoc """
  Feature 068 guard: orchestrator-only variables (`Autonomous.SessionEnv`) never reach an
  agent process unless the target declares them.

  The baseline is the environment a session with an empty overlay receives
  (`FakeAcp.last_env/0` for a raw `SessionRequest`): what the VM started with. Every listed
  name in the baseline must be absent from what each request builder's session receives.
  """
  use ExUnit.Case, async: false

  alias Autonomous.{FakeAcp, Feature, PhaseRequest, PhaseSession, SessionEnv, SessionRequest}

  @moduletag :tmp_dir

  # The fake agent runs through the mise `python3` shim, which sets `MIX_ARCHIVES` again in the
  # child (research R7: a toolchain's own value, not the orchestrator's). The request-level test
  # below still proves the overlay unsets it for every kind.
  @shim_reset ~w(MIX_ARCHIVES)

  setup do
    on_exit(&FakeAcp.reset/0)
  end

  defp feature do
    %Feature{
      id: "001",
      number: 1,
      slug: "core-ledger",
      path: "/abs/docs/breakdown/001-core-ledger.md"
    }
  end

  defp builders(opts) do
    [
      {:plan, fn -> PhaseRequest.build(feature(), :plan, opts) end},
      {:implement, fn -> PhaseRequest.build(feature(), :implement, opts) end},
      {:remediation,
       fn -> PhaseRequest.build_remediation(feature(), "sonnet", [prompt: "fix it"] ++ opts) end},
      {:auto_remediation,
       fn ->
         PhaseRequest.build_remediation(feature(), "opus", [prompt: "auto fix"] ++ opts)
       end},
      {:describe, fn -> PhaseRequest.build(feature(), :describe, opts) end},
      {:init, fn -> PhaseRequest.build_init([cwd: "/tmp"] ++ opts) end}
    ]
  end

  defp received(request, dir) do
    FakeAcp.configure(FakeAcp.scenario(:default))
    result = PhaseSession.run(%{request | cwd: dir}, 20_000)
    assert result.status == :ok
    FakeAcp.last_env()
  end

  defp baseline(dir) do
    request =
      SessionRequest.new!(
        prompt: "baseline",
        cwd: dir,
        model: "sonnet",
        env: %{},
        deadline_ms: 20_000,
        phase: :plan
      )

    received(request, dir)
  end

  test "baseline holds the Erlang start variables (guard is not vacuous)", %{tmp_dir: dir} do
    base = baseline(dir)
    for name <- ~w(ROOTDIR BINDIR EMU PROGNAME), do: assert(Map.has_key?(base, name), name)
  end

  test "no session kind receives a baseline orchestrator-only variable", %{tmp_dir: dir} do
    leaked =
      baseline(dir)
      |> Map.keys()
      |> Enum.filter(&SessionEnv.orchestrator_only?/1)
      |> Kernel.--(@shim_reset)

    assert leaked != []

    for {kind, build} <- builders(declared_env: []), name <- leaked do
      env = received(build.(), dir)

      refute Map.has_key?(env, name),
             "#{name} reached the :#{kind} session (not declared by the fixture)"
    end
  end

  test "RELEASE_* names seen in the VM are mapped to false for every kind" do
    for {kind, build} <-
          builders(declared_env: [], vm_env_names: ["RELEASE_FIXTURE_X", "RELEASE_COOKIE"]) do
      env = build.().env

      assert env["RELEASE_FIXTURE_X"] == false, "RELEASE_FIXTURE_X not unset in :#{kind}"
      assert env["RELEASE_COOKIE"] == false, "RELEASE_COOKIE not unset in :#{kind}"

      for name <- SessionEnv.names(),
          do: assert(env[name] == false, "#{name} not unset in :#{kind}")
    end
  end

  test "a declared value reaches every kind; the rest is inherited unchanged", %{tmp_dir: dir} do
    base = baseline(dir)

    for {kind, build} <-
          builders(declared_env: [{"MIX_ENV", "declared-prod"}, {"PHX_SERVER", ""}]) do
      request = build.()
      env = received(request, dir)

      assert env["MIX_ENV"] == "declared-prod", "declared MIX_ENV lost in :#{kind}"
      assert env["PHX_SERVER"] == "", "declared empty PHX_SERVER lost in :#{kind}"
      assert request.env["MIX_ENV"] == "declared-prod"

      # Non-list inherited variable and shell limits are untouched (FR-003, FR-004).
      assert env["HOME"] == base["HOME"], "HOME changed in :#{kind}"
      assert Map.has_key?(request.env, "PATH") or env["PATH"] == base["PATH"]
    end
  end
end
