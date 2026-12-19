defmodule Autonomous.PhaseSession do
  @moduledoc """
  Deadline-bounded fold of one harness session's event stream.

  `PhaseResult.reduce/1` is the pure fold; this is the edge around it that
  owns the **wall clock**. It exists because no layer above the action can
  end a session cleanly: a timeout that kills the action from outside never
  reaches the agent process under it, and `AgentServer.call`'s timeout only
  makes the *caller* give up.

  `run/3` (feature 065) starts the session **inside** the fold Task, so the Task is
  the session's owner (`Autonomous.Harness`): if it dies, the harness closes the
  session. On the deadline the parent stops the session through `Harness.stop/1`
  (SIGINT → SIGTERM → SIGKILL by the harness), the Task is given a short grace to
  fold whatever the cut stream yields (session id, cost so far, tool events), and the
  result is marked `PhaseResult.deadline_exceeded/3`. `reduce/2` does the same for an
  already-built stream (no handle to stop; the Task is shut down after the grace).

  **Session death (034).** The Task is started `async_nolink` under
  `Autonomous.SessionSup`: a crash is a `Task.yield/2` `{:exit, reason}` value, folded
  into `{:session_died, kind, excerpt}` (`SessionExit`); a fatal `:session_failed`
  event folds the same way (`finalize/1`). A small watcher keeps the "the session dies
  with its action" guarantee: if the caller goes away first, it kills the Task, and the
  harness closes the session it owned.

  The deadline is the governing guard: every `AgentServer.call` that drives a
  session sizes its own timeout with `call_timeout/1` (deadline + grace), so
  the outer call can never fire first and leave the session running.
  """

  require Logger

  alias Autonomous.{
    CredentialMask,
    Harness,
    HarnessCatalog,
    PhaseResult,
    RunningCalls,
    SessionExit,
    SessionRequest
  }

  # Time granted, after the deadline, for the session to stop and the
  # cut stream to fold; and how much longer than the deadline an
  # `AgentServer.call` waits before treating the session as lost. The call
  # grace also covers everything an action does around the fold — request
  # build, artifact probes, gate classification, cost recording.
  @shutdown_grace_ms :timer.seconds(10)
  @call_grace_ms :timer.minutes(2)

  @doc """
  Fold `stream` into a `%PhaseResult{}` within `deadline_ms` of wall-clock
  time. A stream that ends in time folds exactly as `PhaseResult.reduce/1`
  would; one that does not is cut (see the moduledoc) and folds to a
  `PhaseResult.deadline_exceeded?/1` result.
  """
  @spec reduce(Enumerable.t(), pos_integer()) :: PhaseResult.t()
  def reduce(stream, deadline_ms) when is_integer(deadline_ms) and deadline_ms > 0 do
    drive(deadline_ms, [:session_exit_stderr], fn parent, marker ->
      stream |> announce_events(parent, marker) |> PhaseResult.reduce()
    end)
  end

  @doc """
  Start the session for `request` and fold its events within `deadline_ms`. `opts` go to
  `Harness.session/2` (`:recorder`, `:collector`). A session the harness cannot start
  folds to `error: {:session_died, :start_failed, excerpt}`.
  """
  @spec run(SessionRequest.t(), pos_integer(), keyword()) :: PhaseResult.t()
  def run(%SessionRequest{} = request, deadline_ms, opts \\ [])
      when is_integer(deadline_ms) and deadline_ms > 0 do
    description = HarnessCatalog.fetch!(request.harness)
    checks = description.checks

    result =
      drive(deadline_ms, checks, fn parent, marker ->
        case Harness.session(request, opts) do
          {:ok, handle, stream} ->
            send(parent, {marker, :handle, handle})
            stream |> announce_events(parent, marker) |> PhaseResult.reduce()

          {:error, {:session_died, _kind, _excerpt} = died} ->
            %PhaseResult{status: :error, error: died}
        end
      end)

    # The model the session asked for (and the harness it ran on) travel with the result so
    # `Cost` can price tokens and the gates know which checks apply.
    %{result | model: request.model, harness: request.harness, checks: checks}
  end

  defp drive(deadline_ms, checks, fun) do
    parent = self()
    marker = make_ref()

    task = Task.Supervisor.async_nolink(Autonomous.SessionSup, fn -> fun.(parent, marker) end)

    watch_caller(parent, task.pid)

    case Task.yield(task, deadline_ms) do
      {:ok, %PhaseResult{} = result} ->
        seen = drain(marker)
        finalize(result, seen, checks)

      {:exit, reason} ->
        session_died(reason, drain(marker))

      nil ->
        Logger.warning(
          "harness session exceeded its #{div(deadline_ms, 60_000)} min deadline — " <>
            "stopping the session"
        )

        cut(task, deadline_ms, drain(marker), marker)
    end
  end

  @doc """
  The `AgentServer.call/3` timeout for a session run under `deadline_ms`:
  strictly larger, so the in-action deadline always fires first.
  """
  @spec call_timeout(pos_integer()) :: pos_integer()
  def call_timeout(deadline_ms) when is_integer(deadline_ms) and deadline_ms > 0,
    do: deadline_ms + @call_grace_ms

  @doc """
  The fixed grace `call_timeout/1` adds on top of a session's own deadline —
  shared with `Workers.Bound.wait_ms/3` (026), which uses the same grace when
  bounding how long a drain waits for a worker's in-flight session.
  """
  @spec call_grace_ms() :: pos_integer()
  def call_grace_ms, do: @call_grace_ms

  # ---- session death (034) -----------------------------------------------

  # Runs inside the fold Task: tells the parent, once, that the stream has
  # yielded (so a later death is `:ended_early`, not `:start_failed`) and
  # again when a session id first shows up (so the dead session's id survives
  # for the transcript).
  defp announce_events(stream, parent, marker) do
    Stream.transform(stream, {false, nil}, fn event, {started?, sid} ->
      event_sid = event_session_id(event)
      new_sid = sid || event_sid

      if not started? or new_sid != sid do
        send(parent, {marker, :seen, new_sid})
      end

      forward_tool(event, parent, marker)

      {[event], {true, new_sid}}
    end)
  end

  # Feature 071 (research R4): the parent learns which tool calls are open, with a monotonic
  # stamp, so a deadline cut can name the command still running without the conversation
  # recorder. Only what `RunningCalls` reads is sent (never a tool's output).
  defp forward_tool(%{type: :tool_call, payload: %{"call_id" => id} = p}, parent, marker),
    do:
      tool_message(parent, marker, :tool_call, %{
        "call_id" => id,
        "name" => p["name"],
        "input" => p["input"]
      })

  defp forward_tool(%{type: :tool_input, payload: %{"call_id" => id} = p}, parent, marker),
    do: tool_message(parent, marker, :tool_input, %{"call_id" => id, "input" => p["input"]})

  defp forward_tool(%{type: :tool_result, payload: %{"call_id" => id}}, parent, marker),
    do: tool_message(parent, marker, :tool_result, %{"call_id" => id})

  defp forward_tool(_event, _parent, _marker), do: :ok

  defp tool_message(parent, marker, type, payload) do
    send(
      parent,
      {marker, :tool, %{type: type, payload: payload}, System.monotonic_time(:millisecond)}
    )

    :ok
  end

  defp event_session_id(%{session_id: sid}) when is_binary(sid), do: sid
  defp event_session_id(_), do: nil

  # What the fold Task reported before it ended: `%{started?, session_id, handle, calls}`.
  # Every exit path drains, so the action process's mailbox never keeps a forwarded message.
  defp drain(
         marker,
         acc \\ %{started?: false, session_id: nil, handle: nil, calls: RunningCalls.new()}
       ) do
    receive do
      {^marker, :seen, sid} ->
        drain(marker, %{acc | started?: true, session_id: sid || acc.session_id})

      {^marker, :handle, handle} ->
        drain(marker, %{acc | handle: handle})

      {^marker, :tool, event, at_ms} ->
        drain(marker, %{acc | calls: RunningCalls.put(acc.calls, event, at_ms)})
    after
      0 -> acc
    end
  end

  # A fatal `:session_failed` (the agent process is gone) is a session death; a failed
  # turn stays an ordinary error result, retried by its text (`PhaseResult.transient?/1`).
  defp finalize(%PhaseResult{failure: %{"fatal" => true} = failure} = result, _seen, checks) do
    stderr = if :session_exit_stderr in checks, do: result.stderr, else: []
    %{kind: kind, excerpt: excerpt} = SessionExit.classify_failure(failure, stderr)
    Logger.warning("harness session died (#{kind}): #{excerpt}")
    %{result | error: {:session_died, kind, excerpt}}
  end

  defp finalize(%PhaseResult{error: {:session_died, kind, excerpt}} = result, _seen, _checks) do
    Logger.warning("harness session died (#{kind}): #{excerpt}")
    result
  end

  defp finalize(result, _seen, _checks), do: result

  defp session_died(reason, %{started?: started?, session_id: session_id}) do
    %{kind: kind, excerpt: excerpt} = SessionExit.classify(reason, started?)

    Logger.warning("harness session died (#{kind}): #{excerpt}")

    %PhaseResult{
      status: :error,
      session_id: session_id,
      error: {:session_died, kind, excerpt}
    }
  end

  # The fold Task owns the session, so nothing ties its lifetime to the action's except
  # this watcher: if the caller exits before the fold finishes, kill the Task and the
  # harness closes the session it owned.
  defp watch_caller(parent, task_pid) do
    spawn(fn ->
      parent_ref = Process.monitor(parent)
      task_ref = Process.monitor(task_pid)

      receive do
        {:DOWN, ^task_ref, :process, _, _} -> :ok
        {:DOWN, ^parent_ref, :process, _, _} -> Process.exit(task_pid, :kill)
      end
    end)

    :ok
  end

  # ---- deadline cut -------------------------------------------------------

  defp cut(%Task{} = task, deadline_ms, seen, marker) do
    # Snapshot the open call now: stopping the session may make the harness report the killed
    # command's result, which would close it before we looked.
    running = running_at_cut(seen.calls)

    if seen.handle, do: Harness.stop(seen.handle)

    # The handle may arrive between the first drain and the timeout; stop it too.
    case drain(marker) do
      %{handle: handle} when handle != nil and handle != seen.handle -> Harness.stop(handle)
      _ -> :ok
    end

    partial =
      case Task.yield(task, @shutdown_grace_ms) || Task.shutdown(task, :brutal_kill) do
        {:ok, %PhaseResult{} = result} -> result
        _ -> nil
      end

    # Whatever the Task sent while it stopped is dropped, not left in the caller's mailbox.
    drain(marker)

    PhaseResult.deadline_exceeded(partial, deadline_ms, running)
  end

  # The command is masked before it leaves this module (FR-009).
  defp running_at_cut(calls) do
    case RunningCalls.last(calls, System.monotonic_time(:millisecond)) do
      nil -> nil
      %{command: command} = running -> %{running | command: mask(command)}
    end
  end

  defp mask(text), do: CredentialMask.mask(text, CredentialMask.pairs())
end
