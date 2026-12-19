defmodule Autonomous.HarnessContractTest do
  @moduledoc """
  065 US1: observe the real jido_harness v3 contract (Claude over ACP) before anything is
  built on it. Opt-in, real CLI, costs money:

      mise exec -- mix test --include integration test/integration/harness_contract_test.exs

  Run it in the container (quickstart.md section 1). Each test answers one spec question and
  fails with that question's number. Raw evidence goes to
  `tmp/harness-contract-observation.json`; `docs/harness-contract.md` is rewritten from it.

  Calls `Jido.Harness.Session` directly on purpose: the boundary guard covers `lib/` only.

  Feature 071 adds Q6 (is a shell command's input available when permission is requested?) and
  Q7 (can a message be delivered mid-turn?). Their answers go to `docs/harness-contract.md`;
  nothing in `lib/` acts on them (FR-018).
  """
  use ExUnit.Case, async: false

  alias Autonomous.BackgroundMarker
  alias Jido.Harness.Session

  @moduletag :integration
  @moduletag timeout: 600_000

  @evidence_path Path.expand("../../tmp/harness-contract-observation.json", __DIR__)
  @turn_ms 300_000

  setup_all do
    {:ok, ev} = Agent.start_link(fn -> %{} end)

    Agent.update(ev, fn _ ->
      %{
        "pin" => pin(),
        "claude_cli_version" => cmd_version("claude"),
        "claude_agent_acp_version" => cmd_version("claude-agent-acp"),
        "observed_at" => DateTime.utc_now() |> DateTime.to_iso8601()
      }
    end)

    on_exit(fn ->
      File.mkdir_p!(Path.dirname(@evidence_path))
      File.write!(@evidence_path, Jason.encode!(Agent.get(ev, & &1), pretty: true))
    end)

    {:ok, ev: ev}
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "harness_obs_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    {_, 0} = System.cmd("git", ["init", "-q", dir])
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, dir: dir}
  end

  # -- Q1: permission requests ------------------------------------------------------

  test "Q1 permission: a session that writes a file and runs ls completes unattended",
       %{ev: ev, dir: dir} do
    obs =
      observe(
        %{cwd: dir, model: "sonnet"},
        "Create a file named hello.txt containing the word hi, then run `ls` in the working directory. Reply done.",
        approve: :all
      )

    record(ev, "q1_write_and_ls", summarize(obs))

    assert obs.completed?, "Q1: turn did not complete: #{inspect(obs.terminal)}"
    assert File.exists?(Path.join(dir, "hello.txt")), "Q1: the file was not written"
    assert obs.denied == [], "Q1: requests denied: #{inspect(obs.denied)}"
  end

  test "Q1 permission: spawning a subagent records whether a request is raised and its tool name",
       %{ev: ev, dir: dir} do
    obs =
      observe(
        %{cwd: dir, model: "sonnet"},
        "Use the Agent tool to spawn a subagent that replies ok. If the tool is refused, say refused.",
        approve: {:deny_tools, ~w(Agent Task ScheduleWakeup Monitor)}
      )

    record(ev, "q1_subagent", summarize(obs))
    assert obs.completed?, "Q1: turn did not complete: #{inspect(obs.terminal)}"
  end

  # -- Q2: skill invocation ---------------------------------------------------------

  test "Q2 skill: a project skill is invoked through the harness session", %{ev: ev, dir: dir} do
    skill_dir = Path.join([dir, ".claude", "skills", "obs-marker"])
    File.mkdir_p!(skill_dir)

    File.write!(Path.join(skill_dir, "SKILL.md"), """
    ---
    name: obs-marker
    description: Writes a marker file. Use when the user invokes /obs-marker.
    ---

    Write the file `skill-marker.txt` in the working directory containing exactly `skill-ran`. Then reply done.
    """)

    obs = observe(%{cwd: dir, model: "sonnet"}, "/obs-marker", approve: :all)
    record(ev, "q2_skill", summarize(obs))

    assert obs.completed?, "Q2: turn did not complete: #{inspect(obs.terminal)}"

    assert File.exists?(Path.join(dir, "skill-marker.txt")),
           "Q2: skill did not run (no marker). Slash commands in the prompt are not invoked."
  end

  # -- Q3: usage, cost, model ids ---------------------------------------------------

  test "Q3 usage: records usage keys, cost_usd presence and accepted model ids", %{
    ev: ev,
    dir: dir
  } do
    models =
      for model <- ["opus", "sonnet"], into: %{} do
        obs = observe(%{cwd: dir, model: model}, "Reply with the single word ok.", approve: :all)
        usage = obs.events |> Enum.filter(&(&1.type == :usage)) |> Enum.map(& &1.payload)

        {model,
         %{
           "accepted" => obs.start_error == nil and obs.completed?,
           "start_error" => obs.start_error && inspect(obs.start_error),
           "ready_payload" => obs.ready,
           "usage_keys" => usage |> Enum.flat_map(&Map.keys/1) |> Enum.uniq() |> Enum.sort(),
           "usage_samples" => Enum.take(usage, -2),
           "cost_usd_present" => Enum.any?(usage, &Map.has_key?(&1, "cost_usd")),
           "event_types" => event_types(obs)
         }}
      end

    record(ev, "q3_usage_and_models", models)

    for {model, m} <- models do
      assert m["accepted"], "Q3: model #{model} was not accepted: #{inspect(m["start_error"])}"
      assert m["usage_keys"] != [], "Q3: no usage event for #{model}"
    end
  end

  # -- Q4: shell limits through the request env -------------------------------------

  test "Q4 shell limits: BASH_MAX_TIMEOUT_MS in the request env backgrounds a long command",
       %{ev: ev, dir: dir} do
    env = %{"BASH_DEFAULT_TIMEOUT_MS" => "11000", "BASH_MAX_TIMEOUT_MS" => "11000"}
    started = System.monotonic_time(:millisecond)

    obs =
      observe(
        %{cwd: dir, model: "sonnet", env: env, env_mode: :overlay},
        "Run `sleep 20; echo finished` with the Bash tool and report its exact output.",
        approve: :all
      )

    elapsed = System.monotonic_time(:millisecond) - started
    results = tool_results(obs)

    marker? =
      Enum.any?(results, fn r -> match?({:ok, _}, BackgroundMarker.parse(r["output"] || "")) end)

    # Observed: the limit takes effect either as a background marker or as a killed command
    # ("Command timed out after 11s", exit 143); which one varies between runs.
    timed_out? = Enum.any?(results, &String.contains?(&1["output"] || "", "timed out after 11s"))

    record(ev, "q4_shell_limits", %{
      "timed_out_after_11s" => timed_out?,
      "elapsed_ms" => elapsed,
      "background_marker_seen" => marker?,
      "results" => Enum.map(results, &Map.take(&1, ["call_id", "output", "is_error"])),
      "summary" => summarize(obs)
    })

    assert obs.completed?, "Q4: turn did not complete: #{inspect(obs.terminal)}"

    assert marker? or timed_out?,
           "Q4: neither a background marker nor an 11 s timeout; BASH_MAX_TIMEOUT_MS in the request env was not honoured"
  end

  # -- Q5: tool call / result shape and stderr --------------------------------------

  test "Q5 tool shape: tool_call and tool_result for ls carry name, command and output; stderr arrives",
       %{ev: ev, dir: dir} do
    File.write!(Path.join(dir, "probe.txt"), "x")

    obs =
      observe(
        %{cwd: dir, model: "sonnet"},
        "Run `ls` with the Bash tool and tell me the file names.",
        approve: :all
      )

    calls = Enum.filter(obs.events, &(&1.type == :tool_call))
    results = Enum.filter(obs.events, &(&1.type == :tool_result))

    stderr =
      Enum.filter(obs.events, &(&1.type == :provider_event and &1.payload["stream"] == "stderr"))

    record(ev, "q5_tool_shape", %{
      "tool_call_payloads" => Enum.map(calls, & &1.payload),
      "tool_result_payloads" => Enum.map(results, & &1.payload),
      "stderr_event_count" => length(stderr),
      "stderr_samples" => stderr |> Enum.take(3) |> Enum.map(& &1.payload),
      "summary" => summarize(obs)
    })

    assert obs.completed?, "Q5: turn did not complete: #{inspect(obs.terminal)}"
    assert calls != [], "Q5: no tool_call event"
    assert results != [], "Q5: no tool_result event"

    # The command is not on the tool_call itself (rawInput arrives empty); it comes with a
    # later tool_call_update. Observed on claude-agent-acp 0.70.0; the translator must merge.
    assert Enum.any?(calls ++ results, &(get_in(&1.payload, ["rawInput", "command"]) == "ls")),
           "Q5: command `ls` absent from tool_call and tool_result updates"

    assert Enum.any?(calls, &(get_in(&1.payload, ["_meta", "claudeCode", "toolName"]) == "Bash")),
           "Q5: tool name not carried in _meta.claudeCode.toolName"

    assert Enum.any?(results, &(inspect(&1.payload) =~ "probe.txt")),
           "Q5: ls output absent from tool_result"
  end

  # -- Q6: is a shell command's input available when permission is requested? (071) -----

  test "Q6 shell input at permission time: the approval request's tool_call, and the later update",
       %{ev: ev, dir: dir} do
    obs =
      observe(
        %{cwd: dir, model: "sonnet"},
        # Not `echo`/`ls`: read-only shell commands are auto-allowed by the CLI and raise no
        # permission request (observed, feature 071), so only a mutating command is probed.
        "Run `touch q6.txt` with the Bash tool and tell me when it is done.",
        approve: :all
      )

    # The permission request is the only moment the orchestrator can see a command before it
    # runs. Whether `rawInput.command` is on it is exactly what this probe records.
    requests = Enum.reverse(obs.approvals)

    execute =
      Enum.find(requests, &(get_in(&1, ["tool_call", "kind"]) == "execute")) ||
        List.first(requests)

    tool_call = execute && execute["tool_call"]

    command_on_request? =
      is_map(tool_call) and is_binary(get_in(tool_call, ["rawInput", "command"]))

    # The same call's later updates: does any carry the command (Q5: they do, after the fact)?
    call_id = is_map(tool_call) && tool_call["toolCallId"]

    update_with_command =
      for e <- obs.events,
          e.type in [:tool_call, :tool_result],
          e.payload["toolCallId"] == call_id or is_nil(call_id),
          cmd = get_in(e.payload, ["rawInput", "command"]),
          is_binary(cmd),
          do: %{"event" => to_string(e.type), "status" => e.payload["status"], "command" => cmd}

    record(ev, "q6", %{
      "approval_request_count" => length(requests),
      "request_tool_call" =>
        tool_call && Map.take(tool_call, ["rawInput", "title", "kind", "toolCallId"]),
      "raw_input_command_on_request" => command_on_request?,
      "later_update_carried_command" => update_with_command != [],
      "later_updates" => Enum.take(update_with_command, 3),
      "summary" => summarize(obs)
    })

    assert obs.completed?, "Q6: turn did not complete: #{inspect(obs.terminal)}"
    assert requests != [], "Q6: no approval request was raised for the Bash command"
  end

  # -- Q7: can a message reach the model mid-turn? (071) -----------------------------------

  test "Q7 mid-turn message: Session.steer during a running command", %{ev: ev, dir: dir} do
    steer = fn sid ->
      Session.steer(sid, "reply STEERED when you can")
    end

    obs =
      observe(
        %{cwd: dir, model: "sonnet"},
        "Run `sleep 20; echo done` in the foreground with the Bash tool, then reply FINISHED.",
        approve: :all,
        on_first_tool_call: steer
      )

    text =
      obs.events
      |> Enum.filter(&(&1.type == :output_text_delta))
      |> Enum.map_join(&(&1.payload["text"] || ""))

    record(ev, "q7", %{
      "steer_result" => inspect(obs.steer),
      "steer_accepted" => match?({:ok, _}, obs.steer),
      "steered_text_in_output" => String.contains?(text, "STEERED"),
      "final_text" => String.slice(text, -300, 300),
      "summary" => summarize(obs)
    })

    assert obs.steer != nil, "Q7: the Bash tool_call was never seen, so steer was not tried"
  end

  # -- harness driving --------------------------------------------------------------

  # Runs one session in a task so the task is the session owner (as PhaseSession will do):
  # start, one turn, answer approvals, stop on the turn's terminal event, close.
  defp observe(request, prompt, opts) do
    task = Task.async(fn -> drive(request, prompt, opts) end)

    case Task.yield(task, @turn_ms + 30_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, obs} -> obs
      _ -> flunk("observation task did not finish within #{@turn_ms} ms")
    end
  end

  defp drive(request, prompt, opts) do
    base = %{
      events: [],
      approvals: [],
      denied: [],
      completed?: false,
      terminal: nil,
      ready: nil,
      start_error: nil,
      steer: nil
    }

    request = Map.merge(%{approval_timeout_ms: 30_000}, request)

    case Session.start(:claude, request, owner: self()) do
      {:error, reason} ->
        %{base | start_error: reason}

      {:ok, sid} ->
        try do
          {:ok, _turn} = Session.send_message(sid, prompt)
          {:ok, stream} = Session.stream(sid)
          deadline = System.monotonic_time(:millisecond) + @turn_ms

          Enum.reduce_while(stream, base, fn event, acc ->
            acc = %{acc | events: [event | acc.events]}
            acc = if event.type == :session_ready, do: %{acc | ready: event.payload}, else: acc
            acc = answer(sid, event, acc, opts[:approve])
            acc = steer_once(sid, event, acc, opts[:on_first_tool_call])

            cond do
              event.type == :turn_completed ->
                {:halt, %{acc | completed?: true, terminal: event.type}}

              event.type in [
                :turn_failed,
                :turn_interrupted,
                :session_failed,
                :session_cancelled,
                :session_closed
              ] ->
                {:halt, %{acc | terminal: {event.type, event.payload}}}

              System.monotonic_time(:millisecond) > deadline ->
                {:halt, %{acc | terminal: :timeout}}

              true ->
                {:cont, acc}
            end
          end)
          |> then(&%{&1 | events: Enum.reverse(&1.events)})
        after
          Session.close(sid)
        end
    end
  end

  defp answer(sid, %{type: :approval_requested} = event, acc, policy) do
    tool = tool_name(event.payload["tool_call"])
    decision = decide(policy, tool)

    :ok =
      Session.respond_approval(sid, event.request_id, %{decision: decision, scope: :once})

    entry = %{
      "tool" => tool,
      "decision" => to_string(decision),
      "tool_call" => event.payload["tool_call"]
    }

    acc = %{acc | approvals: [entry | acc.approvals]}
    if decision == :deny, do: %{acc | denied: [tool | acc.denied]}, else: acc
  end

  defp answer(_sid, _event, acc, _policy), do: acc

  # Q7 (071): run `fun` once, on the first tool call, and keep what it returns.
  defp steer_once(sid, %{type: :tool_call}, %{steer: nil} = acc, fun) when is_function(fun, 1),
    do: %{acc | steer: fun.(sid)}

  defp steer_once(_sid, _event, acc, _fun), do: acc

  defp decide(:all, _tool), do: :approve
  defp decide({:deny_tools, names}, tool), do: if(tool in names, do: :deny, else: :approve)

  # The tool name source is itself an observation (research R4): `_meta.claudeCode.toolName`,
  # else `title`, else `kind`. The raw tool_call is recorded in the evidence either way.
  defp tool_name(%{} = tc) do
    get_in(tc, ["_meta", "claudeCode", "toolName"]) || tc["title"] || tc["kind"] || "unknown"
  end

  defp tool_name(_), do: "unknown"

  defp tool_results(obs) do
    for e <- obs.events,
        e.type == :tool_result,
        e.payload["status"] in ["completed", "failed", nil] do
      p = e.payload

      %{
        "call_id" => p["toolCallId"],
        "output" => flatten_output(p),
        "is_error" => p["status"] == "failed"
      }
    end
  end

  defp flatten_output(p) do
    text =
      for %{"content" => %{"text" => t}} <- List.wrap(p["content"]), is_binary(t), do: t

    raw = if is_binary(p["rawOutput"]), do: [p["rawOutput"]], else: []
    Enum.join(text ++ raw, "\n")
  end

  defp event_types(obs), do: obs.events |> Enum.map(&to_string(&1.type)) |> Enum.frequencies()

  defp summarize(obs) do
    %{
      "completed" => obs.completed?,
      "terminal" => inspect(obs.terminal),
      "start_error" => obs.start_error && inspect(obs.start_error),
      "ready_payload" => obs.ready,
      "event_types" => event_types(obs),
      "approval_requests" => Enum.reverse(obs.approvals),
      "denied" => obs.denied,
      "final_text" =>
        obs.events
        |> Enum.filter(&(&1.type == :output_text_delta))
        |> Enum.map_join(&(&1.payload["text"] || ""))
        |> String.slice(-500, 500)
    }
  end

  defp record(ev, key, value), do: Agent.update(ev, &Map.put(&1, key, value))

  defp pin do
    lock = File.read!(Path.expand("../../mix.lock", __DIR__))

    case Regex.run(~r/"jido_harness": \{:git, "[^"]+", "([0-9a-f]{40})"/, lock) do
      [_, sha] -> sha
      _ -> "unknown"
    end
  end

  defp cmd_version(bin) do
    case System.cmd(bin, ["--version"], stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      {out, code} -> "exit #{code}: #{String.slice(out, 0, 200)}"
    end
  rescue
    _ -> "not found"
  end
end
