defmodule Autonomous.Init.Prepare do
  @moduledoc """
  Container-side preparation of an `init` run (feature 061,
  `contracts/init-session.md`): fetch the base, fork the dedicated branch
  `autonomous-init` from the fetched sha into its own worktree, and record the
  result in `prepare.json`.

  Only git ref and object queries touch the target (FR-005). The operator's
  checkout, its current branch and its local base ref are never touched
  (FR-015): the branch is created from the fetched sha through a separate
  worktree. No scaffold assertion — an `init` target needs no Spec Kit tree.
  """

  alias Autonomous.{Config, HarnessCatalog, HarnessReadiness, Layout, PublishAuth, PullRequest}
  alias Autonomous.Init.Files
  alias Autonomous.Worktree

  @branch "autonomous-init"

  @type prepare_record :: %{required(String.t()) => term()}

  @doc "The dedicated branch name."
  @spec branch() :: String.t()
  def branch, do: @branch

  @doc "Worktree path `<autonomous_root>/worktrees/<segment>/init`."
  @spec worktree_path(String.t(), String.t()) :: Path.t()
  def worktree_path(autonomous_root, segment),
    do: Path.join(Layout.worktree_root(autonomous_root, segment), "init")

  @doc """
  Prepare the run. Input: `%{repo, segment, state_dir}` plus optional
  `:autonomous_root`, `:remote` and `:base` (defaults from `Config`). Returns
  the `PrepareRecord` (data-model.md) as a string-keyed map.
  """
  @spec run(map()) :: {:ok, prepare_record()} | {:error, term()}
  def run(%{repo: repo, segment: segment, state_dir: state_dir} = input) do
    remote = Map.get_lazy(input, :remote, &Config.pr_remote/0)
    base = Map.get_lazy(input, :base, &Config.pr_base/0)
    root = Map.get_lazy(input, :autonomous_root, &Config.autonomous_root/0)
    worktree = worktree_path(root, segment)

    gh = Map.get(input, :gh) || Application.get_env(:autonomous, :init_gh)

    # Feature 062 steps 0, 3 and 4 (contracts/init-preflight.md): publishing credential before
    # anything else (then 066's step 0b, the harness), then an open pull request and a remote branch, all before any ref is written.
    with :ok <- check_credentials(repo, remote),
         :ok <- check_harness(Map.get(input, :harness), Map.get(input, :readiness)),
         {:ok, base_ref, fork} <- fetch(base, repo, remote),
         :ok <- refuse_remote_file(repo, base_ref),
         :ok <- refuse_open_pull_request(repo, remote, gh),
         :ok <- refuse_remote_branch(repo, remote, base),
         :ok <- refuse_leftover_branch(repo),
         :ok <- refuse_leftover_worktree(repo, worktree),
         :ok <- add_worktree(repo, worktree, fork) do
      record = %{
        "version" => 1,
        "repo" => repo,
        "segment" => segment,
        "remote" => remote,
        "base" => base,
        "base_ref" => base_ref,
        "fork" => fork,
        "branch" => @branch,
        "worktree" => worktree
      }

      case Files.write_json(Path.join(state_dir, "prepare.json"), record) do
        :ok -> {:ok, record}
        {:error, reason} -> {:error, {:init_state_write, reason}}
      end
    end
  end

  defp check_credentials(repo, remote) do
    case PublishAuth.preflight(repo, remote) do
      :ok -> :ok
      {:error, problems} -> {:error, {:init_publish_credential, problems}}
    end
  end

  # Step 0b (feature 066, FR-008): the harness the init session will run on must be installed and
  # hold usable credentials. Runs before the fetch; sends no prompt. `readiness` is a test seam.
  defp check_harness(harness, readiness) do
    check = readiness || (&HarnessReadiness.check/1)

    case check.(harness || HarnessCatalog.default_name()) do
      :ok -> :ok
      {:error, problem} -> {:error, {:init_harness_unready, problem}}
    end
  end

  # Step 3. A failed lookup refuses; it never assumes "no pull request" (FR-013).
  defp refuse_open_pull_request(repo, remote, gh) do
    case PullRequest.open_from(repo, @branch, gh: gh) do
      {:ok, []} -> :ok
      {:ok, urls} -> {:error, {:init_pr_open, urls}}
      {:error, tail} -> {:error, {:init_lookup_failed, remote, :pull_request, tail}}
    end
  end

  # Step 4. A remote branch with no open pull request (step 3 ran first, FR-020).
  defp refuse_remote_branch(repo, remote, base) do
    case Worktree.remote_branch?(repo, remote, @branch) do
      false ->
        :ok

      true ->
        {:error,
         {:init_leftover, :remote_branch,
          %{ref: "#{remote}/#{@branch}", remote: remote, repo: repo, base: base}}}

      {:error, tail} ->
        {:error, {:init_lookup_failed, remote, :remote_branch, tail}}
    end
  end

  # Refusals, in the order of contracts/init-session.md. Each one runs before anything is
  # created, and none reads a target file: only git ref/object queries (FR-005).
  defp fetch(base, repo, remote) do
    case Worktree.fetch_base(base, repo: repo, remote: remote) do
      {:ok, _base_ref, _fork} = ok -> ok
      {:error, {:fetch_failed, remote, tail}} -> {:error, {:init_fetch_failed, remote, tail}}
      {:error, {:base_missing, remote_ref}} -> {:error, {:init_base_missing, remote_ref}}
    end
  end

  defp refuse_remote_file(repo, base_ref) do
    case System.cmd("git", ["-C", repo, "cat-file", "-e", "#{base_ref}:.autonomous.toml"],
           stderr_to_stdout: true
         ) do
      {_out, 0} -> {:error, {:init_file_exists, base_ref}}
      _ -> :ok
    end
  end

  defp refuse_leftover_branch(repo) do
    case System.cmd(
           "git",
           ["-C", repo, "show-ref", "--verify", "--quiet", "refs/heads/#{@branch}"],
           stderr_to_stdout: true
         ) do
      {_out, 0} -> {:error, {:init_leftover, :branch, @branch}}
      _ -> :ok
    end
  end

  defp refuse_leftover_worktree(repo, worktree) do
    # `lstat` sees a dangling symlink too; it reads no file content (FR-005).
    if match?({:ok, _}, File.lstat(worktree)) or listed_worktree?(repo, worktree) do
      {:error, {:init_leftover, :worktree, worktree}}
    else
      :ok
    end
  end

  defp listed_worktree?(repo, worktree) do
    case System.cmd("git", ["-C", repo, "worktree", "list", "--porcelain"],
           stderr_to_stdout: true
         ) do
      {out, 0} -> ("worktree " <> worktree) in String.split(out, "\n", trim: true)
      _ -> false
    end
  end

  defp add_worktree(repo, worktree, fork) do
    case File.mkdir_p(Path.dirname(worktree)) do
      :ok ->
        case System.cmd("git", ["-C", repo, "worktree", "add", "-b", @branch, worktree, fork],
               stderr_to_stdout: true
             ) do
          {_out, 0} -> :ok
          {out, _} -> {:error, {:init_worktree_add, String.trim(out)}}
        end

      {:error, posix} ->
        {:error, {:init_worktree_add, "#{Path.dirname(worktree)}: #{:file.format_error(posix)}"}}
    end
  end
end
