defmodule Autonomous.Init.PrepareTest do
  use ExUnit.Case, async: false

  alias Autonomous.Init.Prepare

  @moduletag :tmp_dir

  @facts_ok %{agent: :none, token?: true, login: :present, remote_scheme: :other}
  @pr_url "https://github.com/o/r/pull/3"

  # Feature 062: step 0 and step 3 run in every Prepare call. Default: credentials present, no
  # open pull request; a test overrides one of the two seams.
  setup do
    prior = Application.fetch_env!(:autonomous, :publish_facts)
    Application.put_env(:autonomous, :publish_facts, @facts_ok)
    Application.put_env(:autonomous, :init_gh, fn _args, _opts -> {"[]\n", 0} end)

    on_exit(fn ->
      Application.put_env(:autonomous, :publish_facts, prior)
      Application.delete_env(:autonomous, :init_gh)
    end)
  end

  defp git!(repo, args) do
    {out, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    String.trim(out)
  end

  # A target checkout with a local bare remote that already holds `main`.
  defp target(root) do
    repo = Path.join(root, "target")
    remote = Path.join(root, "remote.git")
    File.mkdir_p!(repo)
    System.cmd("git", ["init", "-q", "--bare", "-b", "main", remote])
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@example.test"])
    git!(repo, ["config", "user.name", "Tester"])
    File.write!(Path.join(repo, "README.md"), "base\n")
    git!(repo, ["add", "."])
    git!(repo, ["commit", "-q", "-m", "base"])
    git!(repo, ["remote", "add", "origin", remote])
    git!(repo, ["push", "-q", "origin", "main"])
    {repo, remote}
  end

  defp input(root, repo) do
    state_dir = Path.join(root, "state")
    File.mkdir_p!(state_dir)

    %{
      repo: repo,
      segment: "t-1a2b",
      state_dir: state_dir,
      autonomous_root: Path.join(root, "auto"),
      remote: "origin",
      base: "main"
    }
  end

  test "forks autonomous-init from the fetched sha into its own worktree", %{tmp_dir: root} do
    {repo, remote} = target(root)

    # the remote moves ahead of the operator's local main
    clone = Path.join(root, "clone")
    System.cmd("git", ["clone", "-q", remote, clone])
    git!(clone, ["config", "user.email", "m@example.test"])
    git!(clone, ["config", "user.name", "Merger"])
    File.write!(Path.join(clone, "upstream.txt"), "x\n")
    git!(clone, ["add", "."])
    git!(clone, ["commit", "-q", "-m", "upstream"])
    git!(clone, ["push", "-q", "origin", "main"])
    remote_sha = git!(remote, ["rev-parse", "main"])
    local_before = git!(repo, ["rev-parse", "main"])

    input = input(root, repo)
    assert {:ok, record} = Prepare.run(input)

    worktree = Path.join([root, "auto", "worktrees", "t-1a2b", "init"])

    assert record == %{
             "version" => 1,
             "repo" => repo,
             "segment" => "t-1a2b",
             "remote" => "origin",
             "base" => "main",
             "base_ref" => "origin/main",
             "fork" => remote_sha,
             "branch" => "autonomous-init",
             "worktree" => worktree
           }

    # forked from the fetched sha, not the stale local base
    assert git!(worktree, ["rev-parse", "HEAD"]) == remote_sha
    assert git!(worktree, ["symbolic-ref", "HEAD"]) == "refs/heads/autonomous-init"
    assert File.exists?(Path.join(worktree, "upstream.txt"))

    # the operator's checkout, branch and local base are untouched
    assert git!(repo, ["rev-parse", "main"]) == local_before
    assert git!(repo, ["symbolic-ref", "HEAD"]) == "refs/heads/main"
    refute File.exists?(Path.join(repo, "upstream.txt"))

    # prepare.json holds the record, owner-only
    path = Path.join(input.state_dir, "prepare.json")
    assert path |> File.read!() |> Jason.decode!() == record
    assert File.stat!(path).mode |> Bitwise.band(0o777) == 0o600
  end

  test "a git worktree add failure is tagged and writes no prepare.json", %{tmp_dir: root} do
    {repo, _remote} = target(root)
    input = input(root, repo)

    # a plain file where the worktree's parent directory must go
    File.mkdir_p!(Path.join([root, "auto", "worktrees"]))
    File.write!(Path.join([root, "auto", "worktrees", "t-1a2b"]), "in the way")

    assert {:error, {:init_worktree_add, output}} = Prepare.run(input)
    assert output =~ "t-1a2b"
    refute File.exists?(Path.join(input.state_dir, "prepare.json"))
  end

  describe "refusals create nothing (US2)" do
    defp nothing_created(root, repo, input) do
      assert git!(repo, ["branch", "--list", "autonomous-init"]) == ""
      refute File.exists?(Path.join(input.state_dir, "prepare.json"))
      refute File.exists?(Path.join([root, "auto", "worktrees", "t-1a2b", "init"]))
    end

    test "an unreachable remote is {:init_fetch_failed, remote, tail}", %{tmp_dir: root} do
      {repo, remote} = target(root)
      File.rename!(remote, remote <> ".gone")
      input = input(root, repo)

      assert {:error, {:init_fetch_failed, "origin", tail}} = Prepare.run(input)
      assert is_binary(tail)
      nothing_created(root, repo, input)
    end

    test "a missing remote base is {:init_base_missing, ref}", %{tmp_dir: root} do
      {repo, _remote} = target(root)
      input = input(root, repo) |> Map.put(:base, "nope")

      assert {:error, {:init_base_missing, "origin/nope"}} = Prepare.run(input)
      nothing_created(root, repo, input)
    end

    test ".autonomous.toml on the remote base only is {:init_file_exists, ref}",
         %{tmp_dir: root} do
      {repo, remote} = target(root)

      for kind <- [:file, :symlink, :dir] do
        clone = Path.join(root, "clone-#{kind}")
        System.cmd("git", ["clone", "-q", remote, clone])
        git!(clone, ["config", "user.email", "m@example.test"])
        git!(clone, ["config", "user.name", "Merger"])
        entry = Path.join(clone, ".autonomous.toml")

        case kind do
          :file ->
            File.write!(entry, "version = 1\n")

          :symlink ->
            File.ln_s!("README.md", entry)

          :dir ->
            File.mkdir_p!(entry)
            File.write!(Path.join(entry, "x"), "x")
        end

        git!(clone, ["add", "-A"])
        git!(clone, ["commit", "-q", "-m", "add #{kind}"])
        git!(clone, ["push", "-q", "origin", "main"])

        input = input(root, repo)
        assert {:error, {:init_file_exists, "origin/main"}} = Prepare.run(input)
        nothing_created(root, repo, input)

        git!(clone, ["rm", "-rq", "--", ".autonomous.toml"])
        git!(clone, ["commit", "-q", "-m", "remove #{kind}"])
        git!(clone, ["push", "-q", "origin", "main"])
      end
    end

    test "an existing autonomous-init branch is left alone", %{tmp_dir: root} do
      {repo, _remote} = target(root)
      git!(repo, ["branch", "autonomous-init"])
      tip = git!(repo, ["rev-parse", "autonomous-init"])
      input = input(root, repo)

      assert {:error, {:init_leftover, :branch, "autonomous-init"}} = Prepare.run(input)
      assert git!(repo, ["rev-parse", "autonomous-init"]) == tip
      refute File.exists?(Path.join(input.state_dir, "prepare.json"))
      refute File.exists?(Path.join([root, "auto", "worktrees", "t-1a2b", "init"]))
    end

    test "an existing worktree path is left alone", %{tmp_dir: root} do
      {repo, _remote} = target(root)
      input = input(root, repo)
      wt = Path.join([root, "auto", "worktrees", "t-1a2b", "init"])
      File.mkdir_p!(wt)
      File.write!(Path.join(wt, "mine.txt"), "keep")

      assert {:error, {:init_leftover, :worktree, ^wt}} = Prepare.run(input)
      assert File.read!(Path.join(wt, "mine.txt")) == "keep"
      assert git!(repo, ["branch", "--list", "autonomous-init"]) == ""
      refute File.exists?(Path.join(input.state_dir, "prepare.json"))
    end

    test "a registered worktree entry for the path is a leftover", %{tmp_dir: root} do
      {repo, _remote} = target(root)
      input = input(root, repo)
      wt = Path.join([root, "auto", "worktrees", "t-1a2b", "init"])
      File.mkdir_p!(Path.dirname(wt))
      git!(repo, ["worktree", "add", "-q", "--detach", wt])
      # the directory vanishes but git still lists it
      File.rm_rf!(wt)

      assert {:error, {:init_leftover, :worktree, ^wt}} = Prepare.run(input)
      assert git!(repo, ["branch", "--list", "autonomous-init"]) == ""
    end
  end

  describe "publishing checks (062, US2 and US4)" do
    defp nothing_exists(root, repo, input) do
      assert git!(repo, ["branch", "--list", "autonomous-init"]) == ""
      refute File.exists?(Path.join(input.state_dir, "prepare.json"))
      refute File.exists?(Path.join([root, "auto", "worktrees", "t-1a2b", "init"]))
    end

    defp remote_branch!(root, remote) do
      clone = Path.join(root, "clone-ai")
      System.cmd("git", ["clone", "-q", remote, clone])
      git!(clone, ["config", "user.email", "m@example.test"])
      git!(clone, ["config", "user.name", "Merger"])
      git!(clone, ["checkout", "-q", "-b", "autonomous-init"])
      File.write!(Path.join(clone, ".autonomous.toml"), "version = 1\n")
      git!(clone, ["add", "."])
      git!(clone, ["commit", "-q", "-m", "init"])
      git!(clone, ["push", "-q", "origin", "autonomous-init"])
    end

    test "no push credential is {:init_publish_credential, [push problem]}", %{tmp_dir: root} do
      {repo, _remote} = target(root)

      Application.put_env(:autonomous, :publish_facts, %{
        agent: :none,
        token?: false,
        login: :present,
        remote_scheme: :ssh
      })

      input = input(root, repo)

      assert {:error, {:init_publish_credential, [{:publish_credential_missing, :push, _}]}} =
               Prepare.run(input)

      nothing_exists(root, repo, input)
    end

    test "push ok and no PR credential names the PR credential", %{tmp_dir: root} do
      {repo, _remote} = target(root)

      Application.put_env(:autonomous, :publish_facts, %{
        agent: :none,
        token?: false,
        login: :absent,
        remote_scheme: :other
      })

      assert {:error, {:init_publish_credential, [{:publish_credential_missing, :pr, _}]}} =
               Prepare.run(input(root, repo))
    end

    test "step 0 runs before the fetch: an unreachable remote still yields the credential error",
         %{tmp_dir: root} do
      {repo, remote} = target(root)
      File.rename!(remote, remote <> ".gone")

      Application.put_env(:autonomous, :publish_facts, %{
        agent: :none,
        token?: false,
        login: :absent,
        remote_scheme: :other
      })

      input = input(root, repo)
      assert {:error, {:init_publish_credential, [_ | _]}} = Prepare.run(input)
      nothing_exists(root, repo, input)
    end

    test "step 0b: a harness with no usable credentials refuses before the fetch (feature 066)",
         %{tmp_dir: root} do
      {repo, remote} = target(root)
      File.rename!(remote, remote <> ".gone")
      problem = {:harness_credentials_missing, "stub", ["STUB_API_KEY"]}
      parent = self()

      readiness = fn name ->
        send(parent, {:checked, name})
        {:error, problem}
      end

      input = input(root, repo) |> Map.merge(%{harness: "stub", readiness: readiness})

      assert {:error, {:init_harness_unready, ^problem}} = Prepare.run(input)
      assert_received {:checked, "stub"}
      assert Autonomous.Init.Cli.__exit_code__({:init_harness_unready, problem}) == 93
      nothing_exists(root, repo, input)
    end

    test "step 0b checks the default harness when none was chosen", %{tmp_dir: root} do
      {repo, _remote} = target(root)
      parent = self()

      readiness = fn name ->
        send(parent, {:checked, name})
        :ok
      end

      assert {:ok, _} = Prepare.run(input(root, repo) |> Map.put(:readiness, readiness))
      assert_received {:checked, "claude"}
    end

    test "the publishing credential is judged before the harness", %{tmp_dir: root} do
      {repo, _remote} = target(root)

      Application.put_env(:autonomous, :publish_facts, %{
        agent: :none,
        token?: false,
        login: :absent,
        remote_scheme: :other
      })

      readiness = fn _ -> flunk("the harness is checked after the publishing credential") end

      assert {:error, {:init_publish_credential, _}} =
               Prepare.run(input(root, repo) |> Map.put(:readiness, readiness))
    end

    # Newer git creates refs/remotes/origin/HEAD on fetch when it is missing; it is not a change
    # init makes to the operator's refs, so leave it out of the comparison.
    defp refs(repo) do
      repo
      |> git!(["show-ref"])
      |> String.split("\n", trim: true)
      |> Enum.reject(&String.ends_with?(&1, "refs/remotes/origin/HEAD"))
    end

    test "an open pull request is {:init_pr_open, [url]}; nothing is touched", %{tmp_dir: root} do
      {repo, _remote} = target(root)

      test = self()

      Application.put_env(:autonomous, :init_gh, fn args, opts ->
        send(test, {:gh, args, opts})
        {Jason.encode!([%{"url" => @pr_url, "number" => 3}]), 0}
      end)

      input = input(root, repo)
      before = refs(repo)

      assert {:error, {:init_pr_open, [@pr_url]}} = Prepare.run(input)
      assert refs(repo) == before

      assert_received {:gh, args, opts}

      assert args == [
               "pr",
               "list",
               "--head",
               "autonomous-init",
               "--state",
               "open",
               "--json",
               "url,number",
               "--limit",
               "10"
             ]

      assert opts[:cd] == repo
      nothing_exists(root, repo, input)
    end

    test "several open pull requests are all listed", %{tmp_dir: root} do
      {repo, _remote} = target(root)
      other = "https://github.com/o/r/pull/9"

      Application.put_env(:autonomous, :init_gh, fn _a, _o ->
        {Jason.encode!([%{"url" => @pr_url}, %{"url" => other}]), 0}
      end)

      assert {:error, {:init_pr_open, [@pr_url, ^other]}} = Prepare.run(input(root, repo))
    end

    test "an open pull request takes precedence over a present remote branch (FR-020)",
         %{tmp_dir: root} do
      {repo, remote} = target(root)
      remote_branch!(root, remote)

      Application.put_env(:autonomous, :init_gh, fn _a, _o ->
        {Jason.encode!([%{"url" => @pr_url}]), 0}
      end)

      assert {:error, {:init_pr_open, [@pr_url]}} = Prepare.run(input(root, repo))
    end

    test "a remote branch with no open pull request is a remote_branch leftover",
         %{tmp_dir: root} do
      {repo, remote} = target(root)
      remote_branch!(root, remote)
      input = input(root, repo)

      assert {:error,
              {:init_leftover, :remote_branch,
               %{ref: "origin/autonomous-init", remote: "origin", repo: ^repo, base: "main"}}} =
               Prepare.run(input)

      nothing_exists(root, repo, input)
    end

    test "a failing gh lookup is {:init_lookup_failed, remote, :pull_request, tail}",
         %{tmp_dir: root} do
      {repo, _remote} = target(root)
      Application.put_env(:autonomous, :init_gh, fn _a, _o -> {"gh: not logged in\n", 1} end)

      assert {:error, {:init_lookup_failed, "origin", :pull_request, tail}} =
               Prepare.run(input(root, repo))

      assert tail =~ "not logged in"
    end

    test "unreadable gh output is a failed lookup, never 'no pull request'", %{tmp_dir: root} do
      {repo, _remote} = target(root)
      Application.put_env(:autonomous, :init_gh, fn _a, _o -> {"not json", 0} end)

      assert {:error, {:init_lookup_failed, "origin", :pull_request, _}} =
               Prepare.run(input(root, repo))
    end

    test "a stale remote-tracking ref alone does not trigger the remote-branch refusal",
         %{tmp_dir: root} do
      {repo, remote} = target(root)
      remote_branch!(root, remote)
      git!(repo, ["fetch", "-q", "origin"])
      # the branch is deleted on the remote; the local tracking ref stays
      System.cmd("git", ["-C", remote, "branch", "-D", "autonomous-init"])

      assert git!(repo, ["branch", "-r", "--list", "origin/autonomous-init"]) != ""
      assert {:ok, _} = Prepare.run(input(root, repo))
    end
  end
end
