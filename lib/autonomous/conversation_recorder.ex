defmodule Autonomous.ConversationRecorder do
  @moduledoc """
  One temporary process per agent session (feature 040, R3): receives the normalized
  harness events `send/2`ed to it as `{:event, event}` (feature 065, format 3), and for each entry — in a single
  callback — masks credentials, assigns `seq`, pushes the catch-up window,
  appends to the conversation file and broadcasts on
  `"conversation:<id>"`. Serving `:catch_up` from the same mailbox is what makes
  the viewer seam gapless (FR-007, SC-006).

  A thin shell over `ConversationEntry`, `CredentialMask`, `ConversationWindow`
  and `ConversationFile`. A file write error marks the recorder partial but the
  window and broadcasts continue; nothing here can fail the session.
  """

  use GenServer, restart: :temporary

  alias Autonomous.{
    ConversationEntry,
    ConversationFile,
    ConversationIdentity,
    ConversationOutcome,
    ConversationWindow,
    CredentialMask,
    StderrBound
  }

  alias Autonomous.Config

  alias Autonomous.Store.Records.ConversationRef

  @registry Autonomous.ConversationRegistry
  @pubsub Autonomous.PubSub

  @doc false
  def start_link(opts) do
    id = Keyword.fetch!(opts, :conversation_id)
    identity = Keyword.fetch!(opts, :identity)
    opened_at = Keyword.fetch!(opts, :opened_at)

    value = %{
      identity: %{identity | transcript_root: nil},
      opened_at: opened_at,
      conversation_id: id,
      path:
        ConversationFile.resolve(
          identity.transcript_root,
          ConversationFile.relative_path(identity, id)
        )
    }

    GenServer.start_link(__MODULE__, opts, name: {:via, Registry, {@registry, id, value}})
  end

  @impl true
  def init(opts) do
    id = Keyword.fetch!(opts, :conversation_id)
    identity = Keyword.fetch!(opts, :identity)
    opened_at = Keyword.fetch!(opts, :opened_at)

    case ConversationFile.open(identity, id, opened_at) do
      {:ok, handle, header_bytes} ->
        state = %{
          id: id,
          identity: identity,
          handle: handle,
          seq: 0,
          window: ConversationWindow.new(),
          pairs: CredentialMask.pairs(),
          bytes: header_bytes,
          entries: 0,
          error: nil,
          session_id: nil,
          run: nil,
          tokens: %{},
          cost_usd: nil,
          open_calls: %{},
          stderr:
            StderrBound.new(Config.conversation_stderr_head(), Config.conversation_stderr_tail())
        }

        state =
          state
          |> emit(ConversationEntry.new(:start, start_body(identity, opts)))

        {:ok, state}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  defp start_body(identity, opts) do
    identity
    |> ConversationIdentity.to_map()
    |> Map.put("model", Keyword.get(opts, :model))
    |> Map.put("prompt", Keyword.get(opts, :prompt, ""))
  end

  @impl true
  def handle_info({:event, event}, state) do
    {:noreply, record(note(state, event), event)}
  rescue
    # Capture must never take anything down; an unprocessable event is a gap we
    # report, not a crash.
    e -> {:noreply, %{state | error: state.error || {:frame_failed, Exception.message(e)}}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def handle_call(:catch_up, _from, state) do
    {entries, last_seq, truncated?} = ConversationWindow.snapshot(state.window)
    {:reply, {:ok, entries, last_seq, truncated?}, state}
  end

  def handle_call({:entry, seq}, _from, state),
    do: {:reply, ConversationWindow.fetch(state.window, seq) |> unwrap(), state}

  def handle_call({:close, outcome, session_id, drain?}, _from, state) do
    state =
      state
      |> flush_run()
      |> flush_stderr()
      |> emit(ConversationEntry.new(:end, end_body(state, outcome, session_id, drain?)))

    ConversationFile.close(state.handle)
    Registry.unregister(@registry, state.id)
    Phoenix.PubSub.broadcast(@pubsub, topic(state.id), {:conversation, state.id, :ended, outcome})

    ref = %ConversationRef{
      conversation_id: state.id,
      path: state.handle.rel,
      status: ConversationOutcome.capture_status(state.error),
      reason: state.error,
      session_id: session_id || state.session_id,
      entries: state.entries,
      bytes: state.bytes,
      outcome: outcome
    }

    {:stop, :normal, {:ok, ref}, state}
  end

  # The held tail, preceded by the dropped-count receipt, lands before `:end`.
  defp flush_stderr(state) do
    {dropped, held} = StderrBound.flush(state.stderr)

    state =
      if dropped > 0, do: emit(state, ConversationEntry.stderr_dropped(dropped)), else: state

    Enum.reduce(held, state, &emit(&2, ConversationEntry.stderr(&1)))
  rescue
    e -> %{state | error: state.error || {:stderr_failed, Exception.message(e)}}
  end

  defp unwrap({:ok, entry}), do: {:ok, entry}
  defp unwrap(:not_in_window), do: :not_in_window

  # The `end` entry: the outcome in the system's vocabulary plus the accounting the
  # session reported (format 3). `cost_kind` is `reported` only when a usage event
  # carried a cost; unknown stays absent, never zero.
  defp end_body(state, outcome, session_id, drain?) do
    encoded = ConversationOutcome.encode(outcome)

    %{
      "outcome" => encoded,
      "status" => status(outcome),
      "session_id" => session_id || state.session_id,
      "drain_requested" => drain? == true
    }
    |> put_unless_empty("tokens", state.tokens)
    |> put_unless_nil("cost_usd", state.cost_usd)
    |> put_unless_nil("cost_kind", if(state.cost_usd, do: "reported"))
    |> put_unless_nil("error", error_of(outcome))
    |> put_running(state.open_calls)
  end

  # Feature 071: calls with no result when the session ended, oldest first. The inputs
  # are already masked (they were taken from emitted entries), and the `end` entry goes
  # through the same mask again in `emit/2`.
  defp put_running(body, open) when map_size(open) == 0, do: body

  defp put_running(body, open) do
    running =
      open
      |> Enum.sort_by(fn {id, c} -> {c.started_at, id} end)
      |> Enum.map(fn {id, c} ->
        %{
          "call_id" => id,
          "name" => c.name,
          "input" => c.input,
          "started_at" => c.started_at
        }
      end)

    Map.put(body, "running", running)
  end

  defp status(:completed), do: "completed"
  defp status(:deadline_exceeded), do: "deadline"
  defp status(_failure), do: "failed"

  defp error_of({:error, reason}) when is_binary(reason), do: reason
  defp error_of({:error, reason}), do: inspect(reason)
  defp error_of(_), do: nil

  defp put_unless_empty(map, _key, value) when value == %{}, do: map
  defp put_unless_empty(map, key, value), do: Map.put(map, key, value)

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  # ---- events ---------------------------------------------------------------

  defp note(%{session_id: nil} = state, %{session_id: sid}) when is_binary(sid),
    do: %{state | session_id: sid}

  defp note(state, _event), do: state

  # Contiguous deltas of one kind coalesce into one entry, flushed before any other
  # entry is written (and at close).
  defp record(state, %{type: type, payload: %{"text" => text}})
       when type in [:output_text_delta, :thinking_delta] and is_binary(text) do
    kind = if type == :output_text_delta, do: :text, else: :thinking

    case state.run do
      {^kind, parts} ->
        %{state | run: {kind, [parts, text]}}

      nil ->
        %{state | run: {kind, [text]}}

      _other ->
        %{flush_run(state) | run: {kind, [text]}}
    end
  end

  defp record(state, %{type: :stderr, payload: %{"line" => line}}) when is_binary(line) do
    state = flush_run(state)

    case StderrBound.push(state.stderr, line) do
      {:emit, line, bound} -> emit(%{state | stderr: bound}, ConversationEntry.stderr(line))
      {:held, bound} -> %{state | stderr: bound}
    end
  end

  defp record(state, %{type: :usage, payload: payload} = event) do
    state = flush_run(state)
    state = tally(state, payload)
    Enum.reduce(ConversationEntry.from_event(event), state, &emit(&2, &1))
  end

  defp record(state, event) do
    case ConversationEntry.from_event(event) do
      [] -> state
      entries -> Enum.reduce(entries, flush_run(state), &emit(&2, &1))
    end
  end

  defp flush_run(%{run: nil} = state), do: state

  defp flush_run(%{run: {kind, parts}} = state) do
    text = IO.iodata_to_binary(parts)
    emit(%{state | run: nil}, ConversationEntry.run(kind, text))
  end

  @token_fields ~w(input_tokens output_tokens cache_read_input_tokens cache_creation_input_tokens)

  defp tally(state, payload) do
    tokens =
      Enum.reduce(@token_fields, state.tokens, fn f, acc ->
        case payload[f] do
          n when is_number(n) -> Map.update(acc, f, n, &(&1 + n))
          _ -> acc
        end
      end)

    cost =
      case payload["cost_usd"] do
        n when is_number(n) -> (state.cost_usd || 0) + n
        _ -> state.cost_usd
      end

    %{state | tokens: tokens, cost_usd: cost}
  end

  # Mask → seq → window → append → broadcast, one entry at a time.
  defp emit(state, %ConversationEntry{} = entry) do
    entry = %{
      entry
      | seq: state.seq,
        at: DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601(),
        body: CredentialMask.mask(entry.body, state.pairs)
    }

    state = %{
      state
      | seq: state.seq + 1,
        entries: state.entries + 1,
        window: ConversationWindow.push(state.window, entry)
    }

    state = state |> track_calls(entry) |> append(entry)
    Phoenix.PubSub.broadcast(@pubsub, topic(state.id), {:conversation, state.id, :entry, entry})
    state
  end

  # Open-call bookkeeping (feature 071): a call opens on its `tool_call` entry (its `at` is
  # the start time), takes the merged input from `tool_input`, and closes on its result.
  defp track_calls(
         state,
         %ConversationEntry{kind: :tool_call, body: %{"call_id" => id} = body} = e
       )
       when is_binary(id) do
    call = %{name: body["name"], input: body["input"] || %{}, started_at: e.at}
    %{state | open_calls: Map.put(state.open_calls, id, call)}
  end

  defp track_calls(state, %ConversationEntry{kind: :tool_input, body: %{"call_id" => id} = body}) do
    case state.open_calls do
      %{^id => call} ->
        %{
          state
          | open_calls: Map.put(state.open_calls, id, %{call | input: body["input"] || %{}})
        }

      _ ->
        state
    end
  end

  defp track_calls(state, %ConversationEntry{kind: :tool_result, body: %{"call_id" => id}}),
    do: %{state | open_calls: Map.delete(state.open_calls, id)}

  defp track_calls(state, _entry), do: state

  defp append(%{error: nil} = state, entry) do
    case ConversationFile.append(state.handle, entry) do
      {:ok, n} -> %{state | bytes: state.bytes + n}
      {:error, posix} -> %{state | error: {:write_failed, posix}}
    end
  end

  # After a write failure the file is left as it is; the window and broadcast go on.
  defp append(state, _entry), do: state

  @doc false
  def topic(id), do: "conversation:" <> id
end
