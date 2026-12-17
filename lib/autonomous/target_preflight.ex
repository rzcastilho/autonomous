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

  alias Autonomous.{HarnessCatalog, HarnessDescription, HarnessRoute}

  @template_marker "AUTONOMOUS_TEMPLATE"
  # The Spec Kit `bug` extension's commands, by the bugfix phase that runs each (feature 070).
  @bug_commands [assess: "bug-assess", fix: "bug-fix", test: "bug-test"]

  @doc """
  Preflight a target `repo`. Returns `:ok` or `{:error, problems}`.

  Checks the integration directory of every harness in `:harnesses` (names; default: the
  built-in default harness; feature 066 — `.claude/skills` for Claude Code) is present, that the
  constitution has been customized (template marker gone) and is non-empty, and — unless
  `check_git: false` — that the constitution is committed (git-tracked).
  `check_remote:` additionally requires a push remote. Nothing under `.claude/`
  other than the skills directory is read, and a harness no route names is not required.

  `workflow: :bugfix` (070) also requires the three bug skills in the skills directory of the
  harness routed to each of assess, fix and test (`:bugfix_harnesses`, `%{phase => name}`;
  default: every harness in `:harnesses`). Missing ones give one
  `{:bugfix_skills_missing, harness, dir, names}` per harness.
  """
  @spec verify(Path.t(), keyword()) :: :ok | {:error, [term()]}
  def verify(repo, opts \\ []) do
    # 039: `:profile` is gone — passing it is a programmer error (raises).
    opts =
      Keyword.validate!(opts,
        check_git: true,
        check_remote: false,
        harnesses: nil,
        workflow: :sdd,
        bugfix_harnesses: nil
      )

    harnesses = Keyword.get(opts, :harnesses) || [HarnessCatalog.default_name()]

    problems =
      []
      |> require_integration(repo, harnesses)
      |> require_bug_skills(
        repo,
        harnesses,
        Keyword.fetch!(opts, :workflow),
        opts[:bugfix_harnesses]
      )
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

  defp require_bug_skills(problems, repo, harnesses, :bugfix, routes) do
    wanted =
      for {phase, command} <- @bug_commands,
          harness <- if(routes, do: [Map.fetch!(routes, phase)], else: harnesses),
          do: {harness, command}

    wanted
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.reduce(problems, fn {harness, commands}, acc ->
      description = HarnessCatalog.fetch!(harness)
      dir = description.integration.dir

      missing =
        for command <- commands,
            skill = HarnessDescription.skill_dir(description, command),
            not File.dir?(Path.join([repo, dir, skill])),
            do: skill

      if missing == [],
        do: acc,
        else: [{:bugfix_skills_missing, harness, dir, missing} | acc]
    end)
  end

  defp require_bug_skills(problems, _repo, _harnesses, _workflow, _routes), do: problems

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
