defmodule Autonomous.SessionOwnerTest do
  # Not async: counts agent OS processes and reads the shared SessionSup children.
  use ExUnit.Case, async: false

  alias Autonomous.{FakeAcp, PhaseResult, PhaseSession, SessionRequest}

  @moduletag :tmp_dir

  setup do
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  defp request(dir) do
    SessionRequest.new!(
      prompt: "/speckit-plan go",
      cwd: dir,
      model: "sonnet",
      env: %{},
      deadline_ms: 120_000,
      phase: :plan
    )
  end

  defp agent_pids(scenario_file) do
    {out, _} = System.cmd("pgrep", ["-f", "fake_acp_agent.py"], stderr_to_stdout: true)

    for line <- String.split(out, "\n", trim: true),
        pid = String.trim(line),
        {:ok, env} <- [File.read("/proc/#{pid}/environ")],
        String.contains?(env, scenario_file),
        do: pid
  end

  defp await(fun, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await(fun, deadline)
  end

  defp do_await(fun, deadline) do
    cond do
      fun.() -> :ok
      System.monotonic_time(:millisecond) > deadline -> :timeout
      true -> Process.sleep(100) && do_await(fun, deadline)
    end
  end

  defp start_stalled(dir) do
    file = FakeAcp.configure(FakeAcp.scenario(:stall))
    test_pid = self()

    caller =
      spawn(fn ->
        send(test_pid, {:done, PhaseSession.run(request(dir), 120_000)})
      end)

    assert :ok = await(fn -> agent_pids(file) != [] end, 10_000)
    {file, caller}
  end

  test "killing the fold task closes the session: no agent process is left", %{tmp_dir: dir} do
    {file, _caller} = start_stalled(dir)

    [task_pid] = Task.Supervisor.children(Autonomous.SessionSup)
    Process.exit(task_pid, :kill)

    assert :ok = await(fn -> agent_pids(file) == [] end, 15_000)

    # the caller still gets a result, classified as a session death
    assert_receive {:done, %PhaseResult{error: {:session_died, _kind, _excerpt}}}, 5_000
  end

  test "the caller dying first also leaves no agent process", %{tmp_dir: dir} do
    {file, caller} = start_stalled(dir)

    Process.exit(caller, :kill)

    assert :ok = await(fn -> agent_pids(file) == [] end, 15_000)
  end
end
