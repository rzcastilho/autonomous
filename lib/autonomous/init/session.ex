defmodule Autonomous.Init.Session do
  @moduledoc """
  One recorded `init` session (feature 061, `contracts/init-session.md`).

  Builds the request with `PhaseRequest.build_init/1`, opens a conversation
  with the `:init` identity, folds the stream with `PhaseSession.reduce/2`
  under the phase deadline, restarts once when the session died (the
  `SessionRetry.once/2` rule), and writes `attempt-<n>.session.json`. Cost per
  session is `Cost.for_phase(:init, result)`: reported spend, else the `:init`
  estimate (Principle IV). No Ledger and no store: an `init` run has no record.
  """

  alias Autonomous.{
    Config,
    ConversationIdentity,
    ConversationSite,
    Cost,
    CredentialMask,
    PhaseRequest,
    PhaseResult,
    PhaseSession,
    Report,
    SessionRetry
  }

  alias Autonomous.Init.Files

  @doc """
  Run attempt `attempt` (1 or 2) against `prepare` (the `PrepareRecord` map).
  Options: `:state_dir` (required), `:stamp` (default: basename of `:state_dir`),
  `:autonomous_root`, `:feedback`, `:deadline_ms`.

  Returns `{:ok | :failed, session_record}`; the record is also written.
  """
  @spec run(map(), 1 | 2, keyword()) :: {:ok | :failed, map()} | {:error, term()}
  def run(prepare, attempt, opts) when attempt in [1, 2] do
    state_dir = Keyword.fetch!(opts, :state_dir)
    deadline = Keyword.get_lazy(opts, :deadline_ms, &Config.phase_timeout/0)

    request_opts =
      [cwd: prepare["worktree"], attempt: attempt, deadline_ms: deadline] ++
        Keyword.take(opts, [:fork, :feedback, :harness, :model])

    sessions = drive(prepare, attempt, request_opts, opts, deadline, 1, [])
    record = record(sessions, attempt, request_opts)

    case Files.write_json(Path.join(state_dir, "attempt-#{attempt}.session.json"), record) do
      :ok ->
        {if(record["status"] == "ok", do: :ok, else: :failed), record}

      {:error, reason} ->
        {:error, {:init_state_write, reason}}
    end
  end

  # One session; a death earns one restart as its own conversation.
  defp drive(prepare, attempt, request_opts, opts, deadline, ordinal, acc) do
    request = PhaseRequest.build_init(request_opts)
    root = transcript_root(prepare, opts)

    stamp =
      Keyword.get_lazy(opts, :stamp, fn ->
        opts |> Keyword.fetch!(:state_dir) |> Path.basename()
      end)

    identity = %ConversationIdentity{
      repo_id: nil,
      run_id: "init",
      feature_id: stamp,
      phase: :init,
      ordinal: attempt,
      kind: :init,
      transcript_root: root
    }

    {capture, request} = ConversationSite.open(identity, request)

    {result, refs} =
      ConversationSite.reduce(capture, fn ->
        PhaseSession.run(request, deadline, ConversationSite.session_opts(capture))
      end)

    acc = acc ++ [%{result: result, refs: refs, root: root}]
    signals = %{session_died: PhaseResult.session_died(result)}

    case SessionRetry.once(signals, %{retried?: ordinal > 1, drain?: false}) do
      :retry -> drive(prepare, attempt, request_opts, opts, deadline, ordinal + 1, acc)
      :accept -> acc
    end
  end

  defp transcript_root(prepare, opts) do
    root = Keyword.get_lazy(opts, :autonomous_root, &Config.autonomous_root/0)
    Path.join([root, "transcripts", prepare["segment"], "init"])
  end

  defp record(sessions, attempt, _request_opts) do
    last = List.last(sessions).result
    costs = Enum.map(sessions, fn %{result: r} -> Cost.for_phase(:init, r) end)
    ok? = ok?(last)

    %{
      "version" => 1,
      "attempt" => attempt,
      "status" => if(ok?, do: "ok", else: "failed"),
      "reason" => if(ok?, do: nil, else: reason(last)),
      "conversations" => Enum.flat_map(sessions, &paths/1),
      "capture" => Enum.flat_map(sessions, &capture/1),
      "cost_usd" => costs |> Enum.map(&elem(&1, 0)) |> Enum.sum(),
      "cost_source" => costs |> Enum.map(&elem(&1, 1)) |> Cost.weakest() |> Atom.to_string(),
      "model" => last.model || Config.model_for(:init),
      "harness" => last.harness,
      "closing" => closing(last)
    }
  end

  # The session's last text, masked at capture (feature 062, data-model SessionRecord.closing):
  # the pull request body is built from it on the host, so no credential value may reach disk.
  defp closing(%PhaseResult{final_text: text}) when is_binary(text) do
    if String.trim(text) == "",
      do: nil,
      else: CredentialMask.mask(text, CredentialMask.pairs())
  end

  defp closing(_), do: nil

  defp ok?(%PhaseResult{status: :ok} = r),
    do: not PhaseResult.outstanding_work?(r) and PhaseResult.stranded_background(r) == []

  defp ok?(_), do: false

  defp reason(%PhaseResult{error: {:session_died, kind, excerpt}}),
    do: Report.format_reason({:session_died, :init, %{kind: kind, excerpt: excerpt}})

  defp reason(%PhaseResult{} = r) do
    cond do
      PhaseResult.deadline_exceeded?(r) ->
        "init session exceeded its deadline"

      r.status == :ok and PhaseResult.outstanding_work?(r) ->
        "init session ended with unreturned tool calls"

      r.status == :ok ->
        "init session ended waiting on a backgrounded command"

      true ->
        "init session failed: #{inspect(r.error || r.subtype)}"
    end
  end

  defp paths(%{refs: refs, root: root}) do
    for %{path: path} when is_binary(path) <- refs, do: Path.join(root, path)
  end

  defp capture(%{refs: refs}), do: for(%{status: status} <- refs, do: Atom.to_string(status))
end
