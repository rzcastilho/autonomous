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
end
