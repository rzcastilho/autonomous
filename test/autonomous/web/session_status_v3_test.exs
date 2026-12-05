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
end
