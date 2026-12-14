defmodule Autonomous.Actions.RunRemediationTest do
  # async: false — the fake ACP agent is installed through the global :jido_harness provider config.
  use ExUnit.Case, async: false

  alias Autonomous.Actions.RunRemediation
  alias Autonomous.{FakeAcp, Feature}

  setup do
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  defp context(state_overrides \\ %{}) do
    base = %{
      feature: %Feature{id: "001", number: 1, slug: "s", path: "p.md"},
      worktree: nil,
      layout: nil,
      phase: :analyze,
      session_id: nil,
      ledger: nil,
      cost_total: 0.0,
      history: [],
      remediation_prompt: "Fix the money-type Critical.",
      remediation_model: nil
    }

    %{agent: %{state: Map.merge(base, state_overrides)}}
  end

  test "folds cost/history/last_outcome on success, no gate signals" do
    FakeAcp.configure(%{
      sessions: [
        %{steps: [%{text: "fixed it"}, %{usage: %{cost: 0.12}}], stop_reason: "end_turn"}
      ]
    })

    assert {:ok, update} = RunRemediation.run(%{}, context())

    assert FakeAcp.last_prompt() =~ "Fix the money-type Critical."

    assert update.last_outcome == :ok
    assert update.last_signals == %{}
    assert update.last_result.final_text == "fixed it"
    assert is_binary(update.session_id)
    assert update.cost_total == 0.12
    assert [%{phase: :remediation, outcome: :ok, cost: 0.12}] = update.history
  end

  test "a session that cannot start is an error outcome carrying the death — no cost recorded" do
    FakeAcp.use(:died_at_start)

    assert {:ok, update} = RunRemediation.run(%{}, context())

    assert update.last_outcome == :error
    assert %{session_died: %{kind: :start_failed}} = update.last_signals
    assert update.last_result.error |> elem(0) == :session_died
    assert [%{phase: :remediation, outcome: :error}] = update.history
  end

  test "an unknown remediation_model alias folds to an error outcome, no run started" do
    assert {:ok, update} =
             RunRemediation.run(%{}, context(%{remediation_model: "not-a-model"}))

    assert update.last_outcome == :error
    assert update.last_signals == %{}
    assert update.last_result == nil

    assert [%{phase: :remediation, outcome: :error, error: {:unknown_model, "not-a-model"}}] =
             update.history
  end

  describe "no containment env markers (039)" do
    test "carries neither retired marker (039)" do
      FakeAcp.use(:default)
      assert {:ok, _} = RunRemediation.run(%{}, context(%{}))
      env = FakeAcp.last_env()
      refute Map.has_key?(env, "AUTONOMOUS_ORCHESTRATED")
      refute Map.has_key?(env, "AUTONOMOUS_CONTAINMENT_PROFILE")
    end
  end

  describe "the background-wait gate (032, US1)" do
    test "a remediation that ends on a backgrounded command is an error, not a success" do
      FakeAcp.use(:backgrounded, command: "npm run test:e2e")

      assert {:ok, update} = RunRemediation.run(%{}, context())
      assert update.last_outcome == :error
      assert update.last_signals == %{outstanding_work?: true, backgrounded: ["npm run test:e2e"]}
    end
  end

  describe "the missing-dependency gate (063)" do
    defp worktree_with_marker(body) do
      tmp = Path.join(System.tmp_dir!(), "rem_md_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/001-s"))
      File.write!(Path.join(tmp, "specs/001-s/spec.md"), body)
      on_exit(fn -> File.rm_rf(tmp) end)
      %{path: tmp}
    end

    defp with_sdk(:capturing), do: FakeAcp.use(:default)
    defp with_sdk(:backgrounding), do: FakeAcp.use(:backgrounded, command: "npm run test:e2e")

    test "a hit returns the session's own outcome and only the signal" do
      with_sdk(:capturing)
      wt = worktree_with_marker("# spec\n\n## NEEDS HUMAN\n\n- `protoc`\n")

      assert {:ok, update} = RunRemediation.run(%{}, context(%{worktree: wt}))
      assert update.last_outcome == :ok
      assert update.last_signals == %{missing_dependencies: ["protoc"]}
    end

    test "067: a declared capability is annotated" do
      Autonomous.DeclaredEnvFixture.declare(web: "1.65.2")
      with_sdk(:capturing)
      wt = worktree_with_marker("## NEEDS HUMAN\n\n- `playwright`\n")

      assert {:ok, update} = RunRemediation.run(%{}, context(%{worktree: wt}))

      assert update.last_signals == %{
               missing_dependencies: ["playwright"],
               declared_capabilities: [{"playwright", :web}]
             }
    end

    test "a hit wins over a stranded background command" do
      with_sdk(:backgrounding)
      wt = worktree_with_marker("## NEEDS HUMAN\n\n- `protoc`\n")

      assert {:ok, update} = RunRemediation.run(%{}, context(%{worktree: wt}))
      assert update.last_signals == %{missing_dependencies: ["protoc"]}
    end

    test "no marker leaves classification untouched" do
      with_sdk(:capturing)
      wt = worktree_with_marker("# spec\n\nclean\n")

      assert {:ok, update} = RunRemediation.run(%{}, context(%{worktree: wt}))
      assert update.last_outcome == :ok
      assert update.last_signals == %{}
    end
  end
end
