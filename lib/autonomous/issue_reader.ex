defmodule Autonomous.IssueReader do
  @moduledoc """
  The only module that knows the `gh` / GitHub GraphQL contract for issues
  (feature 051, `contracts/issue-reader.md`). Read-only: no mutation, no
  comments (FR-004, FR-019). Runs orchestrator-side with the boot-captured
  publishing login (`PullRequest.gh_env/1`) — never inside a session.

  Options (test seams): `:cmd` (`(exe, args, opts) -> {output, exit_code}`,
  default `System.cmd/3`), `:publish_env`, `:timeout_ms`, `:repo`.
  """

  alias Autonomous.{Config, CredentialMask, Issue, PullRequest, PublishAuth}

  @query """
  query($owner: String!, $name: String!, $number: Int!) {
    repository(owner: $owner, name: $name) {
      defaultBranchRef { name }
      issueOrPullRequest(number: $number) {
        __typename
        ... on Issue {
          number title body state url
          labels(first: 100) { nodes { name } }
        }
      }
    }
  }
  """

  @excerpt_bytes 500

  @doc "The GraphQL document sent to GitHub."
  @spec query() :: String.t()
  def query, do: @query

  @doc "Pure argv (without `gh`) for reading issue `n` of `target`."
  @spec build_args(Autonomous.IssueRef.repo(), pos_integer()) :: [String.t()]
  def build_args(%{host: host, owner: owner, repo: repo}, n) do
    [
      "api",
      "graphql",
      "--hostname",
      host,
      "-F",
      "owner=#{owner}",
      "-F",
      "name=#{repo}",
      "-F",
      "number=#{n}",
      "-f",
      "query=#{@query}"
    ]
  end

  @doc "Read issue `n` of `target` and the repository default branch with one call."
  @spec read(Autonomous.IssueRef.repo(), pos_integer(), keyword()) ::
          {:ok, Issue.t(), String.t()} | {:error, Issue.classify_error()}
  def read(target, n, opts \\ []) do
    with {:ok, out} <- run(build_args(target, n), opts),
         {:ok, json} <- decode(out) do
      Issue.classify(json, n)
    end
  end

  @doc "State of a pull request URL: `gh pr view <url> --json state`."
  @spec pr_state(String.t(), keyword()) ::
          {:ok, :open | :closed | :merged} | {:error, term()}
  def pr_state(pr_url, opts \\ []) do
    with {:ok, out} <- run(["pr", "view", pr_url, "--json", "state"], opts),
         {:ok, json} <- decode(out) do
      case json do
        %{"state" => "OPEN"} -> {:ok, :open}
        %{"state" => "CLOSED"} -> {:ok, :closed}
        %{"state" => "MERGED"} -> {:ok, :merged}
        %{"state" => s} -> {:error, {:unexpected_state, s}}
        _ -> {:error, {:unreadable, :bad_response}}
      end
    else
      {:error, {:unreadable, detail}} -> {:error, detail}
    end
  end

  defp run(args, opts) do
    cmd = Keyword.get(opts, :cmd, &spawn_gh/3)
    publish = Keyword.get_lazy(opts, :publish_env, &PublishAuth.publish_env/0)
    timeout = Keyword.get_lazy(opts, :timeout_ms, &Config.issue_read_timeout_ms/0)
    repo = Keyword.get_lazy(opts, :repo, &Config.repo/0)
    env = PullRequest.gh_env(publish)
    parent = self()

    task =
      Task.Supervisor.async_nolink(Autonomous.SessionSup, fn ->
        cmd.("gh", args, cd: repo, stderr_to_stdout: true, env: env, os_pid_to: parent)
      end)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {out, 0}} ->
        {:ok, out}

      {:ok, {out, code}} ->
        # `gh api graphql` exits 1 when the response carries `errors`, even with
        # `data` (e.g. NOT_FOUND). Keep the JSON so it can be classified.
        case decode_leading(out) do
          {:ok, %{"data" => _} = json} -> {:ok, Jason.encode!(json)}
          _ -> {:error, {:unreadable, {:gh_failed, code, excerpt(out, publish)}}}
        end

      {:exit, reason} ->
        {:error, {:unreadable, {:crash, reason}}}

      nil ->
        kill_child()
        {:error, {:unreadable, :timeout}}
    end
  end

  # Killing the Elixir task does not stop the OS process it started.
  defp kill_child do
    receive do
      {:gh_os_pid, pid} when is_integer(pid) ->
        System.cmd("kill", ["-KILL", Integer.to_string(pid)])
    after
      0 -> :ok
    end
  rescue
    _ -> :ok
  end

  # Default command runner: like `System.cmd/3`, but reports the OS pid to
  # `:os_pid_to` so a timed-out `gh` can be killed.
  defp spawn_gh(exe, args, opts) do
    path = System.find_executable(exe) || exe

    env =
      for {k, v} <- Keyword.get(opts, :env, []),
          do: {String.to_charlist(k), if(is_nil(v), do: false, else: String.to_charlist(v))}

    port =
      Port.open({:spawn_executable, path}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        :hide,
        args: args,
        cd: Keyword.fetch!(opts, :cd),
        env: env
      ])

    with {:os_pid, pid} <- Port.info(port, :os_pid),
         to when is_pid(to) <- opts[:os_pid_to] do
      send(to, {:gh_os_pid, pid})
    end

    collect(port, [])
  end

  defp collect(port, acc) do
    receive do
      {^port, {:data, data}} -> collect(port, [acc | data])
      {^port, {:exit_status, code}} -> {IO.iodata_to_binary(acc), code}
    end
  end

  # stdout and stderr share one stream: the JSON document comes first, any
  # `gh:` notice after it. Take the longest leading prefix that decodes.
  defp decode_leading(out) do
    case Jason.decode(out) do
      {:ok, json} ->
        {:ok, json}

      {:error, _} ->
        out
        |> :binary.matches("}")
        |> Enum.reverse()
        |> Enum.find_value(:error, fn {pos, _} ->
          case Jason.decode(binary_part(out, 0, pos + 1)) do
            {:ok, json} -> {:ok, json}
            _ -> nil
          end
        end)
    end
  end

  defp decode(out) do
    case decode_leading(out) do
      {:ok, json} -> {:ok, json}
      :error -> {:error, {:unreadable, :bad_response}}
    end
  end

  defp excerpt(out, publish) do
    pairs =
      CredentialMask.pairs() ++
        for(
          name <- ["GH_TOKEN", "GITHUB_TOKEN"],
          is_binary(publish[name]),
          do: {name, publish[name]}
        )

    # Mask the whole output first: truncating first could cut a token in half
    # so it no longer matches.
    trimmed = out |> String.trim() |> scrub() |> CredentialMask.mask(pairs)

    trimmed
    |> binary_part(0, min(@excerpt_bytes, byte_size(trimmed)))
    |> scrub()
  end

  defp scrub(bin) do
    if String.valid?(bin) or bin == "",
      do: bin,
      else: scrub(binary_part(bin, 0, byte_size(bin) - 1))
  end
end
