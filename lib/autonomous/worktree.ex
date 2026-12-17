defmodule Autonomous.Worktree do
  @moduledoc """
  Per-feature git worktree management.

  Each feature runs in its own `git worktree` on branch `feature/NNN-slug`, so
  concurrent features never share a working directory. The orchestrator owns all
  branching here — **never run `specify init` inside a worktree** (§4.3 of the
  plan): worktrees inherit the committed `.specify/` and `.claude/` trees from
  the base repo, which is the correct behavior. Running `specify init --force`
  would clobber `constitution.md`.

  `create/2` asserts that the committed scaffold (`.specify/` and the integration directory of each routed harness, e.g. `.claude/skills/`)
  traveled into the worktree; a missing scaffold aborts and removes the
  half-made worktree rather than running a feature in an unguarded tree. The
  orchestrator adds no file of its own to a worktree.
  """

  alias Autonomous.{Config, Feature, HarnessCatalog, HarnessRoute, PublishAuth}

  @enforce_keys [:path, :branch, :repo, :feature_id]
  defstruct [:path, :branch, :repo, :feature_id]

  @type t :: %__MODULE__{
          path: String.t(),
          branch: String.t(),
          repo: String.t(),
          feature_id: String.t()
        }

  @scaffold_dirs [".specify"]
  # The directories of the base whose entry names carry a spec number (070).
  @numbered_roots ["specs/", ".specify/bugs/"]

  @doc """
  Create a worktree for `feature`.

  Options:
    * `:repo` — base repo path (default `Config.repo/0`).
    * `:worktree_root` — root for worktrees (default `Config.worktree_root/0`).
    * `:base` — git ref to branch from (default `"HEAD"`).
    * `:require_scaffold` — assert the committed `.specify` scaffold and the integration
      directory of every harness in `:harnesses` (names; default: the built-in default harness)
      are present in the worktree (default `true`).
    * `:harnesses` — the harnesses the run routes to (`HarnessRoute.routed/1`); a harness no
      route names is not required (feature 066).
  """
  @spec create(Feature.t(), keyword()) :: {:ok, t()} | {:error, term()}
  def create(%Feature{} = feature, opts \\ []) do
    %__MODULE__{path: path, branch: branch, repo: repo} = wt = locate(feature, opts)
    root = Path.dirname(path)
    base = Keyword.get(opts, :base, "HEAD")

    with :ok <- ensure_root(root),
         :ok <- git_worktree_add(repo, branch, path, base),
         :ok <-
           maybe_assert_scaffold(
             wt,
             Keyword.get(opts, :require_scaffold, true),
             Keyword.get(opts, :harnesses)
           ) do
      {:ok, wt}
    end
  end

  @doc """
  Compute the `%Worktree{}` for a feature **without** touching git. Used by
  `resolve/1` to find a previously-kept worktree.
  """
  @spec locate(Feature.t(), keyword()) :: t()
  def locate(%Feature{id: id} = feature, opts \\ []) do
    repo = Keyword.get(opts, :repo, Config.repo())
    root = Keyword.get(opts, :worktree_root, Config.worktree_root())
    spec_id = Feature.spec_id(feature)

    %__MODULE__{
      path: Path.join(root, "#{spec_id}-#{feature.slug}"),
      branch: branch_name(feature),
      repo: repo,
      feature_id: id
    }
  end

  @doc """
  The single source of truth for a feature's branch name,
  `"feature/<spec_id>-<slug>"`. Reused by `locate/2` and the `specify` prompt's
  `GIT_BRANCH_NAME` pin (027), so both name the same branch by construction.
  """
  @spec branch_name(Feature.t()) :: String.t()
  def branch_name(%Feature{slug: slug} = feature),
    do: "feature/#{Feature.spec_id(feature)}-#{slug}"

  @doc "Remove the worktree directory (keeps the branch for later PR review)."
  @spec remove(t()) :: :ok | {:error, term()}
  def remove(%__MODULE__{repo: repo, path: path}) do
    case git(repo, ["worktree", "remove", "--force", path]) do
      {:ok, _} ->
        _ = git(repo, ["worktree", "prune"])
        :ok

      {:error, _} = err ->
        err
    end
  end

  @doc """
  Leave the worktree in place for post-mortem inspection (non-`:done`
  terminal states). A no-op beyond signalling intent; returns the path.
  """
  @spec keep_for_inspection(t()) :: {:ok, String.t()}
  def keep_for_inspection(%__MODULE__{path: path}), do: {:ok, path}

  @doc """
  Stage and commit everything the pipeline generated in the worktree onto the
  feature branch (`.gitignore` still applies, so transcript logs stay out).

  Called on every terminal state before the worktree is removed (`:done`) or
  kept — otherwise a successful run's generated spec/plan/tasks/code is
  discarded when the worktree is torn down. Uses a dedicated orchestrator author
  so pipeline commits are distinguishable from human resolution commits.

  Returns `:ok` on a commit, `:noop` when there was nothing to commit (a clean
  tree — e.g. a run that produced no file changes), or `{:error, term}`.
  """
  @spec commit(t(), String.t()) :: :ok | :noop | {:error, term()}
  def commit(%__MODULE__{path: path}, message) do
    _ = git(path, ["add", "-A"])

    # `diff --cached --quiet` exits 0 (=> {:ok, _}) when nothing is staged.
    case git(path, ["diff", "--cached", "--quiet"]) do
      {:ok, _} ->
        :noop

      {:error, _} ->
        case git(path, [
               "-c",
               "user.name=autonomous",
               "-c",
               "user.email=orchestrator@speckit.local",
               "commit",
               "-m",
               message
             ]) do
          {:ok, _} -> :ok
          {:error, _} = err -> err
        end
    end
  end

  @doc """
  Force-add and commit exactly `paths` (relative to the worktree) as the
  orchestrator (feature 047). `git add -f` makes an attachment a tracked file even
  when the target's `.gitignore` would hide it, so later `git add -A`
  checkpoints, `restore/1` (`reset --hard` + `clean -fd`) and `squash/3` all keep
  it. Returns `:ok` on a commit, `:noop` when nothing changed, `{:error, term}`.
  """
  @spec commit_paths(t(), [String.t()], String.t()) :: :ok | :noop | {:error, term()}
  def commit_paths(%__MODULE__{path: path}, paths, message) when is_list(paths) do
    with {:ok, _} <- git(path, ["add", "-f", "--" | paths]) do
      case git(path, ["diff", "--cached", "--quiet", "--" | paths]) do
        {:ok, _} ->
          :noop

        {:error, _} ->
          case git(path, [
                 "-c",
                 "user.name=autonomous",
                 "-c",
                 "user.email=orchestrator@speckit.local",
                 "commit",
                 "-m",
                 message,
                 "--" | paths
               ]) do
            {:ok, _} -> :ok
            {:error, _} = err -> err
          end
      end
    end
  end

  @doc """
  Collapse the per-phase checkpoint commits made since `base_ref` into one
  commit (FR-004). `git reset --soft base_ref` moves the branch pointer back to
  the fork point while keeping the working tree and index untouched, so the
  post-squash tree is byte-identical to pre-squash `HEAD` — only history
  changes. Returns `:noop` when nothing is staged after the reset (a feature
  that produced no changes beyond `base_ref`), `{:error, term}` on a git
  failure.

  Called on `:done`, replacing the per-phase `Worktree.commit/2` calls with one
  clean terminal commit. Never called on a kept terminal
  (`:escalated`/`:halted`/`:failed`) — the per-phase commits remain as the
  post-mortem trail.

  See `specs/009-crash-recovery/contracts/worktree-squash-restore.md`.
  """
  @spec squash(t(), String.t(), String.t()) :: :ok | :noop | {:error, term()}
  def squash(%__MODULE__{path: path}, base_ref, message) do
    with {:ok, _} <- git(path, ["reset", "--soft", base_ref]) do
      case git(path, ["diff", "--cached", "--quiet"]) do
        {:ok, _} ->
          :noop

        {:error, _} ->
          case git(path, [
                 "-c",
                 "user.name=autonomous",
                 "-c",
                 "user.email=orchestrator@speckit.local",
                 "commit",
                 "-m",
                 message
               ]) do
            {:ok, _} -> :ok
            {:error, _} = err -> err
          end
      end
    end
  end

  @doc """
  Discard any uncommitted output before a resumed phase re-runs (FR-003):
  `git reset --hard HEAD` then `git clean -fd`, returning the worktree to the
  last phase-boundary commit. `clean -fd` respects `.gitignore`, so
  `.speckit_logs/` transcripts (the audit trail) survive.

  See `specs/009-crash-recovery/contracts/worktree-squash-restore.md`.
  """
  @spec restore(t()) :: :ok | {:error, term()}
  def restore(%__MODULE__{path: path}) do
    with {:ok, _} <- git(path, ["reset", "--hard", "HEAD"]),
         {:ok, _} <- git(path, ["clean", "-fd"]) do
      :ok
    end
  end

  @doc """
  Put every path not starting with one of `keep_prefixes` (a string or a list) back to what it was at `base`, as one
  commit (feature 070, research R5): a failed bugfix attempt leaves the source
  as it was before attempt 1 while its reports stay on the branch. Expects a
  clean tree (call it right after the boundary commit).

  `:noop` when nothing outside `keep_prefixes` differs; `{:error, detail}` naming
  the git command and its output when any step fails.
  """
  @spec revert_attempt(t(), String.t(), String.t() | [String.t()], String.t()) ::
          :ok | :noop | {:error, String.t()}
  def revert_attempt(%__MODULE__{path: path}, base, keep_prefixes, message) do
    with {:ok, out} <-
           revert_git(path, ["diff", "--name-status", "--no-renames", "-z", base, "HEAD"]) do
      {added, present_at_base} =
        out
        |> String.split(<<0>>, trim: true)
        |> Enum.chunk_every(2)
        |> Enum.map(fn [status, changed] -> {status, changed} end)
        |> Enum.reject(fn {_status, changed} -> String.starts_with?(changed, keep_prefixes) end)
        |> Enum.split_with(fn {status, _changed} -> status == "A" end)

      # Additions go first: one may sit where a file of `base` has to come back.
      with :ok <- each_path_batch(path, ["rm", "-q"], added),
           :ok <- each_path_batch(path, ["checkout", base], present_at_base) do
        commit_revert(path, message)
      end
    end
  end

  defp each_path_batch(path, command, changes) do
    changes
    |> Enum.map(fn {_status, changed} -> changed end)
    |> Enum.chunk_every(200)
    |> Enum.reduce_while(:ok, fn batch, :ok ->
      case revert_git(path, ["--literal-pathspecs" | command] ++ ["--" | batch]) do
        {:ok, _} -> {:cont, :ok}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp commit_revert(path, message) do
    # `diff --cached --quiet` exits 0 when nothing is staged.
    case git(path, ["diff", "--cached", "--quiet"]) do
      {:ok, _} ->
        :noop

      {:error, _} ->
        author = ["-c", "user.name=autonomous", "-c", "user.email=orchestrator@speckit.local"]

        with {:ok, _} <- revert_git(path, author ++ ["commit", "-q", "-m", message]), do: :ok
    end
  end

  defp revert_git(path, args) do
    case git(path, args) do
      {:ok, out} ->
        {:ok, out}

      {:error, {:git_failed, code, out}} ->
        command = Enum.find(args, &(&1 in ["diff", "rm", "checkout", "commit"]))
        {:error, "git #{command} exited #{code}: #{out}"}
    end
  end

  @doc """
  Push the feature branch to `remote`, setting upstream (`push -u`). Used by the
  stacked PR workflow after the terminal commit so a PR can be opened against it.
  Runs against the base repo (works whether or not the worktree still exists).

  Every run rebuilds `feature/NNN-slug` from its base, so a *previous* run's
  push of the same feature leaves a remote branch that has diverged from the
  one being pushed now — a plain push is rejected non-fast-forward and the
  publish fails for a feature that built perfectly well. The orchestrator is
  the sole author of these branches, so it replaces its own stale branch —
  but only its own:

    1. Read the remote-tracking sha **before** fetching. This is what the
       orchestrator last knew the remote to be.
    2. `fetch --prune`, so a branch deleted on the remote stops being named by
       a local ref that is pure fiction.
    3. Decide from the two:
       * gone after the prune — the branch isn't on the remote at all, so a
         plain `push -u` creates it.
       * unchanged — the remote is where we left it, so
         `--force-with-lease=<branch>:<sha>` replaces our own stale branch.
       * moved — someone else pushed (a review fixup, a rebase). **Refuse**,
         without pushing. The publish fails loudly rather than overwriting
         work the orchestrator did not author.

  Step 1 is what makes the lease mean anything. `--force-with-lease` with no
  explicit sha compares against the remote-tracking ref, which step 2 has just
  updated to whatever the remote now holds — so a bare lease after a fetch
  always passes and protects nothing.

  A failed fetch is not fatal on its own — an unreachable remote surfaces as
  the push error, which names the actual problem.
  """
  @spec push(t(), String.t()) :: :ok | {:error, term()}
  def push(%__MODULE__{repo: repo, branch: branch}, remote) when is_binary(remote) do
    mode = PublishAuth.resolve_push_mode(repo, remote)
    known = remote_head(repo, remote, branch)
    _ = git(repo, ["fetch", "--prune", remote], mode)

    case {known, remote_head(repo, remote, branch)} do
      {_known, nil} ->
        do_push(repo, remote, branch, [], mode)

      {same, same} ->
        do_push(repo, remote, branch, ["--force-with-lease=#{branch}:#{same}"], mode)

      {_known, moved} ->
        {:error, {:remote_branch_moved, branch, moved}}
    end
  end

  defp do_push(repo, remote, branch, flags, mode) do
    case git(repo, ["push", "-u"] ++ flags ++ [remote, branch], mode) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  defp remote_head(repo, remote, branch) do
    case git(repo, ["rev-parse", "--verify", "--quiet", "refs/remotes/#{remote}/#{branch}"]) do
      {:ok, sha} -> sha
      {:error, _} -> nil
    end
  end

  @doc """
  The ref a fresh feature branch should fork from. A local base such as `main`
  is usually behind what the remote holds (nothing pulls the target checkout),
  and branching from it gives a PR that conflicts with everything merged since.

  Fetches `remote` and returns `"<remote>/<base>"` when that remote-tracking ref
  exists and the local `base` is its ancestor (or absent). Returns `base`
  unchanged when it is `nil`, when the fetch or the remote ref fails, or when
  the local branch has commits the remote lacks — never a reason to fail a run.
  Options: `:repo`, `:remote`.
  """
  @spec refresh_base(String.t() | nil, keyword()) :: String.t() | nil
  def refresh_base(nil, _opts), do: nil

  def refresh_base(base, opts) do
    repo = Keyword.get_lazy(opts, :repo, &Config.repo/0)
    remote = Keyword.get_lazy(opts, :remote, &Config.pr_remote/0)
    remote_ref = "refs/remotes/#{remote}/#{base}"

    mode = PublishAuth.resolve_push_mode(repo, remote)
    _ = bounded_fetch(repo, remote, mode)

    with {:ok, _} <- git(repo, ["rev-parse", "--verify", "--quiet", remote_ref]),
         true <- fast_forwardable?(repo, base, remote_ref) do
      "#{remote}/#{base}"
    else
      _ -> base
    end
  end

  @doc """
  Strict variant of `refresh_base/2` for `init` (feature 061): the fetch must
  succeed and `<remote>/<base>` must exist afterwards, else a tagged error
  (`refresh_base/2` falls back silently instead). Returns the remote ref and
  its full sha.
  """
  @spec fetch_base(String.t(), keyword()) ::
          {:ok, String.t(), String.t()}
          | {:error, {:fetch_failed, String.t(), String.t()}}
          | {:error, {:base_missing, String.t()}}
  def fetch_base(base, opts) do
    repo = Keyword.get_lazy(opts, :repo, &Config.repo/0)
    remote = Keyword.get_lazy(opts, :remote, &Config.pr_remote/0)
    remote_ref = "#{remote}/#{base}"

    mode = PublishAuth.resolve_push_mode(repo, remote)

    case bounded_fetch(repo, remote, mode) do
      {_out, 0} ->
        case git(repo, ["rev-parse", "--verify", "--quiet", "refs/remotes/#{remote_ref}"]) do
          {:ok, sha} -> {:ok, remote_ref, String.trim(sha)}
          _ -> {:error, {:base_missing, remote_ref}}
        end

      {out, _status} ->
        {:error, {:fetch_failed, remote, out |> String.trim() |> String.slice(-400, 400)}}

      :error ->
        {:error, {:fetch_failed, remote, "could not run git fetch"}}
    end
  end

  @doc """
  Plain, non-force push of a new branch for `init` (feature 062, research R5):
  `git push <remote> refs/heads/<branch>:refs/heads/<branch>`. Unlike `push/2`
  it never uses `-u` or a lease and never `--force*`, so a remote branch that
  already holds other history rejects the push and stays untouched. No retry.
  Hooks and fsmonitor are disabled so nothing a session planted in the
  repository runs. Returns `:ok` or `{:error, output_tail}`.
  """
  @spec push_new(Path.t(), String.t(), String.t()) :: :ok | {:error, String.t()}
  def push_new(repo, remote, branch)
      when is_binary(repo) and is_binary(remote) and is_binary(branch) do
    mode = PublishAuth.resolve_push_mode(repo, remote)
    ref = "refs/heads/#{branch}"

    args =
      ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"] ++
        ["push", remote, "#{ref}:#{ref}"]

    {argv, env} = network_invocation(repo, args, PublishAuth.publish_env(), mode)

    case System.cmd("git", argv,
           stderr_to_stdout: true,
           env: [{"GIT_TERMINAL_PROMPT", "0"} | env]
         ) do
      {_out, 0} -> :ok
      {out, _code} -> {:error, tail(out)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc """
  Whether `branch` exists on `remote` (feature 062, research R3): a bounded
  `git ls-remote --exit-code --heads <remote> refs/heads/<branch>` through the
  same invocation as the fetch, so SSH-agent and HTTPS-token remotes
  authenticate. Exit 0 is `true`, exit 2 (no match) is `false`, anything else
  is `{:error, output_tail}`. Reads no local ref, so a stale remote-tracking
  ref never answers for the remote.
  """
  @spec remote_branch?(Path.t(), String.t(), String.t()) :: boolean() | {:error, String.t()}
  def remote_branch?(repo, remote, branch) do
    mode = PublishAuth.resolve_push_mode(repo, remote)

    case bounded_git(
           repo,
           ["ls-remote", "--exit-code", "--heads", remote, "refs/heads/#{branch}"],
           mode
         ) do
      {_out, 0} -> true
      {_out, 2} -> false
      {out, _status} -> {:error, tail(out)}
      :error -> {:error, "could not run git ls-remote"}
    end
  end

  defp tail(out), do: out |> String.trim() |> String.slice(-400, 400)

  defp bounded_fetch(repo, remote, mode), do: bounded_git(repo, ["fetch", remote], mode)

  # `timeout` (coreutils) kills the git child itself; an unreachable or
  # prompting remote must not hold a run.
  defp bounded_git(repo, args, mode) do
    {argv, env} = network_invocation(repo, args, PublishAuth.publish_env(), mode)
    secs = max(div(Config.refresh_base_timeout_ms(), 1000), 1)

    System.cmd("timeout", ["-k", "2", Integer.to_string(secs), "git" | argv],
      stderr_to_stdout: true,
      env: [{"GIT_TERMINAL_PROMPT", "0"} | env]
    )
  rescue
    _ -> :error
  end

  defp fast_forwardable?(repo, base, remote_ref) do
    not branch_exists?(repo, base) or
      match?({:ok, _}, git(repo, ["merge-base", "--is-ancestor", base, remote_ref]))
  end

  @doc """
  Whether `branch` has already landed in `into` — its tip is an ancestor of
  `into`, so stacking anything else on it would be stacking on merged history.

  Used by the stacked PR workflow to skip merged links when choosing a base
  (`main <- 001 (merged)` means the next feature belongs on `main`, not on
  `feature/001-…`). `into` is resolved against `<remote>/<into>` when that
  remote-tracking ref exists, because the local branch is usually behind
  whatever has actually been merged upstream.

  A branch that no longer exists locally counts as merged: it is gone because
  its PR landed and the branch was deleted, and either way it is not something
  to stack on. `false` on any git failure — the conservative answer, since
  wrongly reporting "merged" silently reparents a PR onto the trunk.
  """
  @spec merged?(Path.t(), String.t(), String.t(), keyword()) :: boolean()
  def merged?(repo, branch, into, opts \\ []) do
    if branch_exists?(repo, branch) do
      target = merge_target(repo, into, Keyword.get(opts, :remote))
      match?({:ok, _}, git(repo, ["merge-base", "--is-ancestor", "refs/heads/#{branch}", target]))
    else
      true
    end
  end

  defp merge_target(_repo, into, nil), do: into

  defp merge_target(repo, into, remote) do
    remote_ref = "refs/remotes/#{remote}/#{into}"

    case git(repo, ["rev-parse", "--verify", "--quiet", remote_ref]) do
      {:ok, _} -> remote_ref
      {:error, _} -> into
    end
  end

  @doc """
  Bare entry names of `specs/` and `.specify/bugs/` present on `base` (a git ref
  — `"HEAD"`, `"main"`, a branch, a sha), read via `git -C <repo> ls-tree`.
  Reads the **ref**, not the base repo's working tree (research R1) — correct
  for a stacked run whose base is the previous feature's branch, not whatever
  the base repo happens to have checked out. Bugfix report directories start
  with a spec number, so a merged bugfix keeps its number taken (070, FR-006a).

  `{:ok, []}` when neither exists on the ref (git exits 0 with no output). Only
  a git invocation failure returns `{:error, _}`.
  """
  @spec spec_dirs(Path.t(), String.t()) :: {:ok, [String.t()]} | {:error, term()}
  def spec_dirs(repo, base) when is_binary(repo) and is_binary(base) do
    case git(repo, ["ls-tree", "--name-only", base] ++ @numbered_roots) do
      {:ok, out} ->
        entries =
          out
          |> String.split("\n", trim: true)
          |> Enum.map(fn line ->
            line
            |> String.replace_prefix("specs/", "")
            |> String.replace_prefix(Autonomous.BugDir.keep_prefix(), "")
            |> String.trim_trailing("/")
          end)
          |> Enum.uniq()

        {:ok, entries}

      {:error, _} = err ->
        err
    end
  end

  # ---- git plumbing -------------------------------------------------------

  defp ensure_root(root) do
    case File.mkdir_p(root) do
      :ok -> :ok
      {:error, reason} -> {:error, {:worktree_root, reason}}
    end
  end

  # Reuse an existing branch (e.g. after `resolve/1` freed its worktree, keeping
  # the human's committed clarifications on the branch); otherwise create it.
  defp git_worktree_add(repo, branch, path, base) do
    args =
      if branch_exists?(repo, branch),
        do: ["worktree", "add", path, branch],
        else: ["worktree", "add", "-b", branch, path, base]

    case git(repo, args) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, {:worktree_add, reason}}
    end
  end

  defp branch_exists?(repo, branch) do
    match?({:ok, _}, git(repo, ["rev-parse", "--verify", "--quiet", "refs/heads/#{branch}"]))
  end

  defp maybe_assert_scaffold(_wt, false, _harnesses), do: :ok

  defp maybe_assert_scaffold(%__MODULE__{path: path} = wt, true, harnesses) do
    missing = Enum.reject(@scaffold_dirs, &File.dir?(Path.join(path, &1)))

    missing_integration =
      (harnesses || [HarnessCatalog.default_name()])
      |> HarnessRoute.integration_dirs()
      |> Enum.reject(fn {_harness, dir, _hint} -> File.dir?(Path.join(path, dir)) end)

    cond do
      missing != [] ->
        # Don't run a feature in an unguarded tree: tear it down and fail loudly.
        _ = remove(wt)
        {:error, {:missing_scaffold, missing}}

      missing_integration != [] ->
        _ = remove(wt)
        [{harness, dir, hint} | _] = missing_integration
        {:error, {:harness_integration_missing, harness, dir, hint}}

      true ->
        :ok
    end
  end

  @doc """
  The commit this worktree's branch forked from `base` — `git merge-base
  <branch> <base>`, run in the base repo (works whether or not the worktree
  still exists).

  This is the anchor for "what did *this feature* change", and it is stable
  across however many sessions, chunks, retries and resumes produced those
  changes — unlike the worktree's HEAD, which moves with every boundary commit.
  `{:error, {:git_failed, ...}}` when git cannot answer (no such base ref,
  unrelated histories); callers pick their own fallback.
  """
  @spec fork_point(t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def fork_point(%__MODULE__{repo: repo, branch: branch}, base) when is_binary(base) do
    git(repo, ["merge-base", branch, base])
  end

  @typedoc "What a worktree holds beyond its `HEAD`: every changed or untracked path with its content hash."
  @type snapshot :: %{head: String.t(), files: %{optional(String.t()) => binary() | :absent}}

  @doc """
  Record the worktree's `HEAD` and the content of every changed or untracked path (070,
  research R6b), for `changed_since/2`. Ignored files are not listed.
  """
  @spec snapshot(t()) :: {:ok, snapshot()} | {:error, String.t()}
  def snapshot(%__MODULE__{path: path}) do
    with {:ok, head} <- git(path, ["rev-parse", "HEAD"]),
         {:ok, dirty} <- dirty_paths(path) do
      files = Map.new(dirty, &{&1, content_hash(Path.join(path, &1))})
      {:ok, %{head: head, files: files}}
    else
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  @doc """
  The paths changed since `before`, sorted: committed after its `HEAD`, or whose working-tree
  state differs from the recorded one. A file dirty before and untouched since is not listed.
  """
  @spec changed_since(t(), snapshot()) :: {:ok, [String.t()]} | {:error, String.t()}
  def changed_since(%__MODULE__{path: path} = wt, %{head: head, files: before}) do
    with {:ok, now} <- snapshot(wt),
         {:ok, committed} <-
           git(path, ["diff", "--name-only", "--no-renames", "-z", head, now.head]) do
      moved =
        for name <- Enum.uniq(Map.keys(before) ++ Map.keys(now.files)),
            Map.get(before, name) != Map.get(now.files, name),
            do: name

      {:ok, Enum.sort(Enum.uniq(split_nul(committed) ++ moved))}
    else
      {:error, reason} -> {:error, if(is_binary(reason), do: reason, else: inspect(reason))}
    end
  end

  defp dirty_paths(path) do
    args = ["status", "--porcelain", "-z", "--no-renames", "--untracked-files=all"]

    case System.cmd("git", ["-C", path | args], stderr_to_stdout: true) do
      {out, 0} -> {:ok, out |> split_nul() |> Enum.map(&String.slice(&1, 3..-1//1))}
      {out, status} -> {:error, {:git_status, status, String.trim(out)}}
    end
  end

  defp split_nul(out), do: String.split(out, <<0>>, trim: true)

  defp content_hash(file) do
    case File.read(file) do
      {:ok, bytes} -> :crypto.hash(:sha256, bytes)
      {:error, _} -> :absent
    end
  end

  @doc """
  The branch actually checked out in this worktree, read from the worktree's
  own `HEAD` — not the base repo's (027, `BranchGuard`). `git symbolic-ref`
  names the branch when HEAD is attached; a detached HEAD (the target's own
  tooling checked out a commit or a stray branch by sha) falls back to
  `git rev-parse --short HEAD` and reports `{:detached, sha}` rather than
  guessing a name. `{:error, reason}` only when both fail — the caller treats
  that as drift too (Principle II: an unreadable HEAD is never assumed
  correct).
  """
  @spec current_branch(t()) :: {:ok, String.t() | {:detached, String.t()}} | {:error, term()}
  def current_branch(%__MODULE__{path: path}) do
    case git(path, ["symbolic-ref", "--quiet", "--short", "HEAD"]) do
      {:ok, name} ->
        {:ok, name}

      {:error, _} ->
        case git(path, ["rev-parse", "--short", "HEAD"]) do
          {:ok, sha} -> {:ok, {:detached, sha}}
          {:error, _} = err -> err
        end
    end
  end

  @doc """
  Whether `branch` carries any commit `base` does not (027, publish
  integrity): `git rev-list --count base..branch`, run in the base repo. A
  count of `0` means the branch is unpublishable as-is — the orchestrator's
  own worktree never advanced it, so pushing and opening a PR would either be
  a no-op or a corrupted stack link. Returns the two tip shas alongside the
  count so a `0` result can be reported precisely (`branch_sha == base_sha`).
  A git failure is treated by the caller as `:empty_branch`-class — it fails
  closed rather than guessing the branch is fine.
  """
  @spec commits_beyond(Path.t(), String.t(), String.t()) ::
          {:ok, non_neg_integer(), %{branch_sha: String.t(), base_sha: String.t()}}
          | {:error, term()}
  def commits_beyond(repo, branch, base)
      when is_binary(repo) and is_binary(branch) and is_binary(base) do
    with {:ok, count_str} <- git(repo, ["rev-list", "--count", "#{base}..#{branch}"]),
         {:ok, count} <- parse_count(count_str),
         {:ok, branch_sha} <- git(repo, ["rev-parse", branch]),
         {:ok, base_sha} <- git(repo, ["rev-parse", base]) do
      {:ok, count, %{branch_sha: branch_sha, base_sha: base_sha}}
    end
  end

  @doc """
  Paths the branch changes relative to `base` — its own commits only
  (`git diff --name-only <base>...<branch>`). A git failure returns `{:error, _}`.
  """
  @spec changed_paths(Path.t(), String.t(), String.t()) ::
          {:ok, [String.t()]} | {:error, term()}
  def changed_paths(repo, branch, base)
      when is_binary(repo) and is_binary(branch) and is_binary(base) do
    with {:ok, out} <- git(repo, ["diff", "--name-only", "#{base}...#{branch}"]) do
      {:ok, String.split(out, "\n", trim: true)}
    end
  end

  defp parse_count(count_str) do
    case Integer.parse(count_str) do
      {count, ""} -> {:ok, count}
      _ -> {:error, {:unparseable_count, count_str}}
    end
  end

  # `mode` (a `PublishAuth.push_mode/0`) is passed only by the calls that touch the
  # network — `fetch` and `push` — which get the publishing credentials explicitly
  # (feature 048). Every other git call is local and runs with the plain env.
  defp git(repo, args, mode \\ nil) do
    {argv, env} =
      if mode do
        network_invocation(repo, args, PublishAuth.publish_env(), mode)
      else
        {["-C", repo | args], []}
      end

    case System.cmd("git", argv, stderr_to_stdout: true, env: env) do
      {out, 0} -> {:ok, String.trim(out)}
      {out, code} -> {:error, {:git_failed, code, String.trim(out)}}
    end
  end

  @doc false
  # Pure builder behind the network git calls: `{argv, env}` with the mode's extra
  # `-c` args right after `-C <repo>` and the publishing env for `System.cmd/3`.
  @spec network_invocation(Path.t(), [String.t()], PublishAuth.publish_env(), term()) ::
          {[String.t()], [{String.t(), String.t()}]}
  def network_invocation(repo, args, publish_env, mode) do
    {extra, env} = PublishAuth.command_env(publish_env, :git, mode)
    {["-C", repo | extra] ++ args, env}
  end
end
