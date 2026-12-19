defmodule Autonomous.ConversationEntryV3Test do
  use ExUnit.Case, async: true

  alias Autonomous.{ConversationEntry, CredentialMask}

  defp ev(type, payload), do: %{type: type, session_id: "s", payload: payload}

  test "tool_call carries call id, name, input, title and kind" do
    assert [%{kind: :tool_call, body: body}] =
             ConversationEntry.from_event(
               ev(:tool_call, %{
                 "call_id" => "c1",
                 "name" => "Bash",
                 "input" => %{"command" => "ls"},
                 "title" => "ls",
                 "kind" => "execute"
               })
             )

    assert %{"call_id" => "c1", "name" => "Bash", "input" => %{"command" => "ls"}} = body
  end

  test "tool_result: ok has no error key, failed carries the error text" do
    assert [%{body: ok}] =
             ConversationEntry.from_event(
               ev(:tool_result, %{"call_id" => "c1", "output" => "fine", "is_error" => false})
             )

    assert ok == %{"call_id" => "c1", "output" => "fine", "is_error" => false}

    assert [%{body: bad}] =
             ConversationEntry.from_event(
               ev(:tool_result, %{"call_id" => "c1", "output" => "boom", "is_error" => true})
             )

    assert %{"is_error" => true, "error" => "boom"} = bad
  end

  test "base64 blocks in a tool result become a placeholder" do
    data = Base.encode64(String.duplicate("x", 3_000))

    output = [
      %{
        "type" => "image",
        "source" => %{"type" => "base64", "media_type" => "image/png", "data" => data}
      }
    ]

    assert [%{body: %{"output" => [block]}}] =
             ConversationEntry.from_event(
               ev(:tool_result, %{"call_id" => "c", "output" => output, "is_error" => false})
             )

    assert block["type"] == "text"
    assert block["text"] =~ "image/png"
    assert block["text"] =~ "binary content not recorded"
    refute inspect(block) =~ data
  end

  test "permission and usage keep only their known fields" do
    assert [
             %{
               kind: :permission,
               body: %{"call_id" => "c", "name" => "Bash", "decision" => "deny"}
             }
           ] =
             ConversationEntry.from_event(
               ev(:permission, %{
                 "call_id" => "c",
                 "name" => "Bash",
                 "decision" => "deny",
                 "x" => 1
               })
             )

    assert [%{kind: :usage, body: body}] =
             ConversationEntry.from_event(
               ev(:usage, %{"input_tokens" => 3, "cost_usd" => 0.5, "raw" => %{"a" => 1}})
             )

    assert body == %{"input_tokens" => 3, "cost_usd" => 0.5}
  end

  test "lifecycle events produce no entry; an unknown event is kept as :other" do
    for t <- [:session_started, :session_completed, :session_failed, :stderr],
        do: assert(ConversationEntry.from_event(ev(t, %{})) == [])

    assert [%{kind: :other, body: %{"type" => "mystery", "payload" => %{"a" => 1}}}] =
             ConversationEntry.from_event(ev(:mystery, %{"a" => 1}))
  end

  describe "tool_input (feature 071)" do
    test "is one entry with the call id and the merged input" do
      assert [%{kind: :tool_input, body: body}] =
               ConversationEntry.from_event(
                 ev(:tool_input, %{
                   "call_id" => "c1",
                   "input" => %{"command" => "npx playwright test", "timeout" => 600_000}
                 })
               )

      assert body == %{
               "call_id" => "c1",
               "input" => %{"command" => "npx playwright test", "timeout" => 600_000}
             }
    end

    test "a base64 source block in the input becomes the text placeholder" do
      data = Base.encode64(String.duplicate("x", 3_000))

      input = %{
        "content" => [
          %{
            "type" => "image",
            "source" => %{"type" => "base64", "media_type" => "image/png", "data" => data}
          }
        ]
      }

      assert [%{body: %{"input" => %{"content" => [block]}}}] =
               ConversationEntry.from_event(
                 ev(:tool_input, %{"call_id" => "c", "input" => input})
               )

      assert block["type"] == "text"
      assert block["text"] =~ "image/png"
      assert block["text"] =~ "binary content not recorded"
      refute inspect(block) =~ data
    end

    test "the kind is known and round-trips through encode/decode" do
      assert :tool_input in ConversationEntry.kinds()

      entry = %{
        ConversationEntry.new(:tool_input, %{"call_id" => "c", "input" => %{}})
        | seq: 3,
          at: "t"
      }

      assert entry
             |> ConversationEntry.encode()
             |> Jason.encode!()
             |> Jason.decode!()
             |> ConversationEntry.decode() == entry
    end

    test "tool_call and tool_result entries are unchanged" do
      assert [%{kind: :tool_call, body: call}] =
               ConversationEntry.from_event(
                 ev(:tool_call, %{"call_id" => "c1", "name" => "Bash", "input" => %{}})
               )

      assert call == %{
               "call_id" => "c1",
               "name" => "Bash",
               "input" => %{},
               "title" => nil,
               "kind" => nil
             }

      assert [%{kind: :tool_result, body: res}] =
               ConversationEntry.from_event(
                 ev(:tool_result, %{
                   "call_id" => "c1",
                   "output" => "o",
                   "is_error" => false,
                   "input" => %{"command" => "ls"}
                 })
               )

      assert res == %{"call_id" => "c1", "output" => "o", "is_error" => false}
    end
  end

  test "every v3 kind round-trips through encode/decode" do
    for kind <- ~w(start text thinking tool_call tool_result permission usage stderr end other)a do
      entry = %{ConversationEntry.new(kind, %{"k" => "v"}) | seq: 1, at: "t"}

      assert entry
             |> ConversationEntry.encode()
             |> Jason.encode!()
             |> Jason.decode!()
             |> ConversationEntry.decode() == entry
    end
  end

  test "credentials in a tool result and a stderr line are masked" do
    pairs = [{"GH_TOKEN", "ghp_supersecret1234"}]

    [result] =
      ConversationEntry.from_event(
        ev(:tool_result, %{
          "call_id" => "c",
          "output" => "tok ghp_supersecret1234",
          "is_error" => false
        })
      )

    stderr = ConversationEntry.stderr("leak ghp_supersecret1234")

    for e <- [result, stderr] do
      masked = CredentialMask.mask(e.body, pairs)
      refute inspect(masked) =~ "ghp_supersecret1234"
    end
  end
end
