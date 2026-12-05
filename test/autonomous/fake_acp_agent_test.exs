defmodule Autonomous.FakeAcpAgentTest do
  # 065 T010: python-level smoke of the fake ACP agent, no harness involved.
  use ExUnit.Case, async: true

  alias Autonomous.FakeAcp

  setup do
    dir = Path.join(System.tmp_dir!(), "fake_acp_agent_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, dir: dir}
  end

  defp start(dir, session, extra_env \\ []) do
    file = Path.join(dir, "scenario.json")
    File.write!(file, Jason.encode!(%{sessions: [session]}))

    port =
      Port.open({:spawn_executable, System.find_executable("python3")}, [
        :binary,
        :exit_status,
        :use_stdio,
        :stderr_to_stdout,
        {:args, ["-I", FakeAcp.agent_path()]},
        {:cd, dir},
        {:env, [{~c"AUTONOMOUS_FAKE_ACP_SCENARIO", String.to_charlist(file)} | extra_env]}
      ])

    {port, file}
  end

  defp send_msg(port, map), do: Port.command(port, Jason.encode!(map) <> "\n")

  # Collect decoded JSON lines (and raw non-JSON text) until `stop.(msgs)` or exit.
  defp collect(port, stop, acc \\ [], buf \\ "") do
    receive do
      {^port, {:data, data}} ->
        {lines, rest} = split_lines(buf <> data)
        acc = acc ++ Enum.map(lines, &decode/1)
        if stop.(acc), do: {acc, :running}, else: collect(port, stop, acc, rest)

      {^port, {:exit_status, status}} ->
        {lines, _} = split_lines(buf <> "\n")
        {acc ++ Enum.map(lines, &decode/1), {:exit, status}}
    after
      10_000 -> flunk("timeout; got #{inspect(acc)}")
    end
  end

  defp split_lines(data) do
    parts = String.split(data, "\n")
    {Enum.drop(parts, -1) |> Enum.reject(&(&1 == "")), List.last(parts)}
  end

  defp decode(line) do
    case Jason.decode(line) do
      {:ok, m} -> m
      _ -> {:raw, line}
    end
  end

  defp handshake(port, prompt \\ "hello") do
    send_msg(port, %{jsonrpc: "2.0", id: 1, method: "initialize", params: %{protocolVersion: 1}})
    {_, _} = collect(port, &Enum.any?(&1, fn m -> is_map(m) and m["id"] == 1 end))
    send_msg(port, %{jsonrpc: "2.0", id: 2, method: "session/new", params: %{cwd: "."}})
    {m, _} = collect(port, &Enum.any?(&1, fn m -> is_map(m) and m["id"] == 2 end))
    sid = Enum.find(m, &(is_map(&1) and &1["id"] == 2))["result"]["sessionId"]

    send_msg(port, %{
      jsonrpc: "2.0",
      id: 3,
      method: "session/set_config_option",
      params: %{sessionId: sid, configId: "model", value: "opus"}
    })

    {_, _} = collect(port, &Enum.any?(&1, fn m -> is_map(m) and m["id"] == 3 end))

    send_msg(port, %{
      jsonrpc: "2.0",
      id: 4,
      method: "session/prompt",
      params: %{sessionId: sid, prompt: [%{type: "text", text: prompt}]}
    })

    sid
  end

  defp prompt_done?(msgs), do: Enum.any?(msgs, &(is_map(&1) and &1["id"] == 4))

  defp received(file), do: file |> Kernel.<>(".received.json") |> File.read!() |> Jason.decode!()

  test "default scenario streams text and stops with end_turn; records model, prompt, env",
       %{dir: dir} do
    {port, file} = start(dir, %{steps: [%{text: "hi"}, %{usage: %{cost: 0.5}}]})
    handshake(port, "do it")
    {msgs, _} = collect(port, &prompt_done?/1)

    updates = for %{"method" => "session/update", "params" => %{"update" => u}} <- msgs, do: u
    assert Enum.any?(updates, &(&1["sessionUpdate"] == "agent_message_chunk"))

    assert %{"sessionUpdate" => "usage_update", "cost" => %{"amount" => 0.5, "currency" => "USD"}} =
             Enum.find(updates, &(&1["sessionUpdate"] == "usage_update"))

    assert Enum.find(msgs, &(is_map(&1) and &1["id"] == 4))["result"] == %{
             "stopReason" => "end_turn"
           }

    [rec] = received(file)
    assert %{"model" => "opus", "prompt" => "do it", "argv" => [], "cwd" => _, "env" => %{}} = rec
    assert rec["permission_answers"] == []
  end

  test "tool call carries the tool name in _meta unless meta is false; request has no _meta",
       %{dir: dir} do
    steps = [
      %{tool_call: %{id: "t1", name: "Bash", kind: "execute", input: %{command: "ls"}}},
      %{permission: %{id: "t2", name: "Write x", kind: "edit"}},
      %{tool_result: %{id: "t1", status: "completed", output: "a.txt"}}
    ]

    {port, file} = start(dir, %{steps: steps})
    handshake(port)

    {msgs, _} =
      collect(
        port,
        &Enum.any?(&1, fn m -> is_map(m) and m["method"] == "session/request_permission" end)
      )

    req = Enum.find(msgs, &(is_map(&1) and &1["method"] == "session/request_permission"))
    refute Map.has_key?(req["params"]["toolCall"], "_meta")
    assert req["params"]["toolCall"]["kind"] == "edit"

    send_msg(port, %{
      jsonrpc: "2.0",
      id: req["id"],
      result: %{outcome: %{outcome: "selected", optionId: "allow"}}
    })

    {rest, _} = collect(port, &prompt_done?/1)
    all = msgs ++ rest
    updates = for %{"method" => "session/update", "params" => %{"update" => u}} <- all, do: u

    call = Enum.find(updates, &(&1["sessionUpdate"] == "tool_call"))
    assert call["rawInput"] == %{}
    assert call["_meta"]["claudeCode"]["toolName"] == "Bash"

    done = Enum.find(updates, &(&1["status"] == "completed"))
    assert done["rawOutput"] == "a.txt"
    assert done["rawInput"] == %{"command" => "ls"}

    assert [%{"id" => "t2", "outcome" => "allow"}] = hd(received(file))["permission_answers"]
  end

  test "meta: false drops the tool name", %{dir: dir} do
    steps = [%{tool_call: %{id: "t1", name: "Bash", kind: "execute", input: %{}}}]
    {port, _} = start(dir, %{steps: steps, meta: false})
    handshake(port)
    {msgs, _} = collect(port, &prompt_done?/1)
    updates = for %{"method" => "session/update", "params" => %{"update" => u}} <- msgs, do: u
    refute Enum.any?(updates, &Map.has_key?(&1, "_meta"))
  end

  test "exit_before_init writes stderr and exits 1", %{dir: dir} do
    {port, _} = start(dir, %{exit_before_init: true, stderr: ["boom line"]})
    {msgs, {:exit, 1}} = collect(port, fn _ -> false end)
    assert {:raw, "boom line"} in msgs
  end

  test "exit_after_steps exits 1 mid-prompt", %{dir: dir} do
    {port, _} = start(dir, %{steps: [%{text: "a"}, %{text: "b"}], exit_after_steps: 1})
    handshake(port)
    {_msgs, {:exit, 1}} = collect(port, fn _ -> false end)
  end

  test "stall blocks until session/cancel, then answers cancelled", %{dir: dir} do
    {port, _} = start(dir, %{steps: [%{text: "a"}], stall: true})
    sid = handshake(port)

    {msgs, :running} =
      collect(port, &Enum.any?(&1, fn m -> is_map(m) and m["method"] == "session/update" end))

    refute prompt_done?(msgs)
    send_msg(port, %{jsonrpc: "2.0", method: "session/cancel", params: %{sessionId: sid}})
    {rest, _} = collect(port, &prompt_done?/1)

    assert Enum.find(rest, &(is_map(&1) and &1["id"] == 4))["result"] == %{
             "stopReason" => "cancelled"
           }
  end

  test "frame_bytes emits one update of that size", %{dir: dir} do
    {port, _} = start(dir, %{steps: [], frame_bytes: 200_000})
    handshake(port)
    {msgs, _} = collect(port, &prompt_done?/1)

    big =
      for %{
            "method" => "session/update",
            "params" => %{"update" => %{"content" => %{"text" => t}}}
          } <- msgs,
          do: byte_size(t)

    assert big == [200_000]
  end

  test "write_file writes relative to the session cwd", %{dir: dir} do
    steps = [%{write_file: %{path: "specs/x/plan.md", content: "# plan"}}]
    {port, _} = start(dir, %{steps: steps})
    handshake(port)
    {_, _} = collect(port, &prompt_done?/1)
    assert File.read!(Path.join(dir, "specs/x/plan.md")) == "# plan"
  end

  test "the n-th launch plays the n-th session; the last repeats", %{dir: dir} do
    file = Path.join(dir, "scenario.json")

    File.write!(
      file,
      Jason.encode!(%{sessions: [%{exit_before_init: true}, %{steps: [%{text: "ok"}]}]})
    )

    for expected <- [{:exit, 1}, :running] do
      port =
        Port.open({:spawn_executable, System.find_executable("python3")}, [
          :binary,
          :exit_status,
          :use_stdio,
          :stderr_to_stdout,
          {:args, ["-I", FakeAcp.agent_path()]},
          {:cd, dir},
          {:env, [{~c"AUTONOMOUS_FAKE_ACP_SCENARIO", String.to_charlist(file)}]}
        ])

      case expected do
        {:exit, 1} ->
          assert {_, {:exit, 1}} = collect(port, fn _ -> false end)

        :running ->
          handshake(port)
          assert {_, _} = collect(port, &prompt_done?/1)
      end
    end

    assert length(received(file)) == 2
  end
end
