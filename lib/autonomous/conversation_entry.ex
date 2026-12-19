defmodule Autonomous.ConversationEntry do
  @moduledoc """
  One conversation entry — a line of the saved file and a live message
  (feature 040, R5). Pure.

  `from_event/1` normalizes one harness event (format 3, feature 065) into zero or more
  entries; formats 1 and 2 (frame-derived kinds such as `:assistant_text`, `:result`,
  `:system`) are only decoded, never written. `seq` and `at` are assigned later by the recorder.
  Bodies carry **string keys** so the live entry and the decoded saved entry are
  identical. Nothing is dropped: an unrecognized frame becomes `:other` with its
  whole raw map (FR-013); `stream_event` partials produce no entry because their
  content arrives complete in the assistant frame.
  """

  @kinds ~w(start prompt assistant_text text thinking tool_call tool_input tool_result permission system result usage stderr other end)a
  @kind_by_name Map.new(@kinds, &{Atom.to_string(&1), &1})

  defstruct [:seq, :at, :kind, body: %{}]

  @type kind ::
          :start
          | :prompt
          | :assistant_text
          | :thinking
          | :tool_call
          | :tool_input
          | :tool_result
          | :permission
          | :text
          | :system
          | :result
          | :usage
          | :stderr
          | :other
          | :end

  @type t :: %__MODULE__{
          seq: non_neg_integer() | nil,
          at: String.t() | nil,
          kind: kind(),
          body: map()
        }

  @spec kinds() :: [kind()]
  def kinds, do: @kinds

  @spec new(kind(), map()) :: t()
  def new(kind, body) when kind in @kinds, do: %__MODULE__{kind: kind, body: body}

  @doc "A recorded CLI error-stream line (feature 043)."
  @spec stderr(String.t()) :: t()
  def stderr(line) when is_binary(line), do: new(:stderr, %{"line" => line})

  @doc "The receipt for stderr lines discarded between the kept head and tail."
  @spec stderr_dropped(pos_integer()) :: t()
  def stderr_dropped(n) when is_integer(n) and n > 0,
    do: new(:stderr, %{"notice" => "dropped", "dropped" => n})

  @usage_fields ~w(input_tokens output_tokens cache_read_input_tokens cache_creation_input_tokens cost_usd)

  @doc """
  Entries for one normalized harness event (format 3, feature 065). `:session_started`,
  `:stderr` and the terminal events produce none here: the recorder writes `start` and
  `end` itself and bounds stderr. Text and thinking deltas are coalesced by the recorder.
  """
  @spec from_event(map()) :: [t()]
  def from_event(%{type: :tool_call, payload: p}) do
    [
      new(:tool_call, %{
        "call_id" => p["call_id"],
        "name" => p["name"],
        "input" => strip_binary(p["input"] || %{}),
        "title" => p["title"],
        "kind" => p["kind"]
      })
    ]
  end

  # Feature 071: the command of a call arrives after the `tool_call` (empty input there);
  # the entry carries the call's merged input so far. Additive: format 3 is unchanged.
  def from_event(%{type: :tool_input, payload: p}),
    do: [
      new(:tool_input, %{"call_id" => p["call_id"], "input" => strip_binary(p["input"] || %{})})
    ]

  def from_event(%{type: :tool_result, payload: p}) do
    error? = p["is_error"] == true
    output = strip_binary(p["output"])
    body = %{"call_id" => p["call_id"], "output" => output, "is_error" => error?}
    [new(:tool_result, if(error?, do: Map.put(body, "error", output), else: body))]
  end

  def from_event(%{type: :permission, payload: p}),
    do: [new(:permission, Map.take(p, ~w(call_id name decision)))]

  def from_event(%{type: :usage, payload: p}),
    do: [new(:usage, Map.take(p, @usage_fields))]

  def from_event(%{type: type})
      when type in [:session_started, :session_completed, :session_failed, :stderr],
      do: []

  def from_event(%{type: type} = event),
    do: [
      new(:other, %{
        "type" => to_string(type),
        "payload" => jsonable(Map.get(event, :payload, %{}))
      })
    ]

  @doc "A coalesced run of model output (`:text`) or reasoning (`:thinking`)."
  @spec run(:text | :thinking, String.t()) :: t()
  def run(kind, text) when kind in [:text, :thinking], do: new(kind, %{"text" => text})

  # Feature 047 (R8): a Read of an attached image/PDF returns the file as a base64
  # `source` block. It is never recorded — a text placeholder keeps the entry small
  # and keeps megabytes of base64 out of the masker, window, file and live feed.
  defp strip_binary(list) when is_list(list), do: Enum.map(list, &strip_binary/1)

  defp strip_binary(%{"source" => %{"type" => "base64", "data" => data} = source} = block)
       when is_binary(data) do
    media = source["media_type"] || "binary"
    size = Autonomous.Attachment.format_size(div(byte_size(data) * 3, 4))

    block
    |> Map.drop(["source"])
    |> Map.merge(%{
      "type" => "text",
      "text" => "[#{media}, #{size}: binary content not recorded]"
    })
  end

  defp strip_binary(%{} = map) when not is_struct(map),
    do: Map.new(map, fn {k, v} -> {k, strip_binary(v)} end)

  defp strip_binary(other), do: other

  # Anything that cannot be JSON-encoded as-is is rendered, never dropped.
  defp jsonable(term) when is_binary(term) or is_number(term) or is_boolean(term) or is_nil(term),
    do: term

  defp jsonable(term) when is_atom(term), do: Atom.to_string(term)
  defp jsonable(term) when is_list(term), do: Enum.map(term, &jsonable/1)
  defp jsonable(%_{} = s), do: s |> Map.from_struct() |> jsonable()

  defp jsonable(term) when is_map(term),
    do: Map.new(term, fn {k, v} -> {to_string(k), jsonable(v)} end)

  defp jsonable(term), do: inspect(term)

  @doc "JSON-ready map of the entry (kind as its string name)."
  @spec encode(t()) :: map()
  def encode(%__MODULE__{} = e),
    do: %{"seq" => e.seq, "at" => e.at, "kind" => Atom.to_string(e.kind), "body" => e.body}

  @doc "Inverse of `encode/1`; an unknown `kind` decodes as `:other`."
  @spec decode(map()) :: t()
  def decode(%{"kind" => kind} = m) do
    case Map.fetch(@kind_by_name, kind) do
      {:ok, k} ->
        %__MODULE__{seq: m["seq"], at: m["at"], kind: k, body: m["body"] || %{}}

      :error ->
        %__MODULE__{
          seq: m["seq"],
          at: m["at"],
          kind: :other,
          body: %{"raw" => m["body"], "kind" => kind}
        }
    end
  end
end
