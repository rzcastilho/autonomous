defmodule Autonomous.HarnessEventsTest do
  use ExUnit.Case, async: true

  alias Autonomous.Harness.Events

  defp ev(type, payload \\ %{}, extra \\ %{}),
    do: Map.merge(%{type: type, session_id: "s1", payload: payload}, extra)

  defp run(events, st \\ Events.new()) do
    Enum.flat_map_reduce(events, st, &Events.translate/2)
  end

  describe "session start" do
    test "session_ready becomes session_started once, with the session id and model" do
      {out, st} = run([ev(:session_ready, %{"model" => "m"}), ev(:session_ready)])
      assert [%{type: :session_started, session_id: "s1", payload: p}] = out
      assert p == %{"session_id" => "s1", "model" => "m"}
      assert Events.ready?(st)
    end

    test "an acp_session_ready provider event also starts the session, once" do
      {out, _} =
        run([ev(:provider_event, %{"kind" => "acp_session_ready"}), ev(:session_ready)])

      assert [%{type: :session_started}] = out
    end

    test "other provider events and unknown types are dropped" do
      {out, st} =
        run([ev(:provider_event, %{"kind" => "other"}), ev(:input_accepted), ev(:turn_started)])

      assert out == []
      refute Events.ready?(st)
    end
  end

  describe "text" do
    test "output and thinking deltas pass through; the buffer feeds the final result" do
      {out, _} =
        run([
          ev(:output_text_delta, %{"text" => "hel"}),
          ev(:thinking_delta, %{"text" => "hm"}),
          ev(:output_text_delta, %{"text" => "lo"}),
          ev(:turn_completed, %{"stop_reason" => "end_turn"})
        ])

      assert [
               %{type: :output_text_delta, payload: %{"text" => "hel"}},
               %{type: :thinking_delta, payload: %{"text" => "hm"}},
               %{type: :output_text_delta, payload: %{"text" => "lo"}},
               %{type: :session_completed, payload: done}
             ] = out

      assert done == %{"is_error" => false, "result" => "hello", "stop_reason" => "end_turn"}
    end

    test "the final-text buffer keeps only the last 64 KiB" do
      chunk = String.duplicate("a", 40_000)

      {out, _} =
        run(
          [
            ev(:output_text_delta, %{"text" => chunk})
            | List.duplicate(ev(:output_text_delta, %{"text" => chunk}), 2)
          ] ++ [ev(:turn_completed)]
        )

      %{payload: %{"result" => result}} = List.last(out)
      assert byte_size(result) <= 65_536
      assert byte_size(result) > 60_000
    end

    test "the buffer never ends up with half a UTF-8 character" do
      text = String.duplicate("é", 40_000)
      {out, _} = run([ev(:output_text_delta, %{"text" => text}), ev(:turn_completed)])
      %{payload: %{"result" => result}} = List.last(out)
      assert String.valid?(result)
    end
  end

  describe "tools" do
    test "tool_call carries id, name from _meta, input from rawInput, title and kind" do
      {[out], _} =
        run([
          ev(:tool_call, %{
            "toolCallId" => "t1",
            "title" => "Terminal",
            "kind" => "execute",
            "rawInput" => %{"command" => "ls"},
            "_meta" => %{"claudeCode" => %{"toolName" => "Bash"}}
          })
        ])

      assert out.payload == %{
               "call_id" => "t1",
               "name" => "Bash",
               "input" => %{"command" => "ls"},
               "title" => "Terminal",
               "kind" => "execute"
             }
    end

    test "tool name falls back to the kind map, then the title's first word" do
      {out, _} =
        run([
          ev(:tool_call, %{"toolCallId" => "a", "kind" => "execute"}),
          ev(:tool_call, %{"toolCallId" => "b", "kind" => "other", "title" => "Agent run it"}),
          ev(:tool_call, %{"toolCallId" => "c"})
        ])

      assert Enum.map(out, & &1.payload["name"]) == ["Bash", "Agent", "unknown"]
    end

    test "a missing rawInput is an empty map" do
      {[out], _} = run([ev(:tool_call, %{"toolCallId" => "t1"})])
      assert out.payload["input"] == %{}
    end

    test "non-terminal updates are dropped unless they change the input; the terminal one closes the call" do
      {out, _} =
        run([
          ev(:tool_call, %{"toolCallId" => "t1", "kind" => "execute", "rawInput" => %{}}),
          ev(:tool_result, %{"toolCallId" => "t1", "status" => "in_progress"}),
          ev(:tool_result, %{
            "toolCallId" => "t1",
            "status" => "in_progress",
            "rawInput" => %{"command" => "ls"}
          }),
          ev(:tool_result, %{
            "toolCallId" => "t1",
            "status" => "completed",
            "rawOutput" => "a.txt"
          })
        ])

      assert [
               %{type: :tool_call},
               %{
                 type: :tool_input,
                 payload: %{"call_id" => "t1", "input" => %{"command" => "ls"}}
               },
               %{type: :tool_result, payload: p}
             ] = out

      assert p == %{
               "call_id" => "t1",
               "output" => "a.txt",
               "is_error" => false,
               "input" => %{"command" => "ls"}
             }
    end

    # Feature 071, contracts/conversation-recording.md section 1.
    test "a tool_call with an empty rawInput gives no tool_input" do
      {out, _} = run([ev(:tool_call, %{"toolCallId" => "t1", "rawInput" => %{}})])
      assert [%{type: :tool_call, payload: %{"input" => %{}}}] = out
    end

    test "a tool_call with a non-empty rawInput gives no tool_input" do
      {out, _} =
        run([ev(:tool_call, %{"toolCallId" => "t1", "rawInput" => %{"command" => "ls"}})])

      assert [%{type: :tool_call, payload: %{"input" => %{"command" => "ls"}}}] = out
    end

    test "a non-terminal update that changes the merged input gives a tool_input" do
      {out, _} =
        run([
          ev(:tool_call, %{"toolCallId" => "t1", "rawInput" => %{}}),
          ev(:tool_result, %{
            "toolCallId" => "t1",
            "status" => "in_progress",
            "rawInput" => %{"command" => "npx playwright test"}
          })
        ])

      assert [
               %{type: :tool_call},
               %{
                 type: :tool_input,
                 session_id: "s1",
                 payload: %{"call_id" => "t1", "input" => %{"command" => "npx playwright test"}}
               }
             ] = out
    end

    test "a non-terminal update that does not change the merged input gives nothing" do
      upd = %{
        "toolCallId" => "t1",
        "status" => "in_progress",
        "rawInput" => %{"command" => "ls"}
      }

      {out, _} =
        run([
          ev(:tool_call, %{"toolCallId" => "t1", "rawInput" => %{}}),
          ev(:tool_result, upd),
          ev(:tool_result, upd),
          ev(:tool_result, %{"toolCallId" => "t1", "status" => "in_progress", "rawInput" => %{}})
        ])

      assert [%{type: :tool_call}, %{type: :tool_input}] = out
    end

    test "a terminal update that changes the input gives tool_input, then tool_result with it" do
      {out, _} =
        run([
          ev(:tool_call, %{"toolCallId" => "t1", "rawInput" => %{}}),
          ev(:tool_result, %{
            "toolCallId" => "t1",
            "status" => "completed",
            "rawInput" => %{"command" => "ls"},
            "rawOutput" => "a"
          })
        ])

      assert [
               %{type: :tool_call},
               %{type: :tool_input, payload: %{"input" => %{"command" => "ls"}}},
               %{type: :tool_result, payload: %{"input" => %{"command" => "ls"}}}
             ] = out
    end

    test "a terminal update that does not change the input gives the tool_result only" do
      {out, _} =
        run([
          ev(:tool_call, %{"toolCallId" => "t1", "rawInput" => %{"command" => "ls"}}),
          ev(:tool_result, %{
            "toolCallId" => "t1",
            "status" => "completed",
            "rawInput" => %{"command" => "ls"},
            "rawOutput" => "a"
          })
        ])

      assert [%{type: :tool_call}, %{type: :tool_result}] = out
    end

    test "with several updates the merged input grows, the last value of a key wins" do
      {out, _} =
        run([
          ev(:tool_call, %{"toolCallId" => "t1", "rawInput" => %{}}),
          ev(:tool_result, %{
            "toolCallId" => "t1",
            "status" => "in_progress",
            "rawInput" => %{"command" => "a"}
          }),
          ev(:tool_result, %{
            "toolCallId" => "t1",
            "status" => "in_progress",
            "rawInput" => %{"command" => "b", "timeout" => 5}
          }),
          ev(:tool_result, %{"toolCallId" => "t1", "status" => "completed", "rawOutput" => "x"})
        ])

      inputs = for %{type: :tool_input, payload: p} <- out, do: p["input"]
      assert inputs == [%{"command" => "a"}, %{"command" => "b", "timeout" => 5}]

      assert %{type: :tool_result, payload: %{"input" => %{"command" => "b", "timeout" => 5}}} =
               List.last(out)

      refute Enum.any?(inputs, &(&1 == %{}))
    end

    test "a failed result is an error; output falls back to the content text" do
      {[out], _} =
        run([
          ev(:tool_result, %{
            "toolCallId" => "t1",
            "status" => "failed",
            "content" => [%{"content" => %{"text" => "boom"}}]
          })
        ])

      assert out.payload["is_error"] == true
      assert out.payload["output"] == "boom"
    end
  end

  describe "usage" do
    test "cost.amount in USD becomes cost_usd; the raw map is kept; no token keys invented" do
      raw = %{"cost" => %{"amount" => 0.27, "currency" => "USD"}, "size" => 1, "used" => 2}
      {[out], _} = run([ev(:usage, raw)])
      assert out.payload == %{"cost_usd" => 0.27, "raw" => raw}
    end

    test "a non-USD cost is not read as dollars" do
      {[out], _} = run([ev(:usage, %{"cost" => %{"amount" => 5, "currency" => "BRL"}})])
      refute Map.has_key?(out.payload, "cost_usd")
    end

    test "token counts are mapped when the provider sends them" do
      {[out], _} =
        run([
          ev(:usage, %{
            "inputTokens" => 10,
            "output_tokens" => 5,
            "cacheReadInputTokens" => 2,
            "cacheCreationInputTokens" => 1
          })
        ])

      assert %{
               "input_tokens" => 10,
               "output_tokens" => 5,
               "cache_read_input_tokens" => 2,
               "cache_creation_input_tokens" => 1
             } =
               out.payload
    end
  end

  describe "stderr and permissions" do
    test "an acp_log stderr provider event becomes one stderr event per line" do
      {out, _} =
        run([
          ev(:provider_event, %{"kind" => "acp_log", "stream" => "stderr", "data" => "a\nb\n"}),
          ev(:provider_event, %{"kind" => "acp_log", "stream" => "stdout", "data" => "x"})
        ])

      assert [
               %{type: :stderr, payload: %{"line" => "a"}},
               %{type: :stderr, payload: %{"line" => "b"}}
             ] = out
    end

    test "approval_requested becomes a permission event with the decision" do
      tc = fn title, kind -> %{"toolCallId" => "p", "title" => title, "kind" => kind} end

      {out, _} =
        run([
          ev(:approval_requested, %{"tool_call" => tc.("Write hello.txt", "edit")}),
          ev(:approval_requested, %{"tool_call" => tc.("Agent spawn", "other")})
        ])

      assert [
               %{type: :permission, payload: %{"name" => "Edit", "decision" => "approve"}},
               %{type: :permission, payload: %{"name" => "Agent", "decision" => "deny"}}
             ] = out
    end
  end

  describe "terminals" do
    test "turn_failed is a non-fatal session_failed; session_failed is fatal; ready is carried" do
      {out, _} =
        run([
          ev(:session_ready),
          ev(:turn_failed, %{"error" => "overloaded"}),
          ev(:session_failed, %{"error" => "gone", "process" => %{"stderr" => "bye"}})
        ])

      assert [_, %{type: :session_failed, payload: turn}, %{payload: sess}] = out
      assert %{"error" => "overloaded", "ready" => true, "fatal" => false} = turn
      assert turn["subtype"] == "error_during_execution"
      assert %{"error" => "gone", "fatal" => true, "process" => %{"stderr" => "bye"}} = sess
    end

    test "a turn_failed that carries the agent process diagnostics is fatal (the agent died mid-turn)" do
      {[out], _} =
        run([
          ev(:turn_failed, %{"error" => "ACP process failed", "process" => %{"details" => %{}}})
        ])

      assert out.payload["fatal"] == true
    end

    test "a failure before ready says ready: false" do
      {[out], _} = run([ev(:session_failed, %{"error" => "x"})])
      assert out.payload["ready"] == false
    end

    test "interrupted and cancelled become a cancelled session_failed" do
      {out, _} = run([ev(:turn_interrupted), ev(:session_cancelled)])

      assert Enum.all?(
               out,
               &(&1.type == :session_failed and &1.payload["subtype"] == "cancelled")
             )

      assert length(out) == 2
    end
  end

  test "the session id of the first event that has one is adopted" do
    {[out], st} =
      run([ev(:output_text_delta, %{"text" => "x"}, %{session_id: "abc"})], Events.new())

    assert out.session_id == "abc"
    assert st.session_id == "abc"
  end

  test "a malformed event is dropped, never raises" do
    assert {[], _} = Events.translate(:garbage, Events.new())
  end
end
