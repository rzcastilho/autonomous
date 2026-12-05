defmodule Autonomous.Harness do
  @moduledoc """
  The only module that names `Jido.Harness` (feature 065, FR-003, SC-006;
  `contracts/harness-boundary.md`). Starts one interactive ACP session through the v3
  harness, sends the prompt, and returns a lazy stream of normalized session events
  (`Autonomous.Harness.Events`) that `PhaseSession`/`PhaseResult` fold.

  `session/2` must run in the process that will fold the stream (the fold task): that
  process is the session's owner, so the harness closes the session when it dies, and the
  stream is read from it.

  Permission requests are answered inline, before anything else is emitted, by
  `Autonomous.Harness.Permission` (`scope: :once`). The answer is a plain map: a built
  `ApprovalResponse` struct crashes the session worker (`docs/harness-contract.md`).

  Observation hooks (`:recorder`, `:collector`) use a bare `send/2`, never awaited, so
  capture can neither block nor alter a session (FR-010).
  """

  alias Autonomous.{HarnessCatalog, SessionExit, SessionRequest, WorkspaceTrust}
  alias Autonomous.Harness.{Events, Permission}
  alias Autonomous.WorkspaceTrust.Collector
  alias Jido.Harness.Session

  @approval_timeout_ms 30_000

  defmodule Handle do
    @moduledoc "Opaque reference to a running session; what `Autonomous.Harness.stop/1` needs."
    @enforce_keys [:session_id]
    defstruct [:session_id]
    @type t :: %__MODULE__{session_id: String.t()}
  end

  @type opts :: [
          recorder: pid() | nil,
          collector: pid() | nil,
          harness: String.t() | nil,
          checks: [atom()]
        ]

  @doc """
  Start a session for `request` and send its prompt. Returns the handle and the lazy
  event stream, or `{:session_died, :start_failed, excerpt}` when the harness cannot
  start (app down, unknown provider, refused field, agent exit before ready). Never
  raises into the caller.
  """
  @spec session(SessionRequest.t(), opts()) ::
          {:ok, Handle.t(), Enumerable.t()}
          | {:error, {:session_died, :start_failed, String.t()}}
  def session(%SessionRequest{} = request, opts \\ []) do
    with {:ok, sid} <- start(request),
         {:ok, _turn} <- send_prompt(sid, request.prompt),
         {:ok, harness_stream} <- stream(sid) do
      {:ok, %Handle{session_id: sid}, events(sid, harness_stream, session_opts(request) ++ opts)}
    else
      {:error, {:cleanup, sid, reason}} ->
        {:error, died_at_start(sid, reason, request.harness)}

      {:error, reason} ->
        {:error, start_failed(reason)}
    end
  catch
    kind, reason -> {:error, start_failed({kind, reason})}
  end

  @doc """
  Installation, compatibility and authentication status of the provider behind harness `name`
  (a catalog name), without sending a prompt (feature 066, `HarnessReadiness`). `{:ok, status}`
  or `{:error, reason}`; never raises.
  """
  @spec status(String.t()) :: {:ok, map()} | {:error, term()}
  def status(name) when is_binary(name) do
    with {:ok, d} <- HarnessCatalog.fetch(name),
         {:ok, provider} <- provider_atom(d.provider) do
      Jido.Harness.status(provider)
    else
      :error -> {:error, {:unknown_harness, name}}
      {:error, _} = error -> error
    end
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  # The provider is looked up by name among the library's own providers, so a description
  # string never becomes an atom (no `String.to_atom/1` on file content).
  defp provider_atom(name) do
    case Enum.find(Jido.Harness.providers(), &(Atom.to_string(&1.provider) == name)) do
      %{provider: provider} -> {:ok, provider}
      nil -> {:error, {:unknown_provider, name}}
    end
  end

  @doc "Names of the providers the pinned harness library knows (what a description's `provider` may be)."
  @spec provider_names() :: [String.t()]
  def provider_names, do: Enum.map(Jido.Harness.providers(), &Atom.to_string(&1.provider))

  # What `events/3` needs from the harness's description: its name (tool vocabulary, approval
  # rule) and which wording-dependent checks apply (feature 066, research R8).
  defp session_opts(%SessionRequest{harness: harness}) do
    [harness: harness, checks: HarnessCatalog.fetch!(harness).checks]
  end

  @doc "Forcibly end a session. Returns `:ok` even if it already ended."
  @spec stop(Handle.t()) :: :ok
  def stop(%Handle{session_id: sid}) do
    _ = Session.kill(sid)
    :ok
  catch
    _, _ -> :ok
  end

  # ---- start ---------------------------------------------------------------

  defp start(%SessionRequest{} = req) do
    with {:ok, d} <- HarnessCatalog.fetch(req.harness),
         {:ok, provider} <- provider_atom(d.provider) do
      Session.start(provider, v3_request(req), owner: self())
    else
      :error -> {:error, {:unknown_harness, req.harness}}
      {:error, _} = error -> error
    end
  end

  # The complete key set (`harness_request_test`): none of max_turns, allowed_tools,
  # disallowed_tools, approval_mode, sandbox_mode, system_prompt, provider_session_id,
  # add_dirs or the turn/session timeouts is ever sent. The deadline is the
  # orchestrator's (`PhaseSession`), not the harness's. ACP wants an absolute `cwd`; a
  # relative one (`Config.repo/0` defaults to ".") makes the agent exit at start.
  @doc false
  @spec v3_request(SessionRequest.t()) :: map()
  def v3_request(%SessionRequest{} = req) do
    %{
      cwd: Path.expand(req.cwd),
      model: req.model,
      env: req.env,
      env_mode: :overlay,
      approval_timeout_ms: @approval_timeout_ms
    }
  end

  defp send_prompt(sid, prompt) do
    case Session.send_message(sid, prompt) do
      {:ok, turn} -> {:ok, turn}
      {:error, reason} -> {:error, {:cleanup, sid, reason}}
    end
  end

  defp stream(sid) do
    case Session.stream(sid) do
      {:ok, stream} -> {:ok, stream}
      {:error, reason} -> {:error, {:cleanup, sid, reason}}
    end
  end

  defp start_failed(reason) do
    %{excerpt: excerpt} = SessionExit.classify(reason, false)
    {:session_died, :start_failed, excerpt}
  end

  # The agent process exited while the session was starting: `send_message` answers
  # `{:error, :closed}`, but the session kept what the agent said — its stderr lines and the
  # failure with the process diagnostics. Read them back so the excerpt carries the agent's
  # own words (SC-003), not the bare `:closed`.
  defp died_at_start(sid, reason, harness) do
    events =
      case Session.replay(sid) do
        {:ok, events} -> events
        _ -> []
      end

    _ = Session.kill(sid)

    {out, _st} = Enum.flat_map_reduce(events, Events.new(sid, harness), &Events.translate/2)

    stderr =
      if :session_exit_stderr in HarnessCatalog.fetch!(harness).checks,
        do: for(%{type: :stderr, payload: %{"line" => line}} <- out, do: line),
        else: []

    failure = Enum.find_value(out, fn %{type: t, payload: p} -> t == :session_failed && p end)

    if failure || stderr != [] do
      %{excerpt: excerpt} =
        SessionExit.classify_failure(failure || %{"error" => inspect(reason)}, stderr)

      {:session_died, :start_failed, excerpt}
    else
      start_failed(reason)
    end
  catch
    _, _ -> start_failed(reason)
  end

  # ---- the event stream -----------------------------------------------------

  # Pulled with an explicit continuation so the stream can end right after the turn's
  # terminal event: the harness stream ends only when the *session* is terminal.
  defp events(sid, harness_stream, opts) do
    Stream.resource(
      fn ->
        cont = &Enumerable.reduce(harness_stream, &1, fn ev, _ -> {:suspend, ev} end)
        %{cont: cont, ev: Events.new(sid, opts[:harness]), done?: false}
      end,
      &next(&1, sid, opts),
      fn st ->
        st.cont && safe_close(st.cont)
        _ = Session.close(sid)
        :ok
      end
    )
  end

  defp next(%{done?: true} = st, _sid, _opts), do: {:halt, st}

  defp next(%{cont: cont} = st, sid, opts) do
    case cont.({:cont, nil}) do
      {:suspended, event, cont} ->
        {emitted, ev} = handle(event, st.ev, sid, opts)
        {emitted, %{st | cont: cont, ev: ev, done?: Enum.any?(emitted, &terminal?/1)}}

      {:done, _} ->
        {:halt, %{st | cont: nil}}

      {:halted, _} ->
        {:halt, %{st | cont: nil}}
    end
  end

  defp safe_close(cont) do
    cont.({:halt, nil})
    :ok
  catch
    _, _ -> :ok
  end

  defp terminal?(%{type: t}), do: t in [:session_completed, :session_failed]

  defp handle(%{type: :approval_requested} = event, ev, sid, opts) do
    answer(sid, event, opts)
    translate(event, ev, opts)
  end

  defp handle(event, ev, _sid, opts), do: translate(event, ev, opts)

  defp translate(event, ev, opts) do
    {emitted, ev} = Events.translate(event, ev)
    Enum.each(emitted, &observe(&1, opts))
    {emitted, ev}
  end

  defp answer(sid, %{request_id: request_id} = event, opts) when is_binary(request_id) do
    decision =
      event |> Map.get(:payload, %{}) |> Map.get("tool_call") |> Permission.decide(opts[:harness])

    _ = Session.respond_approval(sid, request_id, %{decision: decision, scope: :once})
    :ok
  end

  defp answer(_sid, _event, _opts), do: :ok

  defp observe(%{type: :stderr, payload: %{"line" => line}} = event, opts) do
    if :workspace_trust in Keyword.get(opts, :checks, []) and
         WorkspaceTrust.parse_line(line) != :other,
       do: Collector.push(opts[:collector], line)

    tell(opts[:recorder], event)
  end

  defp observe(event, opts), do: tell(opts[:recorder], event)

  defp tell(pid, event) when is_pid(pid), do: send(pid, {:event, event}) && :ok
  defp tell(_pid, _event), do: :ok
end
