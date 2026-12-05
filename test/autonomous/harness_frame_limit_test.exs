defmodule Autonomous.HarnessFrameLimitTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Autonomous.{
    Attachments.Limits,
    Config,
    FakeAcp,
    PhaseResult,
    PhaseSession,
    SessionRequest
  }

  @moduletag :tmp_dir

  setup do
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  defp run(dir) do
    request =
      SessionRequest.new!(
        prompt: "/speckit-plan go",
        cwd: dir,
        model: "sonnet",
        env: %{},
        deadline_ms: 60_000,
        phase: :plan
      )

    {result, _log} = with_log(fn -> PhaseSession.run(request, 60_000) end)
    result
  end

  test "the configured frame limit is 16 MiB" do
    assert Config.acp_frame_bytes() == 16_777_216
  end

  test "a frame over the limit ends the session with a failure", %{tmp_dir: dir} do
    FakeAcp.configure(%{
      sessions: [
        %{steps: [], stop_reason: "end_turn", frame_bytes: Config.acp_frame_bytes() + 1024}
      ]
    })

    result = run(dir)

    assert %PhaseResult{status: :error} = result
    refute PhaseResult.deadline_exceeded?(result)
    assert result.error != nil
    # the harness names the limit that was hit
    assert result.failure["process"] == "frame_too_large"
  end

  test "a frame at the largest allowed attachment size fits", %{tmp_dir: dir} do
    # two base64 copies of the largest file the limit allows (read result + echo) plus the
    # 512 KiB framing headroom the limit is derived with
    size = trunc(Limits.max_file_bytes(Config.acp_frame_bytes()) * 4 / 3 * 2) + 512 * 1024 - 1024
    assert size <= Config.acp_frame_bytes()

    FakeAcp.configure(%{
      sessions: [%{steps: [], stop_reason: "end_turn", frame_bytes: size}]
    })

    result = run(dir)

    assert %PhaseResult{status: :ok} = result
  end
end
