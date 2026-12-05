defmodule Autonomous.ConversationFileV3Test do
  use ExUnit.Case, async: true

  alias Autonomous.{ConversationEntry, ConversationFile, ConversationIdentity}

  @moduletag :tmp_dir

  defp identity(root) do
    %ConversationIdentity{
      repo_id: "o:repo",
      run_id: "r000001",
      feature_id: "001",
      phase: :clarify,
      ordinal: 1,
      kind: :phase,
      transcript_root: root
    }
  end

  test "the writer stamps version 3", %{tmp_dir: root} do
    {:ok, h, _} = ConversationFile.open(identity(root), "c-1", "2026-01-01T00:00:00Z")
    ConversationFile.close(h)
    assert {:ok, %{"version" => 3}} = ConversationFile.header_of(h.path)
  end

  test "versions 1 to 3 are read, 4 is refused naming it", %{tmp_dir: root} do
    for v <- 1..3 do
      path = Path.join(root, "v#{v}.jsonl")

      File.write!(
        path,
        Jason.encode!(%{"format" => "speckit.conversation", "version" => v}) <> "\n"
      )

      assert {:ok, %{"version" => ^v}} = ConversationFile.header_of(path)
    end

    path = Path.join(root, "v4.jsonl")

    File.write!(
      path,
      Jason.encode!(%{"format" => "speckit.conversation", "version" => 4}) <> "\n"
    )

    assert {:error, {:unsupported_version, 4}} = ConversationFile.header_of(path)
  end

  test "a v3 entry round-trips through the file", %{tmp_dir: root} do
    {:ok, h, _} = ConversationFile.open(identity(root), "c-2", "x")
    entry = %{ConversationEntry.run(:text, "hi") | seq: 0, at: "t"}
    {:ok, _} = ConversationFile.append(h, entry)
    ConversationFile.close(h)

    assert {:ok, [%ConversationEntry{kind: :text, body: %{"text" => "hi"}}], :eof} =
             ConversationFile.page(h.path, 0, 5)
  end
end
