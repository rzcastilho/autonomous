defmodule Autonomous.Harness.Events do
  @moduledoc """
  Pure translation of `jido_harness` v3 events into the normalized session events the
  gates, the fold and the recorder read (feature 065, `contracts/harness-boundary.md`
  "Normalized events"). Works on any map with `:type`, `:payload` (and optionally
  `:session_id`), so fixtures need no harness struct.

  `translate/2` threads a small state: the session id, whether the agent reported ready,
  the bounded final-text buffer, and the tool inputs seen so far. Observed on
  claude-agent-acp 0.70.0 (`docs/harness-contract.md` Q5): a `tool_call` arrives with an
  empty `rawInput`, and the command arrives on later `tool_call_update`s. Updates that
  are not terminal produce no result, but their input is merged into the state: the terminal
  `tool_result` carries the merged `"input"` (the gates, `PhaseResult`, read the command), and
  every change of the merged input is also emitted as `:tool_input` (feature 071), so a call
  that never finishes still has its command on record.
  """

  alias Autonomous.HarnessCatalog

  @buffer_max 65_536

  @type event :: %{
          type: atom(),
          session_id: String.t() | nil,
          payload: %{optional(String.t()) => term()}
        }

  @type tools :: %{meta_key: String.t() | nil, native: %{optional(String.t()) => String.t()}}

  @type state :: %{
          session_id: String.t() | nil,
          ready?: boolean(),
          buffer: binary(),
          inputs: %{optional(String.t()) => map()},
          tools: tools()
        }

  # `kind` → tool name fallback (research R4). `other` has no entry: the title decides.
  @kind_names %{
    "execute" => "Bash",
    "edit" => "Edit",
    "delete" => "Edit",
    "move" => "Edit",
    "read" => "Read",
    "search" => "Grep",
    "fetch" => "WebFetch"
  }

  @doc """
  Initial translator state for a session. `harness` (a catalog name, default the built-in
  default) selects the description whose `tools` rule names the session's tool calls.
  """
  @spec new(String.t() | nil, String.t() | nil) :: state()
  def new(session_id \\ nil, harness \\ nil),
    do: %{
      session_id: session_id,
      ready?: false,
      buffer: "",
      inputs: %{},
      tools: tools_of(harness)
    }

  @doc "The `tools` rule (`meta_key`, `native`) of the harness named `harness` (default: the built-in default)."
  @spec tools_of(String.t() | nil) :: tools()
  def tools_of(harness) do
    %{tools: tools} = HarnessCatalog.fetch!(harness || HarnessCatalog.default_name())
    tools
  end

  @doc "True once the agent reported ready (a later death is `:ended_early`, not `:start_failed`)."
  @spec ready?(state()) :: boolean()
  def ready?(%{ready?: ready?}), do: ready?

  @doc """
  The tool name of an ACP tool call map: the harness's own name for the tool
  (`_meta.<tools.meta_key>.toolName`, else the first word of the title) mapped to the
  canonical vocabulary by `tools.native`, else the `kind` map, else `"unknown"`. Shared with
  `Autonomous.Harness.Permission`. `tools` defaults to the built-in default harness's rule.
  """
  @spec tool_name(map() | term(), tools() | nil) :: String.t()
  def tool_name(tc, tools \\ nil)

  def tool_name(%{} = tc, tools) do
    %{meta_key: meta_key, native: native} = tools || tools_of(nil)

    from_meta = meta_key && get_in(tc, ["_meta", meta_key, "toolName"])

    canonical(from_meta, native) ||
      Map.get(@kind_names, tc["kind"]) ||
      canonical(title_word(tc["title"]), native) ||
      "unknown"
  end

  def tool_name(_, _tools), do: "unknown"

  defp canonical(nil, _native), do: nil
  defp canonical(name, native), do: Map.get(native, name, name)

  defp title_word(title) when is_binary(title) do
    case title |> String.trim() |> String.split(~r/\s+/, parts: 2) do
      [word | _] when word != "" -> word
      _ -> nil
    end
  end

  defp title_word(_), do: nil

  @doc "Translate one harness event: `{normalized_events, state}`."
  @spec translate(map(), state()) :: {[event()], state()}
  def translate(%{type: type} = ev, st) do
    p = payload(ev)
    st = adopt_session_id(st, ev)

    case type do
      :session_ready ->
        started(st, p)

      :provider_event ->
        provider_event(p, st)

      :output_text_delta ->
        text = p["text"] || ""

        {[emit(st, :output_text_delta, %{"text" => text})],
         %{st | buffer: bound(st.buffer <> text)}}

      :thinking_delta ->
        {[emit(st, :thinking_delta, %{"text" => p["text"] || ""})], st}

      :tool_call ->
        tool_call(p, st)

      :tool_result ->
        tool_result(p, st)

      :usage ->
        {[emit(st, :usage, usage(p))], st}

      :approval_requested ->
        tc = p["tool_call"] || %{}

        {[
           emit(st, :permission, %{
             "call_id" => tc["toolCallId"],
             "name" => tool_name(tc, st.tools),
             "decision" => decision(tc)
           })
         ], st}

      :turn_completed ->
        {[
           emit(st, :session_completed, %{
             "is_error" => false,
             "result" => st.buffer,
             "stop_reason" => p["stop_reason"] || p["stopReason"]
           })
         ], st}

      t when t in [:turn_failed, :session_failed] ->
        {[emit(st, :session_failed, failed(p, st, t == :session_failed or is_map(p["process"])))],
         st}

      t when t in [:turn_interrupted, :session_cancelled] ->
        {[emit(st, :session_failed, %{"subtype" => "cancelled", "error" => "cancelled"})], st}

      _other ->
        {[], st}
    end
  end

  def translate(_other, st), do: {[], st}

  # ---- per type -----------------------------------------------------------

  defp started(%{ready?: true} = st, _p), do: {[], st}

  defp started(st, p) do
    st = %{st | ready?: true}
    {[emit(st, :session_started, %{"session_id" => st.session_id, "model" => p["model"]})], st}
  end

  defp provider_event(%{"kind" => "acp_session_ready"} = p, st), do: started(st, p)

  defp provider_event(%{"kind" => "acp_log", "stream" => "stderr"} = p, st) do
    lines =
      (p["data"] || p["line"] || "")
      |> to_string()
      |> String.split(~r/\r?\n/, trim: true)

    {Enum.map(lines, &emit(st, :stderr, %{"line" => &1})), st}
  end

  defp provider_event(_p, st), do: {[], st}

  defp tool_call(p, st) do
    id = p["toolCallId"]
    input = input_of(p)
    st = remember_input(st, id, input)

    {[
       emit(st, :tool_call, %{
         "call_id" => id,
         "name" => tool_name(p, st.tools),
         "input" => input,
         "title" => p["title"],
         "kind" => p["kind"]
       })
     ], st}
  end

  # An update that changes the call's merged input emits `:tool_input` (feature 071, R1):
  # the command arrives on a later update, and the recorder and the deadline fold need it
  # while the call is still running. On a terminal update it comes before the result.
  defp tool_result(p, st) do
    id = p["toolCallId"]
    before = Map.get(st.inputs, id, %{})
    st = remember_input(st, id, input_of(p))
    merged = Map.get(st.inputs, id, %{})

    input_events =
      if merged != before and map_size(merged) > 0,
        do: [emit(st, :tool_input, %{"call_id" => id, "input" => merged})],
        else: []

    if p["status"] in ["completed", "failed"] do
      {input_events ++
         [
           emit(st, :tool_result, %{
             "call_id" => id,
             "output" => output_of(p),
             "is_error" => p["status"] == "failed",
             "input" => merged
           })
         ], st}
    else
      {input_events, st}
    end
  end

  # `cost` is `%{"amount" => usd, "currency" => "USD"}` on claude-agent-acp 0.70.0, on one
  # `usage` event per turn; it sends no per-class token counts (Q3). Each key is emitted
  # only when present.
  defp usage(p) do
    %{}
    |> put_present("input_tokens", first(p, ~w(input_tokens inputTokens)))
    |> put_present("output_tokens", first(p, ~w(output_tokens outputTokens)))
    |> put_present(
      "cache_read_input_tokens",
      first(p, ~w(cache_read_input_tokens cacheReadInputTokens cachedReadTokens cacheReadTokens))
    )
    |> put_present(
      "cache_creation_input_tokens",
      first(
        p,
        ~w(cache_creation_input_tokens cacheCreationInputTokens cachedWriteTokens cacheWriteTokens)
      )
    )
    |> put_present("cost_usd", cost_usd(p))
    |> Map.put("raw", p)
  end

  defp cost_usd(%{"cost_usd" => usd}) when is_number(usd), do: usd

  defp cost_usd(%{"cost" => %{"amount" => usd} = c}) when is_number(usd) do
    if c["currency"] in [nil, "USD"], do: usd
  end

  defp cost_usd(_), do: nil

  defp first(p, keys), do: Enum.find_value(keys, &number(p[&1]))
  defp number(n) when is_number(n), do: n
  defp number(_), do: nil

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  # `fatal` separates a dead session (the harness `:session_failed`, or a `:turn_failed`
  # carrying the agent `process` diagnostics: observed when the agent exits mid-turn) from
  # a failed turn (the model call failed). Only the first is a `SessionExit` death; the
  # second stays an ordinary error result, transient-retried by its text as before.
  defp failed(p, st, fatal?) do
    %{
      "error" => error_text(p),
      "subtype" => "error_during_execution",
      "process" => p["process"],
      "ready" => st.ready?,
      "fatal" => fatal?
    }
  end

  defp error_text(p) do
    case p["error"] || p["message"] || p["reason"] do
      text when is_binary(text) and text != "" -> text
      nil -> inspect(p, limit: 20, printable_limit: 500)
      other -> inspect(other, limit: 20, printable_limit: 500)
    end
  end

  # ---- helpers ------------------------------------------------------------

  defp decision(tc),
    do: if(Autonomous.Harness.Permission.decide(tc) == :deny, do: "deny", else: "approve")

  defp input_of(p) do
    case p["rawInput"] do
      %{} = m -> m
      _ -> %{}
    end
  end

  defp remember_input(st, id, input) when is_binary(id) and map_size(input) > 0,
    do: %{st | inputs: Map.update(st.inputs, id, input, &Map.merge(&1, input))}

  defp remember_input(st, _id, _input), do: st

  # Output for the gates is `rawOutput` (a string); the fenced `content` text is the
  # fallback (Q5).
  defp output_of(%{"rawOutput" => raw}) when is_binary(raw) and raw != "", do: raw

  defp output_of(p) do
    text =
      for %{"content" => %{"text" => t}} <- List.wrap(p["content"]), is_binary(t), do: t

    case text do
      [] -> inspect_raw(p["rawOutput"])
      parts -> Enum.join(parts, "\n")
    end
  end

  defp inspect_raw(nil), do: ""
  defp inspect_raw(raw) when is_binary(raw), do: raw
  defp inspect_raw(raw), do: inspect(raw, limit: 50, printable_limit: 2_000)

  # Keep the last `@buffer_max` bytes, without cutting a UTF-8 sequence.
  defp bound(buf) when byte_size(buf) <= @buffer_max, do: buf

  defp bound(buf) do
    tail = binary_part(buf, byte_size(buf) - @buffer_max, @buffer_max)
    drop_partial(tail)
  end

  defp drop_partial(<<c, rest::binary>>) when c in 0x80..0xBF, do: drop_partial(rest)
  defp drop_partial(bin), do: bin

  defp adopt_session_id(%{session_id: nil} = st, %{session_id: sid}) when is_binary(sid),
    do: %{st | session_id: sid}

  defp adopt_session_id(st, _ev), do: st

  defp payload(%{payload: p}) when is_map(p), do: p
  defp payload(_), do: %{}

  defp emit(st, type, payload),
    do: %{type: type, session_id: st.session_id, payload: payload}
end
