defmodule Autonomous.SessionDeathTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Autonomous.{FakeAcp, PhaseResult, PhaseSession, SessionRequest, SessionRetry}

  @moduletag :tmp_dir

  setup do
    on_exit(fn ->
      FakeAcp.reset()
      Application.ensure_all_started(:jido_harness)
    end)

    :ok
  end

  defp request(dir) do
    SessionRequest.new!(
      prompt: "/speckit-plan go",
      cwd: dir,
      model: "sonnet",
      env: %{},
      deadline_ms: 60_000,
      phase: :plan
    )
  end

  defp run(dir) do
    t0 = System.monotonic_time(:millisecond)
    result = PhaseSession.run(request(dir), 60_000)
    {result, System.monotonic_time(:millisecond) - t0}
  end

  # Known harness gap (docs/harness-contract.md, tasks.md T031 note): when the agent exits
  # before `initialize`, jido_harness's replay holds only `session_failed` "ACP process
  # failed" — the agent's stderr is in no event or diagnostic. The excerpt is that text.
  test "agent exit before init is :start_failed within 10 s (SC-003, time bound)",
       %{tmp_dir: dir} do
    FakeAcp.use(:died_at_start)

    {{result, elapsed}, log} = with_log(fn -> run(dir) end)

    assert elapsed < 10_000
    assert %PhaseResult{status: :error, error: {:session_died, :start_failed, excerpt}} = result
    assert excerpt =~ "ACP process failed"
    refute PhaseResult.transient?(result)
    refute PhaseResult.deadline_exceeded?(result)
    assert log =~ "start_failed"
  end

  test "the death is retried once, never twice, never under drain" do
    died = %{session_died: %{kind: :start_failed, excerpt: "x"}}
    assert SessionRetry.once(died, %{retried?: false, drain?: false}) == :retry
    assert SessionRetry.once(died, %{retried?: true, drain?: false}) == :accept
    assert SessionRetry.once(died, %{retried?: false, drain?: true}) == :accept
  end

  test "agent exit after the first step is :ended_early", %{tmp_dir: dir} do
    FakeAcp.use(:died_mid)

    {{result, elapsed}, _log} = with_log(fn -> run(dir) end)

    assert elapsed < 15_000
    assert %PhaseResult{error: {:session_died, :ended_early, _excerpt}} = result
  end

  test "an :ended_early excerpt carries the agent's own stderr (SC-003)", %{tmp_dir: dir} do
    FakeAcp.configure(%{
      sessions: [
        %{
          steps: [%{text: "starting"}, %{text: "more"}],
          exit_after_steps: 1,
          stderr: ["fatal: model backend exploded"]
        }
      ]
    })

    {{result, _elapsed}, _log} = with_log(fn -> run(dir) end)

    assert %PhaseResult{error: {:session_died, :ended_early, excerpt}} = result
    assert excerpt =~ "fatal: model backend exploded"
  end

  test "harness application down is :start_failed, no raise", %{tmp_dir: dir} do
    FakeAcp.use(:default)
    :ok = Application.stop(:jido_harness)

    {{result, _elapsed}, _log} = with_log(fn -> run(dir) end)

    assert %PhaseResult{status: :error, error: {:session_died, :start_failed, excerpt}} = result
    assert is_binary(excerpt) and excerpt != ""
  end
end
