defmodule Autonomous.PublishAuth do
  @moduledoc """
  Publishing credentials (feature 048): the host SSH agent for `git push`, the
  host `gh` login for `gh pr create`, `GH_TOKEN` as the fallback.

  The four variables (`SSH_AUTH_SOCK`, `GH_CONFIG_DIR`, `GH_TOKEN`,
  `GITHUB_TOKEN`) are captured at VM boot by `config/runtime.exs` and removed
  from the OS environment, so no agent session inherits them. Only the
  orchestrator's own `git`/`gh` calls get them back, through `command_env/3`.

  Decisions are pure (`assess/1`, `push_mode/1`, `command_env/3`) and take
  facts as data; `facts/1` is the one impure boundary and runs local probes
  only — no network.
  """

  @names ~w(SSH_AUTH_SOCK GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN)

  @type publish_env :: %{optional(String.t()) => String.t() | nil}
  @type agent :: :absent | :unreachable | {:keys, non_neg_integer()}
  @type login :: :present | :keyring_only | :absent
  @type facts :: %{
          agent: agent(),
          token?: boolean(),
          login: login(),
          remote_scheme: :ssh | :https | :other
        }
  @type push_mode :: :ssh | :https_token | :unavailable
  @type problem ::
          {:publish_credential_missing, :push | :pr,
           :no_agent
           | :agent_no_keys
           | :agent_unreachable
           | :https_remote_no_token
           | :no_login
           | :keyring_only}

  @doc "The variables captured at boot, `nil` for each one that was unset or empty."
  @spec publish_env() :: publish_env()
  def publish_env do
    captured = Application.get_env(:autonomous, :publish_env, %{})
    Map.new(@names, &{&1, Map.get(captured, &1)})
  end

  # --- pure decisions ---------------------------------------------------------

  @doc """
  How the orchestrator pushes (research R5). A usable agent key with an SSH
  remote wins; otherwise a token rewrites SSH to HTTPS; an HTTPS remote needs
  the token; a non-network remote (local path) needs nothing.
  """
  @spec push_mode(facts()) :: push_mode()
  def push_mode(%{remote_scheme: :other}), do: :ssh
  def push_mode(%{remote_scheme: :ssh, agent: {:keys, n}}) when n >= 1, do: :ssh
  def push_mode(%{token?: true}), do: :https_token
  def push_mode(_facts), do: :unavailable

  @doc "Every missing credential, push first; `:ok` when both publish steps can run."
  @spec assess(facts()) :: :ok | {:error, [problem()]}
  def assess(facts) do
    case push_problems(facts) ++ pr_problems(facts) do
      [] -> :ok
      problems -> {:error, problems}
    end
  end

  defp push_problems(facts) do
    case push_mode(facts) do
      :unavailable -> [{:publish_credential_missing, :push, push_cause(facts)}]
      _ -> []
    end
  end

  defp push_cause(%{remote_scheme: :https}), do: :https_remote_no_token
  defp push_cause(%{agent: :unreachable}), do: :agent_unreachable
  defp push_cause(%{agent: {:keys, _}}), do: :agent_no_keys
  defp push_cause(_facts), do: :no_agent

  defp pr_problems(%{token?: true}), do: []
  defp pr_problems(%{login: :present}), do: []

  defp pr_problems(%{login: :keyring_only}),
    do: [{:publish_credential_missing, :pr, :keyring_only}]

  defp pr_problems(_facts), do: [{:publish_credential_missing, :pr, :no_login}]

  @doc """
  `{extra_git_args, env}` for one orchestrator invocation. `extra_git_args` go
  right after `-C <repo>`; `env` is passed to `System.cmd/3` and is the only way
  these values reach a child process.
  """
  @spec command_env(publish_env(), :git | :gh, push_mode() | term()) ::
          {[String.t()], [{String.t(), String.t()}]}
  def command_env(publish, :git, :https_token) do
    args = [
      "-c",
      "url.https://github.com/.pushInsteadOf=git@github.com:",
      "-c",
      "credential.helper=",
      "-c",
      "credential.https://github.com.helper=!gh auth git-credential"
    ]

    {args, present([{"GH_TOKEN", token(publish)}, {"GIT_TERMINAL_PROMPT", "0"}])}
  end

  def command_env(publish, :git, _mode) do
    env =
      present([
        {"SSH_AUTH_SOCK", publish["SSH_AUTH_SOCK"]},
        {"GIT_SSH_COMMAND", "ssh -o BatchMode=yes"},
        {"GIT_TERMINAL_PROMPT", "0"}
      ])

    {[], env}
  end

  def command_env(publish, :gh, _mode) do
    env =
      present([
        {"GH_CONFIG_DIR", publish["GH_CONFIG_DIR"]},
        {"GH_TOKEN", token(publish)},
        {"GH_PROMPT_DISABLED", "1"},
        {"GH_NO_UPDATE_NOTIFIER", "1"},
        {"GH_SPINNER_DISABLED", "1"}
      ])

    {[], env}
  end

  defp token(publish), do: publish["GH_TOKEN"] || publish["GITHUB_TOKEN"]

  defp present(pairs), do: Enum.reject(pairs, fn {_name, value} -> is_nil(value) end)

  # --- impure boundary --------------------------------------------------------

  @doc """
  Gather the facts the decisions need, locally. `opts`: `:repo` (default
  `Config.repo/0`), `:remote` (default `Config.pr_remote/0`) and the test seams
  `:publish_env`, `:cmd` (`(exe, args, opts) -> {output, exit_code}`),
  `:socket?` (`(path) -> boolean`) and `:read_file` (`(path) -> {:ok, body} | error`).
  """
  @spec facts(keyword()) :: facts()
  def facts(opts \\ []) do
    publish = Keyword.get_lazy(opts, :publish_env, &publish_env/0)

    %{
      agent: agent(publish["SSH_AUTH_SOCK"], opts),
      token?: token(publish) != nil,
      login: login(publish["GH_CONFIG_DIR"], opts),
      remote_scheme: remote_scheme(opts)
    }
  end

  @doc """
  The push mode for one remote, from local facts only (no `gh` probe — the PR
  login is irrelevant to `git`).
  """
  @spec resolve_push_mode(Path.t(), String.t()) :: push_mode()
  def resolve_push_mode(repo, remote) do
    publish = publish_env()

    %{
      agent: agent(publish["SSH_AUTH_SOCK"], []),
      token?: token(publish) != nil,
      login: :absent,
      remote_scheme: remote_scheme(repo: repo, remote: remote)
    }
    |> push_mode()
  end

  @doc """
  `facts/1 |> assess/1`. `:publish_facts` app env (a facts map, or a
  zero-arity function returning one) replaces the probes — a test seam.
  """
  @spec preflight(Path.t(), String.t()) :: :ok | {:error, [problem()]}
  def preflight(repo, remote) do
    case Application.get_env(:autonomous, :publish_facts) do
      nil -> facts(repo: repo, remote: remote)
      fun when is_function(fun, 0) -> fun.()
      %{} = injected -> injected
    end
    |> assess()
  end

  @doc """
  `{name, value}` pairs for `CredentialMask`: the tokens captured at boot (no
  longer visible through `System.get_env/1`) and the host `gh` login token
  under the `GH_CONFIG_DIR` name. The login token is read once per VM
  (`gh auth token`, local) and cached; `:publish_login_token` app env
  overrides it for tests.
  """
  @spec mask_pairs() :: [{String.t(), String.t()}]
  def mask_pairs do
    publish = publish_env()

    present(
      for(name <- ["GH_TOKEN", "GITHUB_TOKEN"], do: {name, publish[name]}) ++
        [{"GH_CONFIG_DIR", login_token(publish["GH_CONFIG_DIR"])}]
    )
  end

  defp login_token(config_dir) do
    case Application.fetch_env(:autonomous, :publish_login_token) do
      {:ok, token} ->
        token

      :error ->
        key = {__MODULE__, :login_token}

        case :persistent_term.get(key, :unread) do
          :unread ->
            token = read_login_token(config_dir)
            :persistent_term.put(key, token)
            token

          token ->
            token
        end
    end
  end

  defp read_login_token(config_dir) do
    env = present([{"GH_CONFIG_DIR", config_dir}])

    case cmd("gh", ["auth", "token", "--hostname", "github.com"], env: env) do
      {out, 0} -> if String.trim(out) == "", do: nil, else: String.trim(out)
      _ -> nil
    end
  end

  defp agent(nil, _opts), do: :absent

  defp agent(sock, opts) do
    socket? = Keyword.get(opts, :socket?, &socket?/1)
    if socket?.(sock), do: probe_agent(sock, opts), else: :absent
  end

  defp socket?(path), do: match?({:ok, %File.Stat{type: :other}}, File.stat(path))

  defp probe_agent(sock, opts) do
    case run(opts, "ssh-add", ["-l"], env: [{"SSH_AUTH_SOCK", sock}]) do
      {out, 0} -> {:keys, out |> String.split("\n", trim: true) |> length()}
      {_out, 1} -> {:keys, 0}
      _ -> :unreachable
    end
  end

  defp login(config_dir, opts) do
    env = present([{"GH_CONFIG_DIR", config_dir}])

    case run(opts, "gh", ["auth", "token", "--hostname", "github.com"], env: env) do
      {_out, 0} -> :present
      _ -> if hosts_name_github?(config_dir, opts), do: :keyring_only, else: :absent
    end
  end

  defp hosts_name_github?(config_dir, opts) do
    read = Keyword.get(opts, :read_file, &File.read/1)

    path =
      case config_dir do
        nil ->
          base =
            System.get_env("XDG_CONFIG_HOME") || Path.join(System.user_home!(), ".config")

          Path.join([base, "gh", "hosts.yml"])

        dir ->
          Path.join(dir, "hosts.yml")
      end

    case read.(path) do
      {:ok, body} -> body =~ ~r/^github\.com:/m
      _ -> false
    end
  end

  defp remote_scheme(opts) do
    repo = Keyword.get_lazy(opts, :repo, &Autonomous.Config.repo/0)
    remote = Keyword.get_lazy(opts, :remote, &Autonomous.Config.pr_remote/0)

    case run(opts, "git", ["-C", repo, "remote", "get-url", remote], []) do
      {url, 0} -> scheme(String.trim(url))
      _ -> :other
    end
  end

  defp scheme("https://" <> _), do: :https
  defp scheme("http://" <> _), do: :https
  defp scheme("ssh://" <> _), do: :ssh
  defp scheme(url), do: if(url =~ ~r/^[\w.-]+@[\w.-]+:/, do: :ssh, else: :other)

  defp run(opts, exe, args, cmd_opts) do
    runner = Keyword.get(opts, :cmd, &cmd/3)
    runner.(exe, args, cmd_opts)
  end

  # A missing executable is a probe failure, not a crash.
  defp cmd(exe, args, opts) do
    System.cmd(exe, args, [stderr_to_stdout: true] ++ opts)
  rescue
    ErlangError -> {"", 127}
  end
end
