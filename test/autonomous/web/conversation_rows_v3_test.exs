defmodule Autonomous.Web.ConversationRowsV3Test do
  use ExUnit.Case, async: true

  alias Autonomous.ConversationEntry
  alias Autonomous.Web.ConversationRows

  defp entry(seq, kind, body), do: %ConversationEntry{seq: seq, at: "t", kind: kind, body: body}

  defp rows(entries) do
    {blocks, _ctx} = ConversationRows.rows(entries)
    blocks
  end

  test "a result is paired inside its call's block by call_id" do
    blocks =
      rows([
        entry(0, :tool_call, %{
          "call_id" => "c1",
          "name" => "Bash",
          "input" => %{"command" => "ls"}
        }),
        entry(1, :tool_result, %{"call_id" => "c1", "output" => "a\nb", "is_error" => false})
      ])

    assert [
             %{
               tool_use_id: "c1",
               tool_name: "Bash",
               summary: "Bash(ls)",
               result: %{preview: "a\nb", error?: false}
             }
           ] =
             blocks
  end

  test "an error result is marked" do
    blocks =
      rows([
        entry(0, :tool_call, %{"call_id" => "c1", "name" => "Bash", "input" => %{}}),
        entry(1, :tool_result, %{
          "call_id" => "c1",
          "output" => "boom",
          "is_error" => true,
          "error" => "boom"
        })
      ])

    assert [%{flag: :is_error, result: %{error?: true}}] = blocks
  end

  test "a denied permission is a marker row naming the tool; an approved one is hidden" do
    denied =
      entry(0, :permission, %{"call_id" => "c", "name" => "WebSearch", "decision" => "deny"})

    approved =
      entry(1, :permission, %{"call_id" => "d", "name" => "Bash", "decision" => "approve"})

    assert [%{class: :marker, summary: "permission denied · WebSearch"}] =
             rows([denied, approved])
  end

  test "text renders as prose and start folds its prompt" do
    blocks =
      rows([
        entry(0, :start, %{
          "run_id" => "r1",
          "feature_id" => "001",
          "phase" => "plan",
          "model" => "opus",
          "prompt" => "do it"
        }),
        entry(1, :text, %{"text" => "hello"})
      ])

    assert [
             %{class: :divider, body: start_body, summary: "session opened · opus"},
             %{class: :prose, body: "hello"}
           ] = blocks

    assert start_body =~ "do it"
  end

  test "an end entry with no result for an open call tags it unfinished" do
    blocks =
      rows([
        entry(0, :tool_call, %{"call_id" => "c1", "name" => "Bash", "input" => %{}}),
        entry(1, :end, %{"outcome" => "deadline_exceeded", "status" => "deadline"})
      ])

    assert Enum.any?(blocks, &(&1.tool_use_id == "c1" and &1.unfinished?))
  end

  test "format 1/2 entries (tool_use_id, assistant_text) still render" do
    blocks =
      rows([
        entry(0, :tool_call, %{
          "tool_use_id" => "t1",
          "name" => "Read",
          "input" => %{"file_path" => "/a"}
        }),
        entry(1, :tool_result, %{"tool_use_id" => "t1", "output" => "x", "is_error" => false}),
        entry(2, :assistant_text, %{"text" => "old"})
      ])

    assert [%{result: %{preview: "x"}}, %{class: :prose}] = blocks
  end

  describe "tool_input (feature 071)" do
    defp call_entry(seq, id, input \\ %{}),
      do: entry(seq, :tool_call, %{"call_id" => id, "name" => "Bash", "input" => input})

    defp input_entry(seq, id, input),
      do: entry(seq, :tool_input, %{"call_id" => id, "input" => input})

    test "updates the owning call block's body and Tool(summary), keeping its key" do
      blocks =
        rows([call_entry(0, "c1"), input_entry(1, "c1", %{"command" => "npx playwright test"})])

      assert [%{key: "entry-0", summary: "Bash(npx playwright test)", body: body}] = blocks
      assert body =~ "npx playwright test"
    end

    test "streamed one by one, the call block is re-emitted under its key" do
      {first, ctx} = ConversationRows.rows([call_entry(0, "c1")])
      assert [%{summary: "Bash"}] = first

      {again, _ctx} =
        ConversationRows.rows([input_entry(1, "c1", %{"command" => "make"})], ctx)

      assert [%{key: "entry-0", summary: "Bash(make)"}] = again
    end

    test "live entries and the decoded file give the same blocks" do
      entries = [
        call_entry(0, "c1"),
        input_entry(1, "c1", %{"command" => "make"}),
        entry(2, :tool_result, %{"call_id" => "c1", "output" => "ok", "is_error" => false})
      ]

      decoded =
        for e <- entries do
          e
          |> ConversationEntry.encode()
          |> Jason.encode!()
          |> Jason.decode!()
          |> ConversationEntry.decode()
        end

      assert rows(entries) == rows(decoded)
      assert [%{summary: "Bash(make)", result: %{preview: "ok"}}] = rows(entries)
    end

    test "a tool_input for a call not in view is ignored" do
      assert rows([input_entry(5, "gone", %{"command" => "ls"})]) == []
    end

    test "with frames=all the entry also shows as a raw frame" do
      {blocks, _} =
        ConversationRows.rows(
          [call_entry(0, "c1"), input_entry(1, "c1", %{"command" => "ls"})],
          ConversationRows.new(all_frames: true)
        )

      assert Enum.map(blocks, & &1.key) == ["entry-0", "entry-1"]
    end

    test "a call listed in end.running is flagged running at end" do
      end_entry =
        entry(3, :end, %{
          "outcome" => "deadline_exceeded",
          "status" => "deadline",
          "running" => [
            %{
              "call_id" => "c1",
              "name" => "Bash",
              "input" => %{"command" => "make"},
              "started_at" => "t"
            }
          ]
        })

      blocks =
        rows([call_entry(0, "c1"), input_entry(1, "c1", %{"command" => "make"}), end_entry])

      assert %{unfinished?: true, running_at_end?: true} = Enum.find(blocks, &(&1.class == :call))
    end

    test "an unfinished call not listed in running keeps the pre-071 flag" do
      blocks = rows([call_entry(0, "c1"), entry(1, :end, %{"outcome" => "deadline_exceeded"})])
      call = Enum.find(blocks, &(&1.class == :call))
      assert call.unfinished?
      refute Map.has_key?(call, :running_at_end?)
    end

    test "a running call whose tool_call is out of view gets one marker row" do
      end_entry =
        entry(9, :end, %{
          "outcome" => "deadline_exceeded",
          "status" => "deadline",
          "running" => [
            %{
              "call_id" => "old",
              "name" => "Bash",
              "input" => %{"command" => "make test"},
              "started_at" => "t"
            }
          ]
        })

      assert [%{class: :marker, summary: "running at end · Bash(make test)"}, %{class: :end}] =
               rows([end_entry])
    end
  end
end
