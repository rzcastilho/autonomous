defmodule Autonomous.Web.SessionStatusV3Test do
  use ExUnit.Case, async: true

  alias Autonomous.ConversationEntry
  alias Autonomous.Web.SessionStatus

  defp entries(list) do
    list
    |> Enum.with_index()
    |> Enum.map(fn {{kind, body}, seq} ->
      %ConversationEntry{seq: seq, at: "2026-01-01T00:00:0#{seq}Z", kind: kind, body: body}
    end)
  end

  defp fold(list), do: SessionStatus.apply_all(SessionStatus.new(), entries(list))

  test "model comes from start" do
    assert %{model_alias: "opus"} = fold([{:start, %{"model" => "opus", "prompt" => "p"}}])
  end

  test "tokens and cost add up over usage entries" do
    s =
      fold([
        {:start, %{"model" => "opus"}},
        {:usage, %{"input_tokens" => 100, "output_tokens" => 10, "cost_usd" => 0.25}},
        {:usage, %{"input_tokens" => 50, "output_tokens" => 5, "cost_usd" => 0.5}}
      ])

    assert s.input_tokens == 150
    assert s.output_tokens == 15
    assert s.cost_usd == 0.75
    assert SessionStatus.tokens_text(s) == "in 150 · out 15"
  end

  test "no usage means unknown, never zero" do
    s = fold([{:start, %{}}, {:text, %{"text" => "x"}}])
    assert s.input_tokens == nil and s.cost_usd == nil
  end

  test "activity follows the last tool_call and text" do
    s = fold([{:start, %{}}, {:tool_call, %{"call_id" => "c", "name" => "Bash", "input" => %{}}}])
    assert SessionStatus.activity_text(s) == "running Bash"

    s =
      fold([
        {:tool_call, %{"call_id" => "c", "name" => "Bash", "input" => %{}}},
        {:tool_result, %{"call_id" => "c", "output" => "", "is_error" => false}}
      ])

    assert s.open_calls == %{}

    s = fold([{:start, %{}}, {:text, %{"text" => "hi"}}])
    assert SessionStatus.activity_text(s) == "responding"
  end

  test "outcome comes from end and freezes the status" do
    s =
      fold([
        {:start, %{}},
        {:end, %{"outcome" => "completed", "status" => "completed"}},
        {:text, %{"text" => "late"}}
      ])

    assert {_text, "done"} = s.outcome
    assert s.ended_at == "2026-01-01T00:00:01Z"
  end

  test "a tool_input (feature 071) changes nothing but last_seq" do
    before =
      fold([{:start, %{}}, {:tool_call, %{"call_id" => "c1", "name" => "Bash", "input" => %{}}}])

    after_input =
      fold([
        {:start, %{}},
        {:tool_call, %{"call_id" => "c1", "name" => "Bash", "input" => %{}}},
        {:tool_input, %{"call_id" => "c1", "input" => %{"command" => "ls"}}}
      ])

    assert after_input.last_seq == before.last_seq + 1
    assert %{after_input | last_seq: before.last_seq} == before
  end

  describe "deadline end with a running call (feature 071)" do
    defp end_entry(seq, at, body),
      do: %ConversationEntry{seq: seq, at: at, kind: :end, body: body}

    defp running(name, input, started_at),
      do: %{
        "call_id" => "c-#{started_at}",
        "name" => name,
        "input" => input,
        "started_at" => started_at
      }

    defp cut(running) do
      end_entry(9, "2026-12-19T15:42:00.000Z", %{
        "outcome" => "deadline_exceeded",
        "status" => "deadline",
        "running" => running
      })
    end

    defp status_of(entry), do: SessionStatus.apply_all(SessionStatus.new(), [entry])

    test "names the command and how long it ran, from the file alone" do
      s =
        status_of(
          cut([
            running("Bash", %{"command" => "npx playwright test"}, "2026-12-19T15:02:00.000Z")
          ])
        )

      assert {"deadline exceeded · last command still running for 40 min: npx playwright test",
              "failed"} = s.outcome
    end

    test "the most recently started running call wins" do
      s =
        status_of(
          cut([
            running("Bash", %{"command" => "old"}, "2026-12-19T15:00:00.000Z"),
            running("Bash", %{"command" => "newer"}, "2026-12-19T15:30:00.000Z")
          ])
        )

      assert {"deadline exceeded · last command still running for 12 min: newer", "failed"} =
               s.outcome
    end

    test "a tool other than Bash reads as Tool(summary)" do
      s =
        status_of(cut([running("Read", %{"file_path" => "/tmp/x"}, "2026-12-19T15:41:30.000Z")]))

      assert {"deadline exceeded · last command still running for <1 min: Read(/tmp/x)", _} =
               s.outcome
    end

    test "an empty input gives no command clause" do
      s = status_of(cut([running("Bash", %{}, "2026-12-19T15:12:00.000Z")]))

      assert {"deadline exceeded · last command still running for 30 min", "failed"} = s.outcome
    end

    test "a long or multi-line command is shortened to its first line" do
      s =
        status_of(
          cut([running("Bash", %{"command" => "cd app\nmake all"}, "2026-12-19T15:40:00.000Z")])
        )

      assert {"deadline exceeded · last command still running for 2 min: cd app…", _} = s.outcome
    end

    test "a deadline end with no running list renders exactly as before 071" do
      s =
        status_of(
          end_entry(9, "2026-12-19T15:42:00.000Z", %{
            "outcome" => "deadline_exceeded",
            "status" => "deadline"
          })
        )

      assert {"deadline exceeded", "failed"} = s.outcome
    end

    test "a running list on a non-deadline end does not change its text" do
      s =
        status_of(
          end_entry(9, "2026-12-19T15:42:00.000Z", %{
            "outcome" => "completed",
            "status" => "completed",
            "running" => [running("Bash", %{"command" => "x"}, "2026-12-19T15:02:00.000Z")]
          })
        )

      assert {_text, "done"} = s.outcome
      refute elem(s.outcome, 0) =~ "still running"
    end
  end
end
