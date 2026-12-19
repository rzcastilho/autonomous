defmodule Autonomous.Web.ConversationGolden071Test do
  @moduledoc """
  Feature 071, FR-005 / SC-005: a format-3 conversation written before 071 (no `tool_input`,
  no `end.running`) renders as it did. The expected term was generated from the unmodified
  code (`071_pre_format3.expected.exs`) and is never regenerated.
  """
  use ExUnit.Case, async: true

  alias Autonomous.ConversationFile
  alias Autonomous.Web.{ConversationRows, SessionStatus}

  @fixture "test/fixtures/conversations/071_pre_format3.jsonl"
  @expected "test/fixtures/conversations/071_pre_format3.expected.exs"

  defp entries do
    {:ok, entries, :eof} = ConversationFile.page(@fixture, 0, 1_000)
    entries
  end

  defp expected, do: @expected |> Code.eval_file() |> elem(0)

  test "rows are unchanged" do
    {blocks, _ctx} = ConversationRows.rows(entries())
    assert blocks == expected().blocks
  end

  test "rows streamed one entry at a time are unchanged" do
    {streamed, _ctx} =
      Enum.reduce(entries(), {[], ConversationRows.new()}, fn e, {acc, ctx} ->
        {rows, ctx} = ConversationRows.rows([e], ctx)
        {acc ++ rows ++ ctx.stale, ctx}
      end)

    assert streamed == expected().streamed
  end

  test "frames=all rows are unchanged" do
    {blocks, _ctx} = ConversationRows.rows(entries(), ConversationRows.new(all_frames: true))
    assert blocks == expected().all_frames
  end

  test "the status line is unchanged" do
    status = SessionStatus.apply_all(SessionStatus.new(), entries())

    assert %{
             activity: SessionStatus.activity_text(status),
             tokens: SessionStatus.tokens_text(status),
             status_name: SessionStatus.status_name(status, false),
             outcome: status.outcome,
             tool_calls: status.tool_calls,
             last_seq: status.last_seq,
             ended_at: status.ended_at,
             announce: status.announce
           } == expected().status
  end

  test "the unfinished call keeps its pre-071 flag (no running at end)" do
    {blocks, _ctx} = ConversationRows.rows(entries())
    call = Enum.find(blocks, &(&1.tool_use_id == "c2"))
    assert call.unfinished?
    refute Map.has_key?(call, :running_at_end?)
  end

  test "the writer still writes format 3, and format 4 is still refused" do
    assert {:ok, %{"version" => 3}} = ConversationFile.header_of(@fixture)

    tmp = Path.join(System.tmp_dir!(), "golden-071-#{System.unique_integer([:positive])}.jsonl")
    on_exit(fn -> File.rm(tmp) end)
    File.write!(tmp, Jason.encode!(%{"format" => "speckit.conversation", "version" => 4}) <> "\n")
    assert {:error, {:unsupported_version, 4}} = ConversationFile.header_of(tmp)
  end
end
