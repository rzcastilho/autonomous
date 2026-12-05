defmodule Autonomous.HarnessChecksTest do
  # Feature 066, T017 / R8: the wording-dependent checks apply only where the harness's
  # description lists them; an absent check returns its neutral value and never runs against
  # another harness's output. Gates that read git state or artifacts are not touched.
  use ExUnit.Case, async: false

  alias Autonomous.{FakeAcp, PhaseResult, PhaseSession, SessionRequest, WorkspaceTrust}

  @moduletag :tmp_dir

  setup do
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  defp run(dir, harness, opts \\ []) do
    request =
      SessionRequest.new!(
        prompt: "go",
        cwd: dir,
        model: if(harness == "stub", do: "fast", else: "sonnet"),
        env: %{},
        deadline_ms: 10_000,
        phase: :plan,
        harness: harness
      )

    PhaseSession.run(request, 10_000, opts)
  end

  test "claude lists all three checks, the stub none" do
    assert Autonomous.HarnessCatalog.fetch!("claude").checks ==
             [:workspace_trust, :session_exit_stderr, :stranded_background]

    assert Autonomous.HarnessCatalog.fetch!("stub").checks == []
  end

  test "a stranded background command is reported for claude, not for the stub", %{tmp_dir: dir} do
    FakeAcp.use(:backgrounded)
    claude = run(dir, "claude")
    assert PhaseResult.stranded_background(claude) == ["sleep 60"]
    assert claude.harness == "claude"

    FakeAcp.use(:backgrounded)
    stub = run(dir, "stub")
    assert stub.harness == "stub"
    assert stub.checks == []
    assert PhaseResult.stranded_background(stub) == []
    # the neutral value hides only the wording-dependent gate: the calls are still folded
    assert [_ | _] = PhaseResult.backgrounded_commands(stub)
  end

  test "an untrusted-workspace line is observed for claude, ignored for the stub", %{tmp_dir: dir} do
    FakeAcp.use(:untrusted)
    collector = WorkspaceTrust.Collector.start()
    result = dir |> run("claude", collector: collector) |> WorkspaceTrust.settle(collector)
    assert %{workspace: "/work/tree"} = result.untrusted_workspace

    FakeAcp.use(:untrusted)
    collector = WorkspaceTrust.Collector.start()
    result = dir |> run("stub", collector: collector) |> WorkspaceTrust.settle(collector)
    assert result.untrusted_workspace == nil
  end

  test "a bare fold (no request) runs every check, as every session did before 066" do
    assert %PhaseResult{}.checks == [:workspace_trust, :session_exit_stderr, :stranded_background]
  end
end
