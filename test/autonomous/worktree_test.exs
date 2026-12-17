defmodule Autonomous.WorktreeTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Feature, Worktree}

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  # Build a throwaway base repo with the committed scaffold, unless
  # `scaffold: false`.
  defp base_repo(opts \\ []) do
    dir = Path.join(System.tmp_dir!(), "wt_repo_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    git!(dir, ["init", "-q", "-b", "main"])
    git!(dir, ["config", "user.email", "t@example.com"])
    git!(dir, ["config", "user.name", "Tester"])

    if Keyword.get(opts, :scaffold, true) do
      File.mkdir_p!(Path.join(dir, ".specify/memory"))
      File.write!(Path.join(dir, ".specify/memory/constitution.md"), "# Constitution\n")
      File.mkdir_p!(Path.join(dir, ".claude/skills"))
      File.write!(Path.join(dir, ".claude/skills/.gitkeep"), "")
      File.write!(Path.join(dir, ".claude/settings.json"), ~s({"permissions":{}}))
    end

    File.write!(Path.join(dir, "README.md"), "base\n")
    git!(dir, ["add", "-A"])
    git!(dir, ["commit", "-q", "-m", "base"])

    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp feature,
    do: %Feature{id: "001", number: 1, slug: "core-ledger", path: "001-core-ledger.md"}

  defp with_root(repo) do
    root = Path.join(System.tmp_dir!(), "wt_root_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(root) end)
    [repo: repo, worktree_root: root]
  end

  describe "commit_paths/3 (047)" do
    test "force-adds an ignored file, commits only the given paths, and survives restore and squash" do
      repo = base_repo()
      File.write!(Path.join(repo, ".gitignore"), "*.png\n")
      git!(repo, ["add", "-A"])
      git!(repo, ["commit", "-q", "-m", "ignore"])

      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      {:ok, base} = git_rev(repo, "main")

      File.mkdir_p!(Path.join(wt.path, "specs/001-x/attachments"))
      File.write!(Path.join(wt.path, "specs/001-x/attachments/a.png"), "png")
      File.write!(Path.join(wt.path, "other.txt"), "not me")

      assert :ok =
               Worktree.commit_paths(
                 wt,
                 ["specs/001-x/attachments"],
                 "speckit: 001 attachments (1 files)"
               )

      {files, 0} =
        System.cmd("git", ["-C", wt.path, "show", "--name-only", "--format=%an", "HEAD"])

      assert String.split(files, "\n", trim: true) == [
               "autonomous",
               "specs/001-x/attachments/a.png"
             ]

      # nothing new to commit
      assert Worktree.commit_paths(wt, ["specs/001-x/attachments"], "again") == :noop

      assert :ok = Worktree.restore(wt)
      assert File.read!(Path.join(wt.path, "specs/001-x/attachments/a.png")) == "png"
      refute File.exists?(Path.join(wt.path, "other.txt"))

      assert :ok = Worktree.squash(wt, base, "one commit")
      {tracked, 0} = System.cmd("git", ["-C", wt.path, "ls-files", "specs"])
      assert String.trim(tracked) == "specs/001-x/attachments/a.png"
    end

    test "a failing git add is an error" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      assert {:error, {:git_failed, _, _}} = Worktree.commit_paths(wt, ["no/such/path"], "m")
    end
  end

  describe "fork_point/2" do
    test "returns the commit the branch diverged from its base at, not the branch tip" do
      repo = base_repo()
      opts = with_root(repo)
      {:ok, wt} = Worktree.create(feature(), opts)

      {:ok, base_at_fork} = git_rev(repo, "main")

      # The branch moves on; main does not. The fork point must not move with it.
      File.write!(Path.join(wt.path, "impl.txt"), "code\n")
      git!(wt.path, ["add", "-A"])
      git!(wt.path, ["commit", "-q", "-m", "work"])

      {:ok, tip} = git_rev(wt.path, "HEAD")

      assert Worktree.fork_point(wt, "main") == {:ok, base_at_fork}
      refute base_at_fork == tip
    end

    test "errors when the base ref cannot be resolved, leaving the fallback to the caller" do
      repo = base_repo()
      opts = with_root(repo)
      {:ok, wt} = Worktree.create(feature(), opts)

      assert {:error, {:git_failed, _code, _out}} = Worktree.fork_point(wt, "no/such/ref")
    end
  end

  defp git_rev(dir, ref) do
    case System.cmd("git", ["-C", dir, "rev-parse", ref], stderr_to_stdout: true) do
      {out, 0} -> {:ok, String.trim(out)}
      {out, code} -> {:error, {code, out}}
    end
  end

  test "create/2 adds a worktree on feature/NNN-slug with the scaffold present" do
    repo = base_repo()
    opts = with_root(repo)

    assert {:ok, wt} = Worktree.create(feature(), opts)
    assert wt.branch == "feature/001-core-ledger"
    assert wt.feature_id == "001"
    assert File.dir?(wt.path)
    assert File.dir?(Path.join(wt.path, ".specify"))
    assert File.dir?(Path.join(wt.path, ".claude/skills"))

    {out, 0} = System.cmd("git", ["-C", repo, "branch", "--list", "feature/001-core-ledger"])
    assert out =~ "feature/001-core-ledger"
  end

  test "create/2 aborts and tears down when the scaffold is missing" do
    repo = base_repo(scaffold: false)
    opts = with_root(repo)

    assert {:error, {:missing_scaffold, missing}} = Worktree.create(feature(), opts)
    assert missing == [".specify"]
    # half-made worktree was removed
    refute File.dir?(Path.join(opts[:worktree_root], "001-core-ledger"))
  end

  test "create/2 with require_scaffold: false skips the assertion" do
    repo = base_repo(scaffold: false)
    opts = with_root(repo) ++ [require_scaffold: false]
    assert {:ok, wt} = Worktree.create(feature(), opts)
    assert File.dir?(wt.path)
  end

  test "remove/1 deletes the worktree directory" do
    repo = base_repo()
    {:ok, wt} = Worktree.create(feature(), with_root(repo))
    assert File.dir?(wt.path)
    assert :ok = Worktree.remove(wt)
    refute File.dir?(wt.path)
  end

  test "keep_for_inspection/1 leaves the tree and returns its path" do
    repo = base_repo()
    {:ok, wt} = Worktree.create(feature(), with_root(repo))
    assert {:ok, path} = Worktree.keep_for_inspection(wt)
    assert path == wt.path
    assert File.dir?(path)
  end

  test "create/2 surfaces a git failure (duplicate branch)" do
    repo = base_repo()
    opts = with_root(repo)
    assert {:ok, _} = Worktree.create(feature(), opts)
    # second create at a fresh root but same branch name -> git fails
    assert {:error, {:worktree_add, _}} = Worktree.create(feature(), with_root(repo))
  end

  test "commit/2 persists generated artifacts onto the branch, honoring .gitignore" do
    repo = base_repo()
    {:ok, wt} = Worktree.create(feature(), with_root(repo))

    File.write!(Path.join(wt.path, ".gitignore"), ".speckit_logs/\n")
    File.mkdir_p!(Path.join(wt.path, "lib"))
    File.write!(Path.join(wt.path, "lib/ledger.ex"), "defmodule Ledger do\nend\n")
    File.mkdir_p!(Path.join(wt.path, ".speckit_logs"))
    File.write!(Path.join(wt.path, ".speckit_logs/01-specify.md"), "transcript\n")

    assert :ok = Worktree.commit(wt, "speckit: feature 001 pipeline artifacts (done)")

    {tree, 0} = System.cmd("git", ["-C", repo, "ls-tree", "-r", "--name-only", wt.branch])
    assert tree =~ "lib/ledger.ex"
    # .gitignore respected — transcript logs stay out of the commit
    refute tree =~ ".speckit_logs"

    {msg, 0} = System.cmd("git", ["-C", repo, "log", "-1", "--format=%an %s", wt.branch])
    assert msg =~ "autonomous"
    assert msg =~ "pipeline artifacts (done)"
  end

  test "commit/2 is a no-op on a clean tree" do
    repo = base_repo()
    {:ok, wt} = Worktree.create(feature(), with_root(repo))
    {before, 0} = System.cmd("git", ["-C", repo, "rev-parse", wt.branch])

    assert :noop = Worktree.commit(wt, "nothing to do")

    {after_, 0} = System.cmd("git", ["-C", repo, "rev-parse", wt.branch])
    assert before == after_
  end

  @tag :integration
  test "squash/3 collapses N per-phase commits into one at the fork point" do
    repo = base_repo()
    {:ok, wt} = Worktree.create(feature(), with_root(repo))
    {base_sha, 0} = System.cmd("git", ["-C", repo, "rev-parse", "HEAD"])
    base_sha = String.trim(base_sha)

    for n <- 1..3 do
      File.write!(Path.join(wt.path, "file#{n}.txt"), "phase #{n}\n")
      git!(wt.path, ["add", "-A"])
      git!(wt.path, ["commit", "-q", "-m", "speckit: 001 checkpoint after phase#{n}"])
    end

    {pre_squash_head, 0} = System.cmd("git", ["-C", repo, "rev-parse", wt.branch])
    pre_squash_head = String.trim(pre_squash_head)

    assert :ok = Worktree.squash(wt, base_sha, "speckit: 001 pipeline artifacts (done)")

    {count, 0} =
      System.cmd("git", ["-C", repo, "rev-list", "--count", "#{base_sha}..#{wt.branch}"])

    assert String.trim(count) == "1"

    {diff, 0} = System.cmd("git", ["-C", repo, "diff", pre_squash_head, wt.branch])
    assert diff == ""
  end

  @tag :integration
  test "squash/3 returns :noop when nothing is staged after the reset" do
    repo = base_repo()
    {:ok, wt} = Worktree.create(feature(), with_root(repo))
    {head, 0} = System.cmd("git", ["-C", repo, "rev-parse", wt.branch])
    head = String.trim(head)

    assert :noop = Worktree.squash(wt, head, "nothing to squash")
  end

  @tag :integration
  test "restore/1 discards an uncommitted partial file and preserves gitignored transcripts" do
    repo = base_repo()
    {:ok, wt} = Worktree.create(feature(), with_root(repo))

    File.mkdir_p!(Path.join(wt.path, "lib"))
    File.write!(Path.join(wt.path, "lib/ledger.ex"), "defmodule Ledger do\nend\n")
    git!(wt.path, ["add", "-A"])
    git!(wt.path, ["commit", "-q", "-m", "clean commit"])

    File.write!(Path.join(wt.path, ".gitignore"), ".speckit_logs/\n")
    File.mkdir_p!(Path.join(wt.path, ".speckit_logs"))
    File.write!(Path.join(wt.path, ".speckit_logs/01-specify.md"), "transcript\n")
    git!(wt.path, ["add", ".gitignore"])
    git!(wt.path, ["commit", "-q", "-m", "gitignore"])

    File.write!(Path.join(wt.path, "lib/partial.ex"), "defmodule Partial do\nend\n")

    assert :ok = Worktree.restore(wt)

    refute File.exists?(Path.join(wt.path, "lib/partial.ex"))
    assert File.exists?(Path.join(wt.path, "lib/ledger.ex"))
    assert File.exists?(Path.join(wt.path, ".speckit_logs/01-specify.md"))
  end

  test "push/2 sends the feature branch to the configured remote" do
    repo = base_repo()
    {:ok, wt} = Worktree.create(feature(), with_root(repo))

    # A bare repo acts as the remote; register it as `origin`.
    remote_dir = Path.join(System.tmp_dir!(), "wt_remote_#{System.unique_integer([:positive])}")
    File.mkdir_p!(remote_dir)
    git!(remote_dir, ["init", "-q", "--bare", "-b", "main"])
    on_exit(fn -> File.rm_rf(remote_dir) end)
    git!(repo, ["remote", "add", "origin", remote_dir])

    File.mkdir_p!(Path.join(wt.path, "lib"))
    File.write!(Path.join(wt.path, "lib/x.ex"), "defmodule X do\nend\n")
    Worktree.commit(wt, "work")

    assert :ok = Worktree.push(wt, "origin")

    # The branch now exists on the remote at the worktree's commit.
    {remote_ref, 0} = System.cmd("git", ["-C", remote_dir, "rev-parse", wt.branch])
    {local_ref, 0} = System.cmd("git", ["-C", repo, "rev-parse", wt.branch])
    assert String.trim(remote_ref) == String.trim(local_ref)
  end

  describe "spec_dirs/2" do
    test "reads specs/ entries off the base ref, not the base repo's working tree" do
      repo = base_repo()
      git!(repo, ["checkout", "-q", "-b", "side"])
      File.mkdir_p!(Path.join(repo, "specs/003-on-side"))
      File.write!(Path.join(repo, "specs/003-on-side/spec.md"), "x\n")
      git!(repo, ["add", "-A"])
      git!(repo, ["commit", "-q", "-m", "side spec"])
      git!(repo, ["checkout", "-q", "main"])

      # The base repo's working tree (main, checked out) has no specs/ at
      # all; the ref "side" does.
      assert {:ok, []} = Worktree.spec_dirs(repo, "main")
      assert {:ok, ["003-on-side"]} = Worktree.spec_dirs(repo, "side")
    end

    test "{:ok, []} when specs/ is absent on the ref" do
      repo = base_repo()
      assert {:ok, []} = Worktree.spec_dirs(repo, "main")
    end

    test "only a git invocation failure returns {:error, _}" do
      repo = base_repo()
      assert {:error, _} = Worktree.spec_dirs(repo, "no-such-ref")
    end

    test "strips the specs/ prefix and any trailing slash, deduped" do
      repo = base_repo()
      File.mkdir_p!(Path.join(repo, "specs/001-a"))
      File.write!(Path.join(repo, "specs/001-a/spec.md"), "x\n")
      File.mkdir_p!(Path.join(repo, "specs/002-b"))
      File.write!(Path.join(repo, "specs/002-b/spec.md"), "x\n")
      git!(repo, ["add", "-A"])
      git!(repo, ["commit", "-q", "-m", "specs"])

      assert {:ok, entries} = Worktree.spec_dirs(repo, "main")
      assert Enum.sort(entries) == ["001-a", "002-b"]
      refute Enum.any?(entries, &String.contains?(&1, "specs/"))
      refute Enum.any?(entries, &String.ends_with?(&1, "/"))
    end

    test "bugfix report directories on the base are taken spec numbers (070, FR-006a)" do
      repo = base_repo()

      for dir <- [".specify/bugs/071-login-timeout", ".specify/bugs/071-login-timeout-2"] do
        File.mkdir_p!(Path.join(repo, dir))
        File.write!(Path.join([repo, dir, "assessment.md"]), "x\n")
      end

      File.mkdir_p!(Path.join(repo, "specs/002-b"))
      File.write!(Path.join(repo, "specs/002-b/spec.md"), "x\n")
      git!(repo, ["add", "-A"])
      git!(repo, ["commit", "-q", "-m", "a merged bugfix"])

      assert {:ok, entries} = Worktree.spec_dirs(repo, "main")

      assert Enum.sort(entries) == ["002-b", "071-login-timeout", "071-login-timeout-2"]
      assert Autonomous.SpecNumber.allocate(entries, "next") == {:ok, 72}
    end
  end

  describe "locate/2 naming" do
    test "composes :path and :branch from spec_id, keeps feature_id: feature.id" do
      repo = base_repo()

      feature = %Feature{
        id: "001",
        number: 1,
        slug: "core-ledger",
        path: "001-core-ledger.md",
        spec_number: 15
      }

      wt = Worktree.locate(feature, with_root(repo))

      assert wt.feature_id == "001"
      assert String.ends_with?(wt.path, "015-core-ledger")
      assert wt.branch == "feature/015-core-ledger"
    end

    test "falls back to id when spec_number is nil" do
      repo = base_repo()
      wt = Worktree.locate(feature(), with_root(repo))

      assert wt.feature_id == "001"
      assert String.ends_with?(wt.path, "001-core-ledger")
      assert wt.branch == "feature/001-core-ledger"
    end
  end

  describe "branch_name/1" do
    test "matches locate/2's :branch, spec_id-based" do
      feature = %Feature{
        id: "001",
        number: 1,
        slug: "core-ledger",
        path: "001-core-ledger.md",
        spec_number: 15
      }

      assert Worktree.branch_name(feature) == "feature/015-core-ledger"

      assert Worktree.locate(feature, repo: "/tmp", worktree_root: "/tmp").branch ==
               Worktree.branch_name(feature)
    end

    test "falls back to id when spec_number is nil" do
      assert Worktree.branch_name(feature()) == "feature/001-core-ledger"
    end
  end

  describe "current_branch/1" do
    test "returns the branch name for an attached HEAD" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))

      assert Worktree.current_branch(wt) == {:ok, "feature/001-core-ledger"}
    end

    test "returns {:detached, sha} when the worktree's HEAD is detached" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      git!(wt.path, ["checkout", "-q", "--detach", "HEAD"])

      assert {:ok, {:detached, sha}} = Worktree.current_branch(wt)
      {expected_sha, 0} = System.cmd("git", ["-C", wt.path, "rev-parse", "--short", "HEAD"])
      assert sha == String.trim(expected_sha)
    end

    test "reflects a stray branch checked out by outside tooling, not the orchestrator's branch" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      git!(wt.path, ["checkout", "-q", "-b", "NNN-core-ledger"])

      assert Worktree.current_branch(wt) == {:ok, "NNN-core-ledger"}
    end
  end

  describe "commits_beyond/3" do
    test "0 when the branch has no commits beyond its base" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))

      assert {:ok, 0, %{branch_sha: sha, base_sha: sha}} =
               Worktree.commits_beyond(repo, wt.branch, "main")
    end

    test ">0 once the branch has commits beyond its base" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      File.write!(Path.join(wt.path, "impl.txt"), "code\n")
      Worktree.commit(wt, "work")

      assert {:ok, 1, %{branch_sha: branch_sha, base_sha: base_sha}} =
               Worktree.commits_beyond(repo, wt.branch, "main")

      refute branch_sha == base_sha
    end

    test "an unreadable ref surfaces as {:error, _} rather than guessing a count" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))

      assert {:error, _} = Worktree.commits_beyond(repo, wt.branch, "no/such/ref")
    end
  end

  describe "changed_paths/3 (063)" do
    test "returns the branch's own paths; a stacked branch counts only its own commits" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      File.write!(Path.join(wt.path, "a.txt"), "a\n")
      Worktree.commit(wt, "a")

      assert {:ok, ["a.txt"]} = Worktree.changed_paths(repo, wt.branch, "main")

      stacked = %{feature() | id: "002", number: 2, slug: "next"}
      {:ok, wt2} = Worktree.create(stacked, [{:base, wt.branch} | with_root(repo)])
      File.write!(Path.join(wt2.path, "b.txt"), "b\n")
      Worktree.commit(wt2, "b")

      assert {:ok, ["b.txt"]} = Worktree.changed_paths(repo, wt2.branch, wt.branch)
    end

    test "no commits gives an empty list" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      assert {:ok, []} = Worktree.changed_paths(repo, wt.branch, "main")
    end

    test "a git failure returns {:error, _}" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      assert {:error, _} = Worktree.changed_paths(repo, wt.branch, "no/such/ref")
    end
  end

  describe "merged?/4 — is this branch still a legitimate base?" do
    test "false for an unmerged branch, true once it lands in the base" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))

      File.write!(Path.join(wt.path, "work.txt"), "work\n")
      Worktree.commit(wt, "feature work")

      refute Worktree.merged?(repo, wt.branch, "main")

      git!(repo, ["merge", "--no-ff", "-m", "merge feature", wt.branch])

      assert Worktree.merged?(repo, wt.branch, "main")
    end

    test "true for a branch that no longer exists — deleted after its PR landed" do
      repo = base_repo()
      assert Worktree.merged?(repo, "feature/999-long-gone", "main")
    end

    test "prefers the remote-tracking base, since the local one lags what actually merged" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      File.write!(Path.join(wt.path, "work.txt"), "work\n")
      Worktree.commit(wt, "feature work")

      remote_dir = Path.join(System.tmp_dir!(), "wt_remote_#{System.unique_integer([:positive])}")
      File.mkdir_p!(remote_dir)
      git!(remote_dir, ["init", "-q", "--bare", "-b", "main"])
      on_exit(fn -> File.rm_rf(remote_dir) end)
      git!(repo, ["remote", "add", "origin", remote_dir])
      git!(repo, ["push", "-q", "origin", "main"])

      # The merge happens upstream only — local `main` never sees it, which is
      # the normal state after someone merges the PR on the forge.
      clone = Path.join(System.tmp_dir!(), "wt_clone_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf(clone) end)
      {_, 0} = System.cmd("git", ["clone", "-q", remote_dir, clone])
      git!(clone, ["config", "user.email", "m@example.test"])
      git!(clone, ["config", "user.name", "Merger"])
      git!(repo, ["push", "-q", "origin", wt.branch])
      git!(clone, ["fetch", "-q", "origin", wt.branch])
      git!(clone, ["merge", "--no-ff", "-m", "merge feature", "FETCH_HEAD"])
      git!(clone, ["push", "-q", "origin", "main"])

      git!(repo, ["fetch", "-q", "origin"])

      # Local main still has no idea, so an unqualified check says unmerged...
      refute Worktree.merged?(repo, wt.branch, "main")
      # ...but against origin/main it is plainly merged, and that is the truth
      # a PR base has to respect.
      assert Worktree.merged?(repo, wt.branch, "main", remote: "origin")
    end

    test "falls back to the local base when the remote-tracking ref is absent" do
      repo = base_repo()
      {:ok, wt} = Worktree.create(feature(), with_root(repo))
      File.write!(Path.join(wt.path, "work.txt"), "work\n")
      Worktree.commit(wt, "feature work")

      refute Worktree.merged?(repo, wt.branch, "main", remote: "nonexistent")
    end
  end

  describe "refresh_base/2 — fork from what the remote holds, not a stale local ref" do
    defp remote_for(repo) do
      dir = Path.join(System.tmp_dir!(), "wt_rb_remote_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      git!(dir, ["init", "-q", "--bare", "-b", "main"])
      on_exit(fn -> File.rm_rf(dir) end)
      git!(repo, ["remote", "add", "origin", dir])
      git!(repo, ["push", "-q", "origin", "main"])
      dir
    end

    defp advance_remote(remote_dir, file) do
      clone = Path.join(System.tmp_dir!(), "wt_rb_clone_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf(clone) end)
      {_, 0} = System.cmd("git", ["clone", "-q", remote_dir, clone])
      git!(clone, ["config", "user.email", "m@example.test"])
      git!(clone, ["config", "user.name", "Merger"])
      File.write!(Path.join(clone, file), "x\n")
      git!(clone, ["add", "."])
      git!(clone, ["commit", "-q", "-m", "upstream work"])
      git!(clone, ["push", "-q", "origin", "main"])
    end

    test "fetch_base/2 returns the fetched sha of <remote>/<base>" do
      repo = base_repo()
      remote = remote_for(repo)
      advance_remote(remote, "upstream.txt")
      {sha, 0} = System.cmd("git", ["-C", remote, "rev-parse", "main"])

      assert {:ok, "origin/main", fetched} =
               Worktree.fetch_base("main", repo: repo, remote: "origin")

      assert fetched == String.trim(sha)
    end

    test "fetch_base/2 fails loud on an unreachable remote" do
      repo = base_repo()

      assert {:error, {:fetch_failed, "nonexistent", _out}} =
               Worktree.fetch_base("main", repo: repo, remote: "nonexistent")
    end

    test "fetch_base/2 reports a base branch the remote lacks" do
      repo = base_repo()
      _remote = remote_for(repo)

      assert {:error, {:base_missing, "origin/nope"}} =
               Worktree.fetch_base("nope", repo: repo, remote: "origin")
    end

    test "nil stays nil" do
      assert Worktree.refresh_base(nil, repo: base_repo(), remote: "origin") == nil
    end

    test "a local base behind the remote is replaced by the remote-tracking ref" do
      repo = base_repo()
      remote = remote_for(repo)
      advance_remote(remote, "upstream.txt")

      assert Worktree.refresh_base("main", repo: repo, remote: "origin") == "origin/main"

      # and a branch created from it carries the upstream commit
      {:ok, wt} = Worktree.create(feature(), [base: "origin/main"] ++ with_root(repo))
      assert File.exists?(Path.join(wt.path, "upstream.txt"))
    end

    test "a local base ahead of (diverged from) the remote is kept" do
      repo = base_repo()
      remote = remote_for(repo)
      advance_remote(remote, "upstream.txt")
      File.write!(Path.join(repo, "local.txt"), "l\n")
      git!(repo, ["add", "."])
      git!(repo, ["commit", "-q", "-m", "local only"])

      assert Worktree.refresh_base("main", repo: repo, remote: "origin") == "main"
    end

    test "no remote, or an unknown remote: base is returned unchanged" do
      repo = base_repo()
      assert Worktree.refresh_base("main", repo: repo, remote: "origin") == "main"
      assert Worktree.refresh_base("main", repo: repo, remote: "nonexistent") == "main"
    end

    test "a base missing locally but present on the remote resolves to the remote ref" do
      repo = base_repo()
      remote = remote_for(repo)
      git!(repo, ["branch", "stack-base"])
      git!(repo, ["push", "-q", "origin", "stack-base"])
      git!(repo, ["branch", "-D", "stack-base"])
      _ = remote

      assert Worktree.refresh_base("stack-base", repo: repo, remote: "origin") ==
               "origin/stack-base"
    end
  end

  test "push/2 replaces a previous run's diverged branch instead of failing non-fast-forward" do
    repo = base_repo()
    root = with_root(repo)

    remote_dir = Path.join(System.tmp_dir!(), "wt_remote_#{System.unique_integer([:positive])}")
    File.mkdir_p!(remote_dir)
    git!(remote_dir, ["init", "-q", "--bare", "-b", "main"])
    on_exit(fn -> File.rm_rf(remote_dir) end)
    git!(repo, ["remote", "add", "origin", remote_dir])

    # Run one: build the feature branch and publish it.
    {:ok, first} = Worktree.create(feature(), root)
    File.write!(Path.join(first.path, "v1.txt"), "one\n")
    Worktree.commit(first, "run one")
    assert :ok = Worktree.push(first, "origin")
    {stale, 0} = System.cmd("git", ["-C", remote_dir, "rev-parse", first.branch])

    # Run two rebuilds the same feature from base — a different history for the
    # same branch name, which is exactly what a plain push rejects.
    Worktree.remove(first)
    git!(repo, ["branch", "-D", first.branch])
    {:ok, second} = Worktree.create(feature(), root)
    File.write!(Path.join(second.path, "v2.txt"), "two\n")
    Worktree.commit(second, "run two")

    assert :ok = Worktree.push(second, "origin")

    {remote_ref, 0} = System.cmd("git", ["-C", remote_dir, "rev-parse", second.branch])
    {local_ref, 0} = System.cmd("git", ["-C", repo, "rev-parse", second.branch])
    assert String.trim(remote_ref) == String.trim(local_ref)
    refute String.trim(remote_ref) == String.trim(stale)
  end

  test "push/2 refuses when the remote branch moved outside this repo — a human's commit is never overwritten" do
    repo = base_repo()
    root = with_root(repo)

    remote_dir = Path.join(System.tmp_dir!(), "wt_remote_#{System.unique_integer([:positive])}")
    File.mkdir_p!(remote_dir)
    git!(remote_dir, ["init", "-q", "--bare", "-b", "main"])
    on_exit(fn -> File.rm_rf(remote_dir) end)
    git!(repo, ["remote", "add", "origin", remote_dir])

    {:ok, wt} = Worktree.create(feature(), root)
    File.write!(Path.join(wt.path, "v1.txt"), "one\n")
    Worktree.commit(wt, "orchestrator work")
    assert :ok = Worktree.push(wt, "origin")

    # Someone else pushes to the same branch from a separate clone — a review
    # fixup landed directly on the feature branch.
    clone = Path.join(System.tmp_dir!(), "wt_clone_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(clone) end)
    {_, 0} = System.cmd("git", ["clone", "-q", "--branch", wt.branch, remote_dir, clone])
    git!(clone, ["config", "user.email", "human@example.test"])
    git!(clone, ["config", "user.name", "Human"])
    File.write!(Path.join(clone, "review-fixup.txt"), "fix\n")
    git!(clone, ["add", "-A"])
    git!(clone, ["commit", "-q", "-m", "review fixup"])
    git!(clone, ["push", "-q", "origin", wt.branch])
    {human_ref, 0} = System.cmd("git", ["-C", remote_dir, "rev-parse", wt.branch])

    # The orchestrator rebuilds the branch and tries to publish over it.
    Worktree.remove(wt)
    git!(repo, ["branch", "-D", wt.branch])
    {:ok, rebuilt} = Worktree.create(feature(), root)
    File.write!(Path.join(rebuilt.path, "v2.txt"), "two\n")
    Worktree.commit(rebuilt, "orchestrator rebuild")

    assert {:error, {:remote_branch_moved, branch, _sha}} = Worktree.push(rebuilt, "origin")
    assert branch == rebuilt.branch

    # The human's commit is still the remote tip.
    {after_ref, 0} = System.cmd("git", ["-C", remote_dir, "rev-parse", wt.branch])
    assert String.trim(after_ref) == String.trim(human_ref)
  end

  # ---- the orchestrator adds no file to a worktree ---------------------------

  describe "no orchestrator file in the worktree" do
    defp porcelain(dir) do
      {out, 0} = System.cmd("git", ["-C", dir, "status", "--porcelain"], stderr_to_stdout: true)
      out
    end

    test "create/2 and restore/1 write nothing into the worktree or the checkout" do
      repo = base_repo()
      exclude = Path.join(repo, ".git/info/exclude")
      before = File.read(exclude)

      assert {:ok, wt} = Worktree.create(feature(), with_root(repo))
      assert :ok = Worktree.restore(wt)

      for dir <- [wt.path, repo],
          rel <- [".claude/autonomous-pack.json", ".claude/settings.local.json"] do
        refute File.exists?(Path.join(dir, rel))
      end

      assert File.read(exclude) == before
      assert porcelain(wt.path) == ""
      assert porcelain(repo) == ""
    end

    test "whatever the target commits under .claude/ travels in untouched and is not checked" do
      repo = base_repo()
      File.write!(Path.join(repo, ".claude/autonomous-pack.json"), ~s({"contract": 5}))

      File.write!(
        Path.join(repo, ".claude/settings.json"),
        ~s({"permissions": {"deny": ["Bash"]}})
      )

      git!(repo, ["add", "-A"])
      git!(repo, ["commit", "-q", "-m", "legacy pack"])

      assert {:ok, wt} = Worktree.create(feature(), with_root(repo))
      assert :ok = Worktree.restore(wt)

      assert File.read!(Path.join(wt.path, ".claude/autonomous-pack.json")) == ~s({"contract": 5})
      assert porcelain(wt.path) == ""
    end
  end

  describe "push_new/3 and remote_branch?/3 (feature 062)" do
    defp bare_remote(repo) do
      remote_dir = Path.join(System.tmp_dir!(), "wt_remote_#{System.unique_integer([:positive])}")
      File.mkdir_p!(remote_dir)
      git!(remote_dir, ["init", "-q", "--bare", "-b", "main"])
      on_exit(fn -> File.rm_rf(remote_dir) end)
      git!(repo, ["remote", "add", "origin", remote_dir])
      remote_dir
    end

    defp branch_with_commit(repo, branch, file) do
      git!(repo, ["checkout", "-q", "-b", branch])
      File.write!(Path.join(repo, file), "x\n")
      git!(repo, ["add", "-A"])
      git!(repo, ["commit", "-q", "-m", "on #{branch}"])
      git!(repo, ["checkout", "-q", "main"])
    end

    defp rev(dir, ref) do
      {sha, 0} = System.cmd("git", ["-C", dir, "rev-parse", ref])
      String.trim(sha)
    end

    test "push_new/3 creates a new remote branch at the local tip" do
      repo = base_repo()
      remote = bare_remote(repo)
      branch_with_commit(repo, "autonomous-init", "a.toml")

      assert :ok = Worktree.push_new(repo, "origin", "autonomous-init")
      assert rev(remote, "refs/heads/autonomous-init") == rev(repo, "refs/heads/autonomous-init")
    end

    test "a remote branch with other history rejects the push and stays untouched" do
      repo = base_repo()
      remote = bare_remote(repo)
      branch_with_commit(repo, "autonomous-init", "a.toml")
      assert :ok = Worktree.push_new(repo, "origin", "autonomous-init")
      before = rev(remote, "refs/heads/autonomous-init")

      # local branch rewritten: diverges from what the remote holds
      git!(repo, ["checkout", "-q", "autonomous-init"])
      git!(repo, ["reset", "-q", "--hard", "main"])
      File.write!(Path.join(repo, "b.toml"), "y\n")
      git!(repo, ["add", "-A"])
      git!(repo, ["commit", "-q", "-m", "other history"])
      git!(repo, ["checkout", "-q", "main"])

      assert {:error, tail} = Worktree.push_new(repo, "origin", "autonomous-init")
      assert is_binary(tail)
      assert rev(remote, "refs/heads/autonomous-init") == before
    end

    test "push_new/3 never forces, tracks, or leases" do
      src = File.read!("lib/autonomous/worktree.ex")
      [_, rest] = String.split(src, "def push_new(", parts: 2)
      [body, _] = String.split(rest, "def remote_branch?(", parts: 2)

      refute body =~ "--force"
      refute body =~ ~s("-u")
      refute body =~ "--force-with-lease"
    end

    test "remote_branch?/3 answers present, absent and unreachable" do
      repo = base_repo()
      _remote = bare_remote(repo)
      branch_with_commit(repo, "autonomous-init", "a.toml")

      assert Worktree.remote_branch?(repo, "origin", "autonomous-init") == false
      assert :ok = Worktree.push_new(repo, "origin", "autonomous-init")
      assert Worktree.remote_branch?(repo, "origin", "autonomous-init") == true

      git!(repo, ["remote", "set-url", "origin", "/nonexistent/autonomous-remote"])
      assert {:error, tail} = Worktree.remote_branch?(repo, "origin", "autonomous-init")
      assert is_binary(tail)
    end

    test "remote_branch?/3 ignores a stale remote-tracking ref" do
      repo = base_repo()
      remote = bare_remote(repo)
      branch_with_commit(repo, "autonomous-init", "a.toml")
      assert :ok = Worktree.push_new(repo, "origin", "autonomous-init")
      git!(repo, ["fetch", "-q", "origin"])
      git!(remote, ["branch", "-q", "-D", "autonomous-init"])

      assert rev(repo, "refs/remotes/origin/autonomous-init")
      assert Worktree.remote_branch?(repo, "origin", "autonomous-init") == false
    end
  end

  describe "network_invocation/4 (feature 048, pure arg/env builder)" do
    @publish %{
      "SSH_AUTH_SOCK" => "/run/autonomous/ssh-agent.sock",
      "GH_CONFIG_DIR" => nil,
      "GH_TOKEN" => nil,
      "GITHUB_TOKEN" => nil
    }

    test ":ssh mode adds no -c args and passes the agent, batch ssh and no prompts" do
      {argv, env} =
        Worktree.network_invocation("/repo", ["push", "-u", "origin", "b"], @publish, :ssh)

      assert argv == ["-C", "/repo", "push", "-u", "origin", "b"]
      refute "-c" in argv

      assert Map.new(env) == %{
               "SSH_AUTH_SOCK" => "/run/autonomous/ssh-agent.sock",
               "GIT_SSH_COMMAND" => "ssh -o BatchMode=yes",
               "GIT_TERMINAL_PROMPT" => "0"
             }
    end

    test "extra args from the mode sit between -C <repo> and the git subcommand" do
      publish = %{@publish | "GH_TOKEN" => "ghp_example_token_value"}

      {argv, _env} =
        Worktree.network_invocation("/repo", ["fetch", "origin"], publish, :https_token)

      assert Enum.take(argv, 2) == ["-C", "/repo"]
      assert "url.https://github.com/.insteadOf=git@github.com:" in argv
      assert Enum.take(argv, -2) == ["fetch", "origin"]
    end

    test ":https_token mode rewrites SSH to HTTPS and authenticates through gh with the token" do
      publish = %{@publish | "SSH_AUTH_SOCK" => nil, "GH_TOKEN" => "ghp_example_token_value"}

      {argv, env} =
        Worktree.network_invocation("/repo", ["push", "-u", "origin", "b"], publish, :https_token)

      assert argv == [
               "-C",
               "/repo",
               "-c",
               "url.https://github.com/.insteadOf=git@github.com:",
               "-c",
               "credential.helper=",
               "-c",
               "credential.https://github.com.helper=!gh auth git-credential",
               "push",
               "-u",
               "origin",
               "b"
             ]

      assert Map.new(env) == %{
               "GH_TOKEN" => "ghp_example_token_value",
               "GIT_TERMINAL_PROMPT" => "0"
             }
    end

    test ":https_token takes GITHUB_TOKEN when GH_TOKEN is unset" do
      publish = %{@publish | "GITHUB_TOKEN" => "ghp_other_token_value"}
      {_argv, env} = Worktree.network_invocation("/repo", ["fetch"], publish, :https_token)

      assert {"GH_TOKEN", "ghp_other_token_value"} in env
    end

    test ":ssh mode with a token set keeps the SSH push and never passes the token" do
      publish = %{@publish | "GH_TOKEN" => "ghp_example_token_value"}
      {argv, env} = Worktree.network_invocation("/repo", ["push"], publish, :ssh)

      refute "-c" in argv
      refute List.keymember?(env, "GH_TOKEN", 0)
      assert List.keymember?(env, "SSH_AUTH_SOCK", 0)
    end
  end
end
