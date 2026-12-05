defmodule Autonomous.TargetPreflight do
  @moduledoc """
  Preflight a **target** Spec Kit repo.

  The orchestrator writes **nothing** into a target or its worktrees, and reads
  no pack file from it. A session needs none: every one runs
  `:bypass_permissions` with the tool set from `PhaseRequest`, and its shell
  timeouts travel in the launch env and an inline `--settings`. Whatever a
  target commits under `.claude/` (its own `settings.json`, hooks, a pack marker
  from an earlier release) is the target's own business and is never inspected.

  `verify/2` is the preflight: Spec Kit skills present, a real constitution
  (it fails while a template from an earlier release, marked
  `AUTONOMOUS_TEMPLATE`, is still in place, so a default constitution can never
  drive a run) that is committed, and optionally a push
  remote.
  """

  alias Autonomous.{HarnessCatalog, HarnessRoute}

  @template_marker "AUTONOMOUS_TEMPLATE"

  @doc """
  Preflight a target `repo`. Returns `:ok` or `{:error, problems}`.

  Checks the integration directory of every harness in `:harnesses` (names; default: the
  built-in default harness; feature 066 — `.claude/skills` for Claude Code) is present, that the
  constitution has been customized (template marker gone) and is non-empty, and — unless
  `check_git: false` — that the constitution is committed (git-tracked).
  `check_remote:` additionally requires a push remote. Nothing under `.claude/`
  other than the skills directory is read, and a harness no route names is not required.
  """
  @spec verify(Path.t(), keyword()) :: :ok | {:error, [term()]}
  def verify(repo, opts \\ []) do
    # 039: `:profile` is gone — passing it is a programmer error (raises).
    opts = Keyword.validate!(opts, check_git: true, check_remote: false, harnesses: nil)
    harnesses = Keyword.get(opts, :harnesses) || [HarnessCatalog.default_name()]

    problems =
      []
      |> require_integration(repo, harnesses)
      |> check_constitution(repo)
      |> check_committed(repo, Keyword.fetch!(opts, :check_git))
      |> check_remote(repo, Keyword.fetch!(opts, :check_remote))

    case problems do
      [] -> :ok
      _ -> {:error, Enum.reverse(problems)}
    end
  end

  # ---- checks -------------------------------------------------------------

  defp require_integration(problems, repo, harnesses) do
    harnesses
    |> HarnessRoute.integration_dirs()
    |> Enum.reduce(problems, fn {harness, dir, hint}, acc ->
      if File.dir?(Path.join(repo, dir)),
        do: acc,
        else: [{:harness_integration_missing, harness, dir, hint} | acc]
    end)
  end

  defp check_constitution(problems, repo) do
    path = Path.join(repo, ".specify/memory/constitution.md")

    case File.read(path) do
      {:error, _} ->
        [{:missing, ".specify/memory/constitution.md"} | problems]

      {:ok, content} ->
        cond do
          String.contains?(content, @template_marker) ->
            [
              {:default_constitution,
               "still carries the AUTONOMOUS_TEMPLATE marker — write a real constitution"}
              | problems
            ]

          String.trim(content) == "" ->
            [{:empty_constitution, path} | problems]

          true ->
            problems
        end
    end
  end

  defp check_committed(problems, _repo, false), do: problems

  defp check_committed(problems, repo, true) do
    rel = ".specify/memory/constitution.md"

    case System.cmd("git", ["-C", repo, "ls-files", "--error-unmatch", rel],
           stderr_to_stdout: true
         ) do
      {_, 0} -> problems
      {_, _} -> [{:uncommitted, rel} | problems]
    end
  end

  # `check_remote:` — `false` (default) skips; `true` checks the configured
  # `pr_remote`; a string checks that named remote. Used by the PR workflow's
  # preflight so a run cannot start without a push target.
  defp check_remote(problems, _repo, false), do: problems

  defp check_remote(problems, repo, true),
    do: check_remote(problems, repo, Autonomous.Config.pr_remote())

  defp check_remote(problems, repo, remote) when is_binary(remote) do
    case System.cmd("git", ["-C", repo, "remote", "get-url", remote], stderr_to_stdout: true) do
      {_, 0} -> problems
      {_, _} -> [{:no_remote, remote} | problems]
    end
  end
end
