defmodule Autonomous.FakeAcp do
  @moduledoc """
  Hermetic stand-in for `claude-agent-acp` (feature 065, `contracts/fake-acp-agent.md`).
  `configure/1` writes a scenario file and points `config :jido_harness, :provider_config`
  for `:claude` (and `:opencode`, the stub harness's provider) at `fake_acp_agent.py`; `received/0` returns what each launched session
  received; `scenario/1` builds the named scenarios that replace the old SDK frame fakes.
  """

  @agent Path.expand("fake_acp/fake_acp_agent.py", __DIR__)
  @dir_key :autonomous_fake_acp_dir

  @doc "Path of the fake agent executable."
  def agent_path, do: @agent

  @doc """
  Install `scenario` (a map with `:sessions`, or a list of session maps) as the
  `:claude` provider. Returns the scenario file path.
  """
  def configure(scenario) when is_list(scenario), do: configure(%{sessions: scenario})

  def configure(%{sessions: _} = scenario) do
    reset()

    dir =
      Path.join(System.tmp_dir!(), "fake-acp-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    file = Path.join(dir, "scenario.json")
    File.write!(file, Jason.encode!(scenario))

    Application.put_env(:autonomous, @dir_key, dir)

    # Two providers share one scenario (sessions are consumed in launch order whichever
    # provider starts them): `:claude` for the default harness, `:opencode` for the test-only
    # `stub` harness (`test/support/harnesses/stub.json`, feature 066).
    config = fn key ->
      %{
        acp_path: @agent,
        env: %{"AUTONOMOUS_FAKE_ACP_SCENARIO" => file, key => "fake-key-for-tests"}
      }
    end

    Application.put_env(:jido_harness, :provider_config, %{
      claude: config.("ANTHROPIC_API_KEY"),
      opencode: config.("OPENCODE_API_KEY")
    })

    file
  end

  @doc "Remove the scenario files and the provider override."
  def reset do
    case Application.get_env(:autonomous, @dir_key) do
      nil -> :ok
      dir -> File.rm_rf(dir)
    end

    Application.delete_env(:autonomous, @dir_key)
    Application.delete_env(:jido_harness, :provider_config)
    :ok
  end

  @doc "Per-session records written by the fake agent (`[]` before any session ran)."
  def received do
    with dir when is_binary(dir) <- Application.get_env(:autonomous, @dir_key),
         {:ok, body} <- File.read(Path.join(dir, "scenario.json.received.json")),
         {:ok, list} <- Jason.decode(body) do
      list
    else
      _ -> []
    end
  end

  @doc "The prompt of every launched session, in launch order."
  def prompts, do: Enum.map(received(), & &1["prompt"])

  @doc "The prompt of the last launched session (`nil` before any)."
  def last_prompt, do: List.last(prompts())

  @doc "The env the last launched session received (`%{}` before any)."
  def last_env do
    case List.last(received()) do
      %{"env" => env} when is_map(env) -> env
      _ -> %{}
    end
  end

  @doc "Install the named scenario `name` (see `scenario/2`) as the `:claude` provider."
  def use(name, opts \\ []), do: configure(scenario(name, opts))

  @doc "Named scenario (a map for `configure/1`)."
  def scenario(name, opts \\ [])

  def scenario(:default, _opts) do
    session([%{text: "done"}, %{usage: %{cost: 0.01}}])
  end

  # A Bash command the CLI moved to the background at its cap, never read back. `:command`
  # is what the gate reports as stranded.
  def scenario(:backgrounded, opts) do
    command = Keyword.get(opts, :command, "sleep 60")

    session([
      %{tool_call: %{id: "bg-1", name: "Bash", kind: "execute", input: %{command: command}}},
      %{
        tool_result: %{
          id: "bg-1",
          status: "completed",
          output:
            "Command did not complete within its 600s timeout and was moved to the background (ID: bgx1). " <>
              "Output is being written to: /tmp/bgx1.output"
        }
      },
      %{text: "Waiting for the e2e run."}
    ])
  end

  # One matched call/result pair, then a call that never returns: the shape of a model that
  # ended its turn "waiting on agents" (the incomplete-session gate).
  def scenario(:stranded, _opts) do
    session([
      %{tool_call: %{id: "call-1", name: "Read", kind: "read", input: %{file_path: "x"}}},
      %{tool_result: %{id: "call-1", status: "completed", output: "ok"}},
      %{tool_call: %{id: "call-2", name: "Task", kind: "other", input: %{}}},
      %{text: "Waiting on agents before filling plan.md."}
    ])
  end

  def scenario(:untrusted, _opts) do
    session(
      [%{text: "done"}],
      stderr: ["this workspace has not been trusted: projects[\"/work/tree\"] permissions.allow"]
    )
  end

  def scenario(:died_at_start, _opts) do
    session([], exit_before_init: true, stderr: ["fatal: could not start"])
  end

  def scenario(:died_mid, _opts) do
    session([%{text: "starting"}, %{text: "more"}], exit_after_steps: 1)
  end

  def scenario(:stall, _opts), do: session([%{text: "starting"}], stall: true)

  # Feature 071: a Bash call whose input arrives on the update and whose result never does,
  # then the session stalls until the deadline cuts it. `:before` steps run first (e.g. a
  # `write_file` draft), `:command` is the running command.
  def scenario(:running_call, opts) do
    command = Keyword.get(opts, :command, "sleep 600")
    before = Keyword.get(opts, :before, [])

    session(
      before ++
        [
          %{tool_call: %{id: "run-1", name: "Bash", kind: "execute", input: %{command: command}}}
        ],
      stall: true
    )
  end

  def scenario(:priced_tokens, _opts) do
    session([
      %{text: "done"},
      %{
        usage: %{
          inputTokens: 1000,
          outputTokens: 500,
          cacheReadInputTokens: 2000,
          cacheCreationInputTokens: 300
        }
      }
    ])
  end

  def scenario(:reported_cost, _opts) do
    session([%{text: "done"}, %{usage: %{cost: 0.42}}])
  end

  defp session(steps, extra \\ []) do
    base = %{steps: steps, stop_reason: "end_turn"}
    %{sessions: [Enum.into(extra, base)]}
  end
end
