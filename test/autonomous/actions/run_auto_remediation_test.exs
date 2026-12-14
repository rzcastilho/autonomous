defmodule Autonomous.Actions.RunAutoRemediationTest do
  # async: false — the fake ACP agent is installed through the global :jido_harness provider config.
  use ExUnit.Case, async: false

  alias Autonomous.Actions.RunAutoRemediation
  alias Autonomous.{FakeAcp, Feature}

  setup do
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  defp context(state_overrides) do
    base = %{
      feature: %Feature{id: "001", number: 1, slug: "s", path: "p.md"},
      worktree: nil,
      layout: nil,
      session_id: nil,
      ledger: nil,
      cost_total: 0.0,
      history: []
    }

    %{agent: %{state: Map.merge(base, state_overrides)}}
  end

  describe "no containment env markers (039)" do
    test "carries neither retired marker (039)" do
      FakeAcp.use(:default)

      assert {:ok, _} =
               RunAutoRemediation.run(
                 %{prompt: "fix it", model: "sonnet", attempt: 1},
                 context(%{})
               )

      env = FakeAcp.last_env()
      refute Map.has_key?(env, "AUTONOMOUS_ORCHESTRATED")
      refute Map.has_key?(env, "AUTONOMOUS_CONTAINMENT_PROFILE")
    end
  end

  describe "the background-wait gate (032, US1)" do
    test "an attempt that ends on a backgrounded command is an error" do
      FakeAcp.use(:backgrounded, command: "npm run test:e2e")

      params = %{prompt: "fix it", model: "sonnet", attempt: 1}
      assert {:ok, update} = RunAutoRemediation.run(params, context(%{}))
      assert update.last_outcome == :error
      assert update.last_signals == %{outstanding_work?: true, backgrounded: ["npm run test:e2e"]}
    end
  end

  describe "the missing-dependency gate (063)" do
    defp marker_worktree(body) do
      tmp = Path.join(System.tmp_dir!(), "autorem_md_#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(tmp, "specs/001-s"))
      File.write!(Path.join(tmp, "specs/001-s/spec.md"), body)
      on_exit(fn -> File.rm_rf(tmp) end)
      %{path: tmp}
    end

    defp use_sdk(:default), do: FakeAcp.use(:default)
    defp use_sdk(:backgrounded), do: FakeAcp.use(:backgrounded, command: "npm run test:e2e")

    test "a hit returns the session's own outcome and only the signal" do
      use_sdk(:default)
      wt = marker_worktree("# spec\n\n## NEEDS HUMAN\n\n- `protoc`\n")

      assert {:ok, update} =
               RunAutoRemediation.run(
                 %{prompt: "fix it", model: "sonnet", attempt: 1},
                 context(%{worktree: wt})
               )

      assert update.last_outcome == :ok
      assert update.last_signals == %{missing_dependencies: ["protoc"]}
    end

    test "067: a declared capability is annotated" do
      Autonomous.DeclaredEnvFixture.declare(web: "1.65.2")
      use_sdk(:default)
      wt = marker_worktree("## NEEDS HUMAN\n\n- `playwright`\n")

      assert {:ok, update} =
               RunAutoRemediation.run(
                 %{prompt: "fix it", model: "sonnet", attempt: 1},
                 context(%{worktree: wt})
               )

      assert update.last_signals == %{
               missing_dependencies: ["playwright"],
               declared_capabilities: [{"playwright", :web}]
             }
    end

    test "a hit wins over a stranded background command" do
      use_sdk(:backgrounded)
      wt = marker_worktree("## NEEDS HUMAN\n\n- `protoc`\n")

      assert {:ok, update} =
               RunAutoRemediation.run(
                 %{prompt: "fix it", model: "sonnet", attempt: 1},
                 context(%{worktree: wt})
               )

      assert update.last_signals == %{missing_dependencies: ["protoc"]}
    end
  end
end
