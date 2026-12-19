defmodule Autonomous.RunningCalls do
  @moduledoc """
  The orchestrator-side view of the tool calls a session has open (feature 071, research R4).
  Pure.

  `PhaseSession` folds the normalized `:tool_call`, `:tool_input` and `:tool_result` events
  into this value, with a monotonic millisecond stamp each. When the session is cut at its
  deadline, `last/2` names the command that was still running: the reason then says *what*
  the session was waiting on, not only that time ran out. It does not depend on the
  conversation recorder (FR-006), so a capture that is `not_captured` changes nothing.

  Masking is the caller's job (`PhaseSession` applies the current `CredentialMask` pairs
  before the command leaves the module); this module never reads configuration.
  """

  alias Autonomous.Web.ToolSummary

  @type call :: %{
          name: String.t(),
          input: map(),
          at_ms: integer(),
          seq: non_neg_integer()
        }

  @type t :: %{seq: non_neg_integer(), open: %{optional(String.t()) => call()}}

  @type running :: %{name: String.t(), command: String.t(), running_ms: non_neg_integer()}

  @spec new() :: t()
  def new, do: %{seq: 0, open: %{}}

  @doc """
  Fold one normalized event stamped `at_ms`. `:tool_call` opens a call, `:tool_input` replaces
  its input (a call not open is ignored), `:tool_result` closes it. Anything else is ignored.
  """
  @spec put(t(), map(), integer()) :: t()
  def put(
        %{seq: seq, open: open} = calls,
        %{type: :tool_call, payload: %{"call_id" => id} = p},
        at_ms
      )
      when is_binary(id) do
    call = %{name: p["name"] || "tool", input: map(p["input"]), at_ms: at_ms, seq: seq}
    %{calls | seq: seq + 1, open: Map.put(open, id, call)}
  end

  def put(
        %{open: open} = calls,
        %{type: :tool_input, payload: %{"call_id" => id} = p},
        _at_ms
      )
      when is_binary(id) do
    case open do
      %{^id => call} -> %{calls | open: Map.put(open, id, %{call | input: map(p["input"])})}
      _ -> calls
    end
  end

  def put(%{open: open} = calls, %{type: :tool_result, payload: %{"call_id" => id}}, _at_ms)
      when is_binary(id),
      do: %{calls | open: Map.delete(open, id)}

  def put(calls, _event, _at_ms), do: calls

  @doc """
  The most recently opened call that is still open, as `running()`; `nil` when no call is
  open or its input is still empty (the reason then names no command rather than an empty one).
  `command` is `input["command"]` for `Bash`, else `ToolSummary.summary/2`.
  """
  @spec last(t(), integer()) :: running() | nil
  def last(%{open: open}, _now_ms) when map_size(open) == 0, do: nil

  def last(%{open: open}, now_ms) do
    {_id, call} = Enum.max_by(open, fn {_id, c} -> {c.at_ms, c.seq} end)

    case command(call) do
      nil -> nil
      command -> %{name: call.name, command: command, running_ms: max(now_ms - call.at_ms, 0)}
    end
  end

  defp command(%{input: input}) when map_size(input) == 0, do: nil

  defp command(%{name: "Bash", input: %{"command" => c}}) when is_binary(c) and c != "", do: c

  defp command(%{name: name, input: input}) do
    case ToolSummary.summary(name, input) do
      "" -> nil
      summary -> summary
    end
  end

  defp map(m) when is_map(m), do: m
  defp map(_), do: %{}
end
