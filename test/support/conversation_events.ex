defmodule Autonomous.ConversationEvents do
  @moduledoc """
  Normalized harness events (feature 065) for recorder and console tests: the shape
  `Autonomous.Harness.Events.translate/2` emits and `ConversationRecorder` receives as
  `{:event, event}`.
  """

  defp ev(type, payload), do: %{type: type, session_id: nil, payload: payload}

  def text(text), do: ev(:output_text_delta, %{"text" => text})
  def thinking(text), do: ev(:thinking_delta, %{"text" => text})

  def tool_call(id, name \\ "Bash", input \\ %{"command" => "ls"}),
    do:
      ev(:tool_call, %{
        "call_id" => id,
        "name" => name,
        "input" => input,
        "title" => name,
        "kind" => "execute"
      })

  @doc "A feature-071 `:tool_input` event: the merged input of call `id` so far."
  def tool_input(id, input),
    do: ev(:tool_input, %{"call_id" => id, "input" => input})

  def tool_result(id, output, is_error \\ false),
    do: ev(:tool_result, %{"call_id" => id, "output" => output, "is_error" => is_error})

  def stderr(line), do: ev(:stderr, %{"line" => line})

  def usage(fields \\ %{"input_tokens" => 10, "output_tokens" => 5}), do: ev(:usage, fields)

  def permission(id, name, decision),
    do: ev(:permission, %{"call_id" => id, "name" => name, "decision" => decision})

  @doc "Send `events` to a recorder, then drain its mailbox with a synchronous call."
  def feed(pid, events) do
    for e <- List.wrap(events), do: send(pid, {:event, e})
    _ = :sys.get_state(pid)
    :ok
  end
end
