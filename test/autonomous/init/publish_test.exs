defmodule Autonomous.Init.PublishTest do
  @moduledoc """
  Feature 062 (`contracts/init-publish.md`): the publish container's step against a temp repo,
  a local bare remote and a `gh` runner seam. No GitHub, no session, no store.
  """
  use ExUnit.Case, async: false

  alias Autonomous.Init.Publish

  @moduletag :tmp_dir
  @moduletag :capture_log
  @secret "sk-test-publish-0123456789"
  @toml "version = 1\n"

  defp git!(repo, args) do
    {out, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    String.trim(out)
  end

  # Target checkout on `main`, a bare remote holding `main`, branch `autonomous-init` with one
  # commit that adds only `.autonomous.toml`, and a state dir with prepare.json + pr-body.md.
  setup %{tmp_dir: root} do
    repo = Path.join(root, "target")
    remote = Path.join(root, "remote.git")
    state = Path.join(root, "state")
    File.mkdir_p!(repo)
    File.mkdir_p!(state)

    System.cmd("git", ["init", "-q", "--bare", "-b", "main", remote])
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@example.test"])
    git!(repo, ["config", "user.name", "Tester"])
    File.write!(Path.join(repo, "README.md"), "base\n")
    git!(repo, ["add", "."])
    git!(repo, ["commit", "-q", "-m", "base"])
    git!(repo, ["remote", "add", "origin", remote])
    git!(repo, ["push", "-q", "origin", "main"])

    git!(repo, ["checkout", "-q", "-b", "autonomous-init"])
    File.write!(Path.join(repo, ".autonomous.toml"), @toml)
    git!(repo, ["add", ".autonomous.toml"])
    git!(repo, ["commit", "-q", "-m", "chore: add .autonomous.toml (scripts/autonomous init)"])
    git!(repo, ["checkout", "-q", "main"])

    prepare = %{
      "version" => 1,
      "repo" => repo,
      "segment" => "t-1a2b",
      "remote" => "origin",
      "base" => "main",
      "base_ref" => "origin/main",
      "fork" => git!(repo, ["rev-parse", "main"]),
      "branch" => "autonomous-init",
      "worktree" => Path.join(root, "wt")
    }

    File.write!(Path.join(state, "prepare.json"), Jason.encode!(prepare))
    File.write!(Path.join(state, "pr-body.md"), "## What this is\n\nbody for the pull request\n")

    %{repo: repo, remote: remote, state: state}
  end

  defp gh_ok(url \\ "https://github.com/o/r/pull/12") do
    test = self()

    fn args, opts ->
      send(test, {:gh, args, opts})
      {url <> "\n", 0}
    end
  end

  defp publish_json(state),
    do: state |> Path.join("publish.json") |> File.read!() |> Jason.decode!()

  test "pushes the branch, opens the pull request, records publish.json, exits 0", ctx do
    assert 0 = Publish.run(%{state_dir: ctx.state}, gh: gh_ok())

    # the remote holds the branch: one commit beyond main, touching only .autonomous.toml
    assert git!(ctx.remote, ["rev-list", "--count", "main..autonomous-init"]) == "1"

    assert git!(ctx.remote, ["diff", "--name-status", "main", "autonomous-init"]) ==
             "A\t.autonomous.toml"

    assert_received {:gh, args, opts}
    assert Enum.take(args, 2) == ["pr", "create"]
    assert args -- ["--head", "autonomous-init", "--base", "main"] != args
    assert ["--head", "autonomous-init", "--base", "main"] == args |> Enum.slice(2, 4)

    assert ["--title", "chore: add .autonomous.toml (scripts/autonomous init)"] ==
             args |> Enum.slice(6, 2)

    assert ["--body", "## What this is\n\nbody for the pull request\n"] == Enum.slice(args, 8, 2)
    assert opts[:cd] == ctx.repo

    assert %{
             "version" => 1,
             "status" => "published",
             "branch" => "autonomous-init",
             "remote" => "origin",
             "base" => "main",
             "pushed" => true,
             "url" => "https://github.com/o/r/pull/12",
             "failure" => nil
           } = publish_json(ctx.state)

    assert File.stat!(Path.join(ctx.state, "publish.json")).mode |> Bitwise.band(0o777) == 0o600
  end

  test "the body is masked and rewritten before gh sees it (0600)", ctx do
    prev = System.get_env("ANTHROPIC_API_KEY")
    System.put_env("ANTHROPIC_API_KEY", @secret)

    on_exit(fn ->
      if prev,
        do: System.put_env("ANTHROPIC_API_KEY", prev),
        else: System.delete_env("ANTHROPIC_API_KEY")
    end)

    File.write!(Path.join(ctx.state, "pr-body.md"), "leaked #{@secret} here\n")
    assert 0 = Publish.run(%{state_dir: ctx.state}, gh: gh_ok())

    assert_received {:gh, args, _opts}
    body = Enum.at(args, Enum.find_index(args, &(&1 == "--body")) + 1)
    refute body =~ @secret
    assert body =~ "[masked:ANTHROPIC_API_KEY]"

    on_disk = File.read!(Path.join(ctx.state, "pr-body.md"))
    refute on_disk =~ @secret
    assert on_disk == body
    assert File.stat!(Path.join(ctx.state, "pr-body.md")).mode |> Bitwise.band(0o777) == 0o600
    refute File.exists?(Path.join(ctx.state, "pr-body.md.tmp"))
  end

  test "the operator's checkout, index and base are untouched", ctx do
    head = git!(ctx.repo, ["symbolic-ref", "HEAD"])
    main = git!(ctx.repo, ["rev-parse", "main"])
    status = git!(ctx.repo, ["status", "--porcelain"])
    refs = git!(ctx.repo, ["for-each-ref", "--format=%(refname) %(objectname)"])

    assert 0 = Publish.run(%{state_dir: ctx.state}, gh: gh_ok())

    assert git!(ctx.repo, ["symbolic-ref", "HEAD"]) == head
    assert git!(ctx.repo, ["rev-parse", "main"]) == main
    assert git!(ctx.repo, ["status", "--porcelain"]) == status
    refute File.exists?(Path.join(ctx.repo, ".autonomous.toml"))

    # only the local remote-tracking refs may differ; no local branch moved
    local = fn out ->
      out |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, "refs/heads/"))
    end

    assert local.(git!(ctx.repo, ["for-each-ref", "--format=%(refname) %(objectname)"])) ==
             local.(refs)
  end

  test "starts no session runtime and the module names none (FR-015)", ctx do
    assert 0 = Publish.run(%{state_dir: ctx.state}, gh: gh_ok())
    assert Process.whereis(Autonomous.Init.Runtime) == nil

    src = File.read!("lib/autonomous/init/publish.ex")
    refute src =~ ~r/Runtime\.|ensure_all_started|Session\.|alias .*Session|Jido\./
  end

  test "the :init_gh app env is the seam when no option is given", ctx do
    runner = gh_ok("https://github.com/o/r/pull/77")
    Application.put_env(:autonomous, :init_gh, runner)
    on_exit(fn -> Application.delete_env(:autonomous, :init_gh) end)

    assert 0 = Publish.run(%{state_dir: ctx.state})
    assert publish_json(ctx.state)["url"] == "https://github.com/o/r/pull/77"
  end

  test "a warning before the URL does not become the URL", ctx do
    runner = fn _args, _opts ->
      {"Warning: 1 uncommitted change\nhttps://github.com/o/r/pull/5\n", 0}
    end

    assert 0 = Publish.run(%{state_dir: ctx.state}, gh: runner)
    assert publish_json(ctx.state)["url"] == "https://github.com/o/r/pull/5"
  end

  describe "failures keep the work (US3)" do
    defp gh_fail(code \\ 1) do
      test = self()

      fn args, _opts ->
        send(test, {:gh_call, args})
        {"GraphQL: rejected\n", code}
      end
    end

    defp gh_calls do
      Stream.repeatedly(fn ->
        receive do
          {:gh_call, a} -> a
        after
          0 -> nil
        end
      end)
      |> Enum.take_while(& &1)
    end

    test "a diverging remote branch is push_failed: nothing forced, no gh call", ctx do
      clone = Path.join(Path.dirname(ctx.repo), "clone-div")
      System.cmd("git", ["clone", "-q", ctx.remote, clone])
      git!(clone, ["config", "user.email", "m@example.test"])
      git!(clone, ["config", "user.name", "Merger"])
      git!(clone, ["checkout", "-q", "-b", "autonomous-init"])
      File.write!(Path.join(clone, "other.txt"), "x\n")
      git!(clone, ["add", "."])
      git!(clone, ["commit", "-q", "-m", "someone else"])
      git!(clone, ["push", "-q", "origin", "autonomous-init"])
      remote_tip = git!(ctx.remote, ["rev-parse", "autonomous-init"])
      local_tip = git!(ctx.repo, ["rev-parse", "autonomous-init"])

      assert 91 = Publish.run(%{state_dir: ctx.state}, gh: gh_fail())

      assert git!(ctx.remote, ["rev-parse", "autonomous-init"]) == remote_tip
      assert git!(ctx.repo, ["rev-parse", "autonomous-init"]) == local_tip
      assert gh_calls() == []

      assert %{"status" => "push_failed", "pushed" => false, "url" => nil, "failure" => failure} =
               publish_json(ctx.state)

      assert failure =~ "autonomous-init"
    end

    test "gh failing after a good push is pr_failed with pushed: true; one gh call", ctx do
      assert 91 = Publish.run(%{state_dir: ctx.state}, gh: gh_fail())

      assert git!(ctx.remote, ["rev-list", "--count", "main..autonomous-init"]) == "1"
      assert [_one] = gh_calls()

      assert %{"status" => "pr_failed", "pushed" => true, "url" => nil, "failure" => failure} =
               publish_json(ctx.state)

      assert failure =~ "rejected"
    end

    test "no retry: a failed push runs git push once", ctx do
      File.rm!(Path.join(ctx.state, "pr-body.md"))
      assert 91 = Publish.run(%{state_dir: ctx.state}, gh: gh_fail())
      refute git!(ctx.remote, ["branch", "--list", "autonomous-init"]) =~ "autonomous-init"
    end

    test "a missing pr-body.md is push_failed with pushed: false", ctx do
      File.rm!(Path.join(ctx.state, "pr-body.md"))
      assert 91 = Publish.run(%{state_dir: ctx.state}, gh: gh_ok())
      assert %{"status" => "push_failed", "pushed" => false} = publish_json(ctx.state)
      assert git!(ctx.remote, ["branch", "--list", "autonomous-init"]) == ""
    end

    test "a missing prepare.json is push_failed with pushed: false", ctx do
      File.rm!(Path.join(ctx.state, "prepare.json"))
      assert 91 = Publish.run(%{state_dir: ctx.state}, gh: gh_ok())
      assert %{"status" => "push_failed", "pushed" => false} = publish_json(ctx.state)
    end

    test "the printed failure is masked and the commit is unchanged", ctx do
      prev = System.get_env("ANTHROPIC_API_KEY")
      System.put_env("ANTHROPIC_API_KEY", @secret)

      on_exit(fn ->
        if prev,
          do: System.put_env("ANTHROPIC_API_KEY", prev),
          else: System.delete_env("ANTHROPIC_API_KEY")
      end)

      leaky = fn _args, _opts -> {"denied for #{@secret}\n", 1} end
      commit = git!(ctx.repo, ["rev-parse", "autonomous-init"])

      assert 91 = Publish.run(%{state_dir: ctx.state}, gh: leaky)

      refute File.read!(Path.join(ctx.state, "publish.json")) =~ @secret
      assert git!(ctx.repo, ["rev-parse", "autonomous-init"]) == commit

      assert git!(ctx.repo, ["show", "--name-only", "--format=", "autonomous-init"]) ==
               ".autonomous.toml"
    end
  end
end
