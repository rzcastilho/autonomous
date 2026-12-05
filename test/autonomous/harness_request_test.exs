defmodule Autonomous.HarnessRequestTest do
  # FR-011: the v3 session request carries only what the contract honours. Built for every
  # phase (init, describe and remediation included) and compared by exact key set.
  use ExUnit.Case, async: true

  alias Autonomous.{Feature, Harness, PhaseRequest}

  @phases [:specify, :clarify, :plan, :tasks, :analyze, :implement, :converge, :describe]
  @never ~w(max_turns allowed_tools disallowed_tools approval_mode sandbox_mode system_prompt
            provider_session_id add_dirs turn_runtime_timeout_ms turn_idle_timeout_ms
            session_idle_timeout_ms permission_mode)a

  defp feature,
    do: %Feature{
      id: "001",
      number: 1,
      slug: "core-ledger",
      path: "/abs/docs/breakdown/001-core-ledger.md"
    }

  defp requests do
    for(phase <- @phases, do: {phase, PhaseRequest.build(feature(), phase, cwd: "/wt")}) ++
      [
        {:remediation,
         PhaseRequest.build_remediation(feature(), "sonnet", cwd: "/wt", prompt: "x")},
        {:init, PhaseRequest.build_init(cwd: "/wt/init")}
      ]
  end

  test "the v3 request has exactly cwd, model, env, env_mode and approval_timeout_ms" do
    for {phase, req} <- requests() do
      v3 = Harness.v3_request(req)

      assert v3 |> Map.keys() |> Enum.sort() ==
               [:approval_timeout_ms, :cwd, :env, :env_mode, :model],
             "#{phase}"

      assert v3.env_mode == :overlay
      assert v3.approval_timeout_ms == 30_000
      assert v3.cwd == Path.expand(req.cwd)
      assert Path.type(v3.cwd) == :absolute
      assert v3.model == req.model
      assert v3.env == req.env
    end
  end

  test "none of the retired or refused fields is ever sent" do
    for {phase, req} <- requests() do
      keys = req |> Harness.v3_request() |> Map.keys()
      assert Enum.filter(keys, &(&1 in @never)) == [], "#{phase}"

      assert req |> Map.from_struct() |> Map.keys() |> Enum.filter(&(&1 in @never)) == [],
             "#{phase}"
    end
  end

  test "the deadline stays with the orchestrator: it is not in the v3 request" do
    for {_phase, req} <- requests() do
      refute Map.has_key?(Harness.v3_request(req), :deadline_ms)
      assert is_integer(req.deadline_ms) and req.deadline_ms > 0
    end
  end

  test "the routed models are the aliases the harness accepted (Q3)" do
    assert PhaseRequest.build(feature(), :specify).model == "sonnet"
    assert PhaseRequest.build(feature(), :clarify).model == "opus"
    assert PhaseRequest.build_init(cwd: "/wt/init").model == Autonomous.Config.model_for(:init)
  end
end
