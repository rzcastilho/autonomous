defmodule Autonomous.PhaseSessionTest do
  # Not async: the stall test counts agent OS processes.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Autonomous.{FakeAcp, PhaseResult, PhaseSession, SessionRequest}

  @moduletag :tmp_dir

  setup do
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  defp completed_events do
    [
      %{type: :session_started, payload: %{}, session_id: "sess-1"},
      %{type: :output_text_delta, payload: %{"text" => "hello"}, session_id: "sess-1"},
      %{
        type: :session_completed,
        payload: %{"result" => "hello", "num_turns" => 1, "is_error" => false},
        session_id: "sess-1"
      }
    ]
  end

  defp request(dir, deadline_ms) do
    SessionRequest.new!(
      prompt: "/speckit-plan go",
      cwd: dir,
      model: "sonnet",
      env: %{},
      deadline_ms: deadline_ms,
      phase: :plan
    )
  end

  # Agent processes whose environment names this scenario file.
  defp agent_pids(scenario_file) do
    {out, _} = System.cmd("pgrep", ["-f", "fake_acp_agent.py"], stderr_to_stdout: true)

    for line <- String.split(out, "\n", trim: true),
        pid = String.trim(line),
        match?({:ok, _}, File.read("/proc/#{pid}/environ")),
        {:ok, env} = File.read("/proc/#{pid}/environ"),
        String.contains?(env, scenario_file),
        do: pid
  end

  defp await_gone(file, deadline) do
    cond do
      agent_pids(file) == [] -> :gone
      System.monotonic_time(:millisecond) > deadline -> {:alive, agent_pids(file)}
      true -> Process.sleep(100) && await_gone(file, deadline)
    end
  end

  test "a stream that ends in time folds exactly as PhaseResult.reduce/1" do
    assert PhaseSession.reduce(completed_events(), 5_000) ==
             PhaseResult.reduce(completed_events())
  end

  test "call_timeout/1 exceeds the deadline by more than the harness kill escalation" do
    assert PhaseSession.call_timeout(1_000) > 1_000
    assert PhaseSession.call_timeout(:timer.minutes(90)) > :timer.minutes(90)
    # SIGINT + SIGTERM graces (3 s each, config :process_manager) must fit in the grace.
    assert PhaseSession.call_grace_ms() >= 6_000 + 10_000
  end

  test "a stalled session is cut at the deadline and no agent process outlives it (SC-002)",
       %{tmp_dir: dir} do
    file = FakeAcp.configure(FakeAcp.scenario(:stall))

    result =
      capture_log(fn ->
        send(self(), {:result, PhaseSession.run(request(dir, 1_500), 1_500)})
      end)

    assert result =~ "exceeded"
    assert_received {:result, %PhaseResult{} = result}

    assert PhaseResult.deadline_exceeded?(result)
    assert {:deadline_exceeded, 1_500} = result.error
    assert PhaseResult.exhausted?(result)
    refute PhaseResult.transient?(result)

    assert :gone = await_gone(file, System.monotonic_time(:millisecond) + 15_000)
  end

  test "a session that completes leaves no agent process", %{tmp_dir: dir} do
    file = FakeAcp.configure(FakeAcp.scenario(:default))

    result = PhaseSession.run(request(dir, 20_000), 20_000)

    assert result.status == :ok
    assert :gone = await_gone(file, System.monotonic_time(:millisecond) + 15_000)
  end

  test "the deadline fires even when the stream never yields" do
    stream = Stream.repeatedly(fn -> Process.sleep(20) end) |> Stream.reject(fn _ -> true end)

    result = PhaseSession.reduce(stream, 150)

    assert PhaseResult.deadline_exceeded?(result)
    assert result.session_id == nil
  end

  test "a normal session leaves the SessionSup supervisor untouched" do
    sup = Process.whereis(Autonomous.SessionSup)
    PhaseSession.reduce(completed_events(), 5_000)
    assert Process.whereis(Autonomous.SessionSup) == sup
    assert Process.alive?(sup)
  end
end
