defmodule Autonomous.RunningCallsTest do
  use ExUnit.Case, async: true

  alias Autonomous.RunningCalls

  defp call(id, name, input), do: %{type: :tool_call, payload: payload(id, name, input)}
  defp payload(id, name, input), do: %{"call_id" => id, "name" => name, "input" => input}
  defp input(id, input), do: %{type: :tool_input, payload: %{"call_id" => id, "input" => input}}
  defp result(id), do: %{type: :tool_result, payload: %{"call_id" => id, "output" => "x"}}

  test "a new value has no running call" do
    assert RunningCalls.last(RunningCalls.new(), 1_000) == nil
  end

  test "a tool_call opens a call, a tool_input replaces its empty input" do
    calls =
      RunningCalls.new()
      |> RunningCalls.put(call("t1", "Bash", %{}), 1_000)

    # Input still empty: the reason names no command rather than an empty one.
    assert RunningCalls.last(calls, 5_000) == nil

    calls = RunningCalls.put(calls, input("t1", %{"command" => "sleep 5"}), 2_000)

    assert RunningCalls.last(calls, 61_000) ==
             %{name: "Bash", command: "sleep 5", running_ms: 60_000}
  end

  test "a tool_result closes the call" do
    calls =
      RunningCalls.new()
      |> RunningCalls.put(call("t1", "Bash", %{"command" => "ls"}), 0)
      |> RunningCalls.put(result("t1"), 10)

    assert RunningCalls.last(calls, 100) == nil
  end

  test "last/2 is the most recently opened call still open" do
    calls =
      RunningCalls.new()
      |> RunningCalls.put(call("a", "Bash", %{"command" => "first"}), 100)
      |> RunningCalls.put(call("b", "Bash", %{"command" => "second"}), 200)

    assert %{command: "second", running_ms: 300} = RunningCalls.last(calls, 500)

    calls = RunningCalls.put(calls, result("b"), 400)
    assert %{command: "first", running_ms: 400} = RunningCalls.last(calls, 500)
  end

  test "calls opened in the same millisecond keep their opening order" do
    calls =
      RunningCalls.new()
      |> RunningCalls.put(call("a", "Bash", %{"command" => "one"}), 100)
      |> RunningCalls.put(call("b", "Bash", %{"command" => "two"}), 100)

    assert %{command: "two"} = RunningCalls.last(calls, 200)
  end

  test "a tool_input or tool_result for a call that is not open is ignored" do
    calls =
      RunningCalls.new()
      |> RunningCalls.put(input("ghost", %{"command" => "x"}), 1)
      |> RunningCalls.put(result("ghost"), 2)

    assert calls == RunningCalls.new()
  end

  test "a tool other than Bash is summarized as Tool(summary)" do
    calls =
      RunningCalls.put(
        RunningCalls.new(),
        call("t1", "Read", %{"file_path" => "/tmp/a.txt"}),
        0
      )

    assert %{name: "Read", command: "Read(/tmp/a.txt)"} = RunningCalls.last(calls, 10)
  end

  test "running_ms never goes negative" do
    calls = RunningCalls.put(RunningCalls.new(), call("a", "Bash", %{"command" => "x"}), 500)
    assert %{running_ms: 0} = RunningCalls.last(calls, 100)
  end

  test "other events are ignored" do
    calls = RunningCalls.put(RunningCalls.new(), %{type: :usage, payload: %{}}, 1)
    assert calls == RunningCalls.new()
  end
end
