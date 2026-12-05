defmodule Autonomous.PullRequest do
  @moduledoc """
  Opens a GitHub pull request for a completed feature branch via the
  authenticated `gh` CLI.

  Used by the stacked sequential PR workflow: after a feature reaches `:done` and
  its branch is pushed, a PR is opened with `--head <feature branch>` and
  `--base <stack base>` (the previous feature's branch, or `pr_base` for the
  first). `gh` infers the repository from the target repo's `origin` remote, so
  it is run with `cd: repo`.

  Like all `Worktree` git, this is a direct `System.cmd` and therefore bypasses
  the target repo's PreToolUse scope-guard (which only gates agent-issued CLI
  actions inside the Claude run).

  The facade injects `open/2` as a `:publisher` seam so tests do not shell out to
  `gh`; `build_args/1` is pure and unit-tested for the argv.
  """

  @typedoc "PR spec: head branch, base branch, title, body."
  @type spec :: %{
          required(:head) => String.t(),
          required(:base) => String.t(),
          required(:title) => String.t(),
          required(:body) => String.t()
        }

  alias Autonomous.PublishAuth

  @typedoc "A `gh` runner: `(args, System.cmd opts) -> {output, exit_status}`."
  @type gh_runner :: ([String.t()], keyword() -> {String.t(), non_neg_integer()})

  @doc "Open a PR for `spec` in `repo` (its `origin` names the GitHub repository)."
  @spec open(Path.t(), spec()) :: {:ok, String.t()} | {:error, term()}
  def open(repo, %{} = spec), do: open(repo, spec, [])

  @doc """
  `open/2` with options (feature 062). `:gh` is a runner `(args, opts) -> {output, exit}`
  defaulting to `System.cmd("gh", args, opts)`: `init`'s publishing step passes it so a test
  stubs `gh` without touching `PATH`. The argv and the env are exactly those of `open/2`.
  """
  @spec open(Path.t(), spec(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def open(repo, %{} = spec, opts) when is_list(opts) do
    env = gh_env(PublishAuth.publish_env())
    runner = Keyword.get(opts, :gh) || (&default_gh/2)

    case runner.(build_args(spec), cd: repo, stderr_to_stdout: true, env: env) do
      {out, 0} -> {:ok, String.trim(out)}
      {out, code} -> {:error, {:gh_failed, code, String.trim(out)}}
    end
  end

  defp default_gh(args, opts), do: System.cmd("gh", args, opts)

  @doc """
  URLs of the open pull requests whose head is `branch` (feature 062, `init` pre-session step 3):
  `gh pr list --head <branch> --state open --json url,number --limit 10`, bounded by
  `Config.refresh_base_timeout_ms/0`. `:gh` is a runner as in `open/3`. A non-zero exit, a
  missing `gh` or unparsable output is `{:error, tail}` — never "no pull requests".
  """
  @spec open_from(Path.t(), String.t(), keyword()) :: {:ok, [String.t()]} | {:error, String.t()}
  def open_from(repo, branch, opts \\ []) do
    env = gh_env(PublishAuth.publish_env())
    runner = Keyword.get(opts, :gh) || (&bounded_gh/2)

    args = [
      "pr",
      "list",
      "--head",
      branch,
      "--state",
      "open",
      "--json",
      "url,number",
      "--limit",
      "10"
    ]

    case runner.(args, cd: repo, stderr_to_stdout: true, env: env) do
      {out, 0} -> parse_urls(out)
      {out, _code} -> {:error, tail(out)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp parse_urls(out) do
    with {:ok, list} when is_list(list) <- Jason.decode(out),
         urls when is_list(urls) <- Enum.map(list, &(is_map(&1) && &1["url"])),
         true <- Enum.all?(urls, &is_binary/1) do
      {:ok, urls}
    else
      _ -> {:error, "unreadable gh output: " <> tail(out)}
    end
  end

  defp bounded_gh(args, opts) do
    secs = max(div(Autonomous.Config.refresh_base_timeout_ms(), 1000), 1)
    System.cmd("timeout", ["-k", "2", Integer.to_string(secs), "gh" | args], opts)
  end

  defp tail(out), do: out |> String.trim() |> String.slice(-400, 400)

  @doc """
  Pure builder for the environment `gh` runs with (feature 048): the host login
  directory and token captured at boot — the only way they reach `gh`, since
  agent sessions never inherit them — plus the non-interactive switches.
  """
  @spec gh_env(PublishAuth.publish_env()) :: [{String.t(), String.t()}]
  def gh_env(publish_env) do
    {[], env} = PublishAuth.command_env(publish_env, :gh, nil)
    env
  end

  @doc "Pure builder for the `gh pr create` argv (excludes the `gh` program itself)."
  @spec build_args(spec()) :: [String.t()]
  def build_args(%{head: head, base: base, title: title, body: body}) do
    [
      "pr",
      "create",
      "--head",
      head,
      "--base",
      base,
      "--title",
      title,
      "--body",
      body
    ]
  end
end
