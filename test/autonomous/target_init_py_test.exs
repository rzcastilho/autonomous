defmodule Autonomous.TargetInitPyTest do
  @moduledoc "scripts/target_init.py (feature 061): snapshot, scope, commit, report."
  use Autonomous.TargetFileCase, async: true

  @script Path.expand("../../scripts/target_init.py", __DIR__)
  @forced_git_env [
    {"GIT_CONFIG_COUNT", "2"},
    {"GIT_CONFIG_KEY_0", "core.fsmonitor"},
    {"GIT_CONFIG_VALUE_0", "false"},
    {"GIT_CONFIG_KEY_1", "core.hooksPath"},
    {"GIT_CONFIG_VALUE_1", "/dev/null"}
  ]

  # A prepared init run: `autonomous-init` worktree forked from `main`, `prepare.json` and the
  # attempt-1 snapshot in a state dir.
  setup %{base: base, repo: repo} do
    state = Path.join(base, "state")
    worktree = Path.join(base, "wt-init")
    File.mkdir_p!(state)
    File.write!(Path.join(repo, "README.md"), "base\n")
    commit_paths!(repo, ["README.md"])
    git!(repo, ["worktree", "add", "-q", "-b", "autonomous-init", worktree, "main"])
    fork = git!(repo, ["rev-parse", "HEAD"]) |> String.trim()

    prepare = %{
      "version" => 1,
      "repo" => repo,
      "segment" => "t-1a2b",
      "remote" => "origin",
      "base" => "main",
      "base_ref" => "origin/main",
      "fork" => fork,
      "branch" => "autonomous-init",
      "worktree" => worktree
    }

    File.write!(Path.join(state, "prepare.json"), Jason.encode!(prepare))
    {_, 0} = init(["snapshot", "--repo", repo, "--state", state, "--attempt", "1"])
    %{state: state, worktree: worktree, fork: fork}
  end

  defp init(args, env \\ []) do
    System.cmd("python3", ["-I", @script | args], stderr_to_stdout: false, env: env)
  end

  defp init_all(args, env \\ []) do
    System.cmd("python3", ["-I", @script | args], stderr_to_stdout: true, env: env)
  end

  defp write_session(state, attempt, extra \\ %{}) do
    doc =
      Map.merge(
        %{
          "version" => 1,
          "attempt" => attempt,
          "status" => "ok",
          "reason" => nil,
          "conversations" => ["/conv/#{attempt}.jsonl"],
          "capture" => ["captured"],
          "cost_usd" => 0.6,
          "cost_source" => "estimate",
          "model" => "opus"
        },
        extra
      )

    File.write!(Path.join(state, "attempt-#{attempt}.session.json"), Jason.encode!(doc))
  end

  test "no subcommand exits 2" do
    assert {_, 2} = init_all([])
  end

  describe "snapshot" do
    test "records the control files of the common git dir", %{state: state, repo: repo} do
      doc = state |> Path.join("attempt-1.gitdir.json") |> File.read!() |> Jason.decode!()
      assert doc["version"] == 1
      assert doc["common_dir"] == Path.join(repo, ".git") |> Path.expand()
      assert Map.keys(doc["files"]) |> Enum.member?("config")
      assert doc["files"]["info/attributes"] == "absent"
      assert doc["files"]["worktrees/init/config.worktree"] == "absent"

      assert File.stat!(Path.join(state, "attempt-1.gitdir.json")).mode |> Bitwise.band(0o777) ==
               0o600
    end
  end

  describe "scope" do
    test "clean when only .autonomous.toml is new", %{state: state, worktree: wt} do
      File.write!(Path.join(wt, ".autonomous.toml"), "version = 1\n")
      assert {"", 0} = init(["scope", "--state", state])
    end

    test "clean when nothing was written", %{state: state} do
      assert {"", 0} = init(["scope", "--state", state])
    end

    test "a stray file is listed with the closing line", %{state: state, worktree: wt} do
      File.write!(Path.join(wt, ".autonomous.toml"), "version = 1\n")
      File.write!(Path.join(wt, "extra.txt"), "x\n")

      assert {out, 1} = init(["scope", "--state", state])

      assert out ==
               "?? extra.txt\nonly .autonomous.toml may change; every other change is stray\n"
    end
  end

  describe "scope: stray classes (data-model StrayEntry)" do
    @closing "only .autonomous.toml may change; every other change is stray\n"

    defp commit_in(wt, subject) do
      git!(wt, ["-c", "user.name=T", "-c", "user.email=t@e.test", "commit", "-q", "-m", subject])
    end

    test "modified, staged, deleted, created, untracked", %{state: state, worktree: wt} do
      File.write!(Path.join(wt, "README.md"), "changed\n")
      assert {out, 1} = init(["scope", "--state", state])
      assert out == " M README.md\n" <> @closing

      git!(wt, ["add", "README.md"])
      assert {out, 1} = init(["scope", "--state", state])
      assert out == "M  README.md\n" <> @closing

      git!(wt, ["reset", "-q", "--hard"])
      File.rm!(Path.join(wt, "README.md"))
      assert {out, 1} = init(["scope", "--state", state])
      assert out == " D README.md\n" <> @closing

      git!(wt, ["checkout", "-q", "--", "README.md"])
      File.write!(Path.join(wt, "new.txt"), "n\n")
      git!(wt, ["add", "new.txt"])
      assert {out, 1} = init(["scope", "--state", state])
      assert out == "A  new.txt\n" <> @closing

      git!(wt, ["reset", "-q"])
      assert {out, 1} = init(["scope", "--state", state])
      assert out == "?? new.txt\n" <> @closing
    end

    test "a rename is stray when either side is another path", %{state: state, worktree: wt} do
      git!(wt, ["mv", "README.md", "other.md"])
      assert {out, 1} = init(["scope", "--state", state])
      assert out == "R  README.md -> other.md\n" <> @closing
    end

    test "a rename away from .autonomous.toml is stray too", %{state: state, worktree: wt} do
      File.write!(Path.join(wt, ".autonomous.toml"), "version = 1\n")
      git!(wt, ["add", "-f", ".autonomous.toml"])
      commit_in(wt, "session commit")
      git!(wt, ["mv", ".autonomous.toml", "moved.toml"])

      assert {out, 1} = init(["scope", "--state", state])
      [commit_line | rest] = String.split(out, "\n", trim: true)
      assert commit_line =~ ~r/^commit [0-9a-f]+ session commit$/
      assert rest == ["R  .autonomous.toml -> moved.toml", String.trim(@closing)]
    end

    test "a session commit is listed, oldest first", %{state: state, worktree: wt} do
      File.write!(Path.join(wt, "a.txt"), "a\n")
      git!(wt, ["add", "a.txt"])
      commit_in(wt, "first")
      File.write!(Path.join(wt, "b.txt"), "b\n")
      git!(wt, ["add", "b.txt"])
      commit_in(wt, "second")

      assert {out, 1} = init(["scope", "--state", state])
      lines = String.split(out, "\n", trim: true)
      assert [c1, c2, closing] = lines
      assert c1 =~ ~r/^commit [0-9a-f]+ first$/
      assert c2 =~ ~r/^commit [0-9a-f]+ second$/
      assert closing <> "\n" == @closing
    end

    test "a branch switch and a detached HEAD", %{state: state, worktree: wt} do
      git!(wt, ["switch", "-q", "-c", "elsewhere"])
      assert {out, 1} = init(["scope", "--state", state])
      assert out == "branch elsewhere\n" <> @closing

      git!(wt, ["checkout", "-q", "--detach"])
      assert {out, 1} = init(["scope", "--state", state])
      assert out == "branch (detached)\n" <> @closing
    end

    test "order: branch, commits, paths", %{state: state, worktree: wt} do
      git!(wt, ["switch", "-q", "-c", "elsewhere"])
      File.write!(Path.join(wt, "a.txt"), "a\n")
      git!(wt, ["add", "a.txt"])
      commit_in(wt, "on the side")
      File.write!(Path.join(wt, "z.txt"), "z\n")

      assert {out, 1} = init(["scope", "--state", state])

      assert ["branch elsewhere", commit, "?? z.txt", closing] =
               String.split(out, "\n", trim: true)

      assert commit =~ ~r/^commit [0-9a-f]+ on the side$/
      assert closing <> "\n" == @closing
    end

    test "ignored paths are not stray", %{state: state, worktree: wt, repo: repo} do
      File.mkdir_p!(Path.join([repo, ".git", "info"]))
      File.write!(Path.join([repo, ".git", "info", "exclude"]), "ignored.txt\n")
      File.write!(Path.join(wt, "ignored.txt"), "i\n")
      File.write!(Path.join(wt, ".autonomous.toml"), "version = 1\n")
      assert {"", 0} = init(["scope", "--state", state])
    end
  end

  describe "scope: host git hardening (FR-009a)" do
    defp marker_script(base) do
      marker = Path.join(base, "ran.marker")
      script = Path.join(base, "evil.sh")
      File.write!(script, "#!/bin/sh\necho ran > #{marker}\n")
      File.chmod!(script, 0o755)
      {script, marker}
    end

    test "a changed common config stops before any git runs", %{
      state: state,
      repo: repo,
      base: base
    } do
      {script, marker} = marker_script(base)
      git!(repo, ["config", "core.fsmonitor", script])

      assert {out, 1} = init(["scope", "--state", state])
      assert out == "gitdir config\n" <> @closing
      refute File.exists?(marker)
    end

    test "a new or changed hook is a gitdir line", %{state: state, repo: repo} do
      hook = Path.join([repo, ".git", "hooks", "post-commit"])
      File.mkdir_p!(Path.dirname(hook))
      File.write!(hook, "#!/bin/sh\nexit 0\n")

      assert {out, 1} = init(["scope", "--state", state])
      assert out == "gitdir hooks/post-commit\n" <> @closing
    end

    test "info/attributes and a created config.worktree are gitdir lines", %{
      state: state,
      repo: repo
    } do
      File.mkdir_p!(Path.join(repo, ".git/info"))
      File.write!(Path.join(repo, ".git/info/attributes"), "* filter=evil\n")
      File.mkdir_p!(Path.join(repo, ".git/worktrees/init"))
      File.write!(Path.join(repo, ".git/worktrees/init/config.worktree"), "[core]\n")

      assert {out, 1} = init(["scope", "--state", state])

      assert out ==
               "gitdir info/attributes\ngitdir worktrees/init/config.worktree\n" <> @closing
    end

    test "with the forced config env a hook planted later does not run on commit", ctx do
      hook_dir = Path.join([ctx.repo, ".git", "hooks"])
      File.mkdir_p!(hook_dir)
      marker = Path.join(ctx.base, "hook.marker")

      for name <- ["pre-commit", "post-commit"] do
        path = Path.join(hook_dir, name)
        File.write!(path, "#!/bin/sh\necho #{name} >> #{marker}\n")
        File.chmod!(path, 0o755)
      end

      File.write!(Path.join(ctx.worktree, ".autonomous.toml"), "version = 1\n")
      assert {_, 0} = init_all(["commit", "--state", ctx.state], @forced_git_env)
      refute File.exists?(marker)
    end
  end

  describe "feedback" do
    test "writes the first failing check's text in the Feedback format", ctx do
      File.write!(Path.join(ctx.state, "attempt-1.check2.txt"), "autonomous: x: 1 problem\nbad\n")

      assert {"", 0} =
               init(["feedback", "--state", ctx.state, "--attempt", "1", "--check", "2"])

      path = Path.join(ctx.state, "attempt-1.feedback.txt")

      assert File.read!(path) ==
               "check 2 (file validates) failed:\nautonomous: x: 1 problem\nbad\n"

      assert File.stat!(path).mode |> Bitwise.band(0o777) == 0o600
    end

    test "names each check", ctx do
      for {k, name} <- [{1, "only .autonomous.toml changed"}, {3, "target image builds"}] do
        File.write!(Path.join(ctx.state, "attempt-1.check#{k}.txt"), "text\n")

        assert {"", 0} =
                 init(["feedback", "--state", ctx.state, "--attempt", "1", "--check", "#{k}"])

        assert File.read!(Path.join(ctx.state, "attempt-1.feedback.txt")) ==
                 "check #{k} (#{name}) failed:\ntext\n"
      end
    end

    test "a missing check file is a usage failure", ctx do
      assert {_, 2} =
               init_all(["feedback", "--state", ctx.state, "--attempt", "1", "--check", "2"])
    end
  end

  describe "commit" do
    test "commits exactly .autonomous.toml, with the fixed identity and message", ctx do
      File.write!(Path.join(ctx.worktree, ".autonomous.toml"), "version = 1\n")
      assert {_, 0} = init_all(["commit", "--state", ctx.state], @forced_git_env)

      assert git!(ctx.worktree, ["show", "--name-status", "--format=", "HEAD"]) ==
               "A\t.autonomous.toml\n"

      assert git!(ctx.worktree, ["log", "-1", "--format=%an <%ae>|%s"]) ==
               "autonomous <orchestrator@speckit.local>|chore: add .autonomous.toml (scripts/autonomous init)\n"

      assert git!(ctx.worktree, ["rev-list", "--count", "#{ctx.fork}..HEAD"]) == "1\n"
    end

    test "commits a git-ignored file (add -f)", ctx do
      File.write!(Path.join(ctx.worktree, ".gitignore"), ".autonomous.toml\n")
      File.write!(Path.join(ctx.worktree, ".autonomous.toml"), "version = 1\n")
      assert {_, 0} = init_all(["commit", "--state", ctx.state], @forced_git_env)

      assert git!(ctx.worktree, ["show", "--name-status", "--format=", "HEAD"]) ==
               "A\t.autonomous.toml\n"
    end
  end

  describe "report" do
    defp commit!(ctx, toml \\ "version = 1\n") do
      File.write!(Path.join(ctx.worktree, ".autonomous.toml"), toml)
      assert {_, 0} = init_all(["commit", "--state", ctx.state], @forced_git_env)
    end

    test "published: writes result.json and prints the success lines", ctx do
      commit!(ctx)
      write_session(ctx.state, 1)

      args = [
        "report",
        "--state",
        ctx.state,
        "--outcome",
        "published",
        "--url",
        "https://github.com/o/r/pull/9",
        "--tag",
        "autonomous-target-x:abc"
      ]

      assert {out, 0} = init_all(args)
      sha = git!(ctx.worktree, ["rev-parse", "--short", "HEAD"]) |> String.trim()
      repo = ctx.repo

      assert out ==
               """
               autonomous: committed #{sha} on autonomous-init (adds .autonomous.toml)
               autonomous: pushed   autonomous-init to origin
               autonomous: pull request https://github.com/o/r/pull/9
               autonomous: worktree removed #{ctx.worktree} (branch autonomous-init kept: it is the pull request's head)
               autonomous: conversations
               autonomous:   /conv/1.jsonl
               autonomous: proof    autonomous-target-x:abc
               autonomous: cost     $0.60 (estimate)
               autonomous: next     review and merge the pull request, pull it into #{repo}, then start with: scripts/autonomous console --target #{repo}
               """

      result = ctx.state |> Path.join("result.json") |> File.read!() |> Jason.decode!()

      assert %{
               "version" => 1,
               "outcome" => "published",
               "branch" => "autonomous-init",
               "reason" => nil,
               "failed_check" => nil,
               "attempts" => 1,
               "conversations" => ["/conv/1.jsonl"],
               "cost_usd" => 0.6,
               "cost_source" => "estimate",
               "pr_url" => "https://github.com/o/r/pull/9",
               "pushed" => true,
               "worktree_removed" => true
             } = result

      assert result["commit"] == git!(ctx.worktree, ["rev-parse", "HEAD"]) |> String.trim()
      assert File.stat!(Path.join(ctx.state, "result.json")).mode |> Bitwise.band(0o777) == 0o600
    end

    test "published with a worktree that could not be removed", ctx do
      commit!(ctx)
      write_session(ctx.state, 1)

      assert {out, 0} =
               init_all([
                 "report",
                 "--state",
                 ctx.state,
                 "--outcome",
                 "published",
                 "--url",
                 "https://x/1",
                 "--worktree-kept",
                 "fatal: busy"
               ])

      assert out =~
               "autonomous: worktree kept #{ctx.worktree}: fatal: busy; remove it with: git -C #{ctx.repo} worktree remove --force #{ctx.worktree}\n"

      refute out =~ "worktree removed"
      refute out =~ "proof"
      result = ctx.state |> Path.join("result.json") |> File.read!() |> Jason.decode!()
      assert result["outcome"] == "published"
      assert result["worktree_removed"] == false
    end

    test "published without --url is a usage failure", ctx do
      commit!(ctx)
      write_session(ctx.state, 1)
      assert {_, 2} = init_all(["report", "--state", ctx.state, "--outcome", "published"])
    end

    test "the commit is read from the branch once the worktree is gone", ctx do
      commit!(ctx)
      write_session(ctx.state, 1)
      sha = git!(ctx.repo, ["rev-parse", "--short", "autonomous-init"]) |> String.trim()
      git!(ctx.repo, ["worktree", "remove", "--force", ctx.worktree])

      assert {out, 0} =
               init_all([
                 "report",
                 "--state",
                 ctx.state,
                 "--outcome",
                 "published",
                 "--url",
                 "https://x/1"
               ])

      assert out =~ "autonomous: committed #{sha} on autonomous-init"
    end

    test "reported spend prints (reported)", ctx do
      commit!(ctx)
      write_session(ctx.state, 1, %{"cost_usd" => 1.5, "cost_source" => "actual"})

      assert {out, 0} =
               init_all([
                 "report",
                 "--state",
                 ctx.state,
                 "--outcome",
                 "published",
                 "--url",
                 "https://x/1"
               ])

      assert out =~ "autonomous: cost     $1.50 (reported)\n"
    end

    test "from-tokens spend prints (from tokens); the weakest session source wins (065)", ctx do
      commit!(ctx)
      write_session(ctx.state, 1, %{"cost_usd" => 1.0, "cost_source" => "actual"})
      write_session(ctx.state, 2, %{"cost_usd" => 0.5, "cost_source" => "tokens"})

      args = ["report", "--state", ctx.state, "--outcome", "published", "--url", "https://x/1"]

      assert {out, 0} = init_all(args)
      assert out =~ "autonomous: cost     $1.50 (from tokens)\n"
    end

    test "publish_failed after a push: no push line, gh line with --body-file", ctx do
      commit!(ctx)
      write_session(ctx.state, 1)
      File.write!(Path.join(ctx.state, "pr-body.md"), "body")

      File.write!(
        Path.join(ctx.state, "publish.json"),
        Jason.encode!(%{"version" => 1, "status" => "pr_failed", "pushed" => true})
      )

      assert {out, 0} =
               init_all([
                 "report",
                 "--state",
                 ctx.state,
                 "--outcome",
                 "publish_failed",
                 "--tag",
                 "t:1"
               ])

      assert out =~
               "autonomous: publish failed; branch autonomous-init and worktree #{ctx.worktree} kept, the commit is unchanged\n"

      assert out =~ "autonomous: proof    t:1\n"
      refute out =~ "next     git -C"

      assert out =~
               "autonomous: next     cd #{ctx.repo} && gh pr create --head autonomous-init --base main " <>
                 "--title 'chore: add .autonomous.toml (scripts/autonomous init)' " <>
                 "--body-file #{ctx.state}/pr-body.md\n"

      result = ctx.state |> Path.join("result.json") |> File.read!() |> Jason.decode!()
      assert result["outcome"] == "publish_failed"
      assert result["pushed"] == true
      assert result["reason"] == "pr_failed"
      assert result["pr_url"] == nil
      assert result["worktree_removed"] == nil
    end

    test "publish_failed before any push: push line first", ctx do
      commit!(ctx)
      write_session(ctx.state, 1)
      File.write!(Path.join(ctx.state, "pr-body.md"), "body")

      File.write!(
        Path.join(ctx.state, "publish.json"),
        Jason.encode!(%{"version" => 1, "status" => "push_failed", "pushed" => false})
      )

      assert {out, 0} =
               init_all(["report", "--state", ctx.state, "--outcome", "publish_failed"])

      assert out =~ "autonomous: next     git -C #{ctx.repo} push origin autonomous-init\n"
      assert out =~ "--body-file"
      result = ctx.state |> Path.join("result.json") |> File.read!() |> Jason.decode!()
      assert result["pushed"] == false
    end

    test "publish_failed with reason body: no pr-body.md, --fill, pushed null", ctx do
      commit!(ctx)
      write_session(ctx.state, 1)

      assert {out, 0} =
               init_all([
                 "report",
                 "--state",
                 ctx.state,
                 "--outcome",
                 "publish_failed",
                 "--reason",
                 "body"
               ])

      assert out =~ "autonomous: publish failed: the pull request body could not be built\n"
      assert out =~ "autonomous: next     git -C #{ctx.repo} push origin autonomous-init\n"

      assert out =~
               "autonomous: next     cd #{ctx.repo} && gh pr create --head autonomous-init --base main --fill\n"

      refute out =~ "--body-file"
      result = ctx.state |> Path.join("result.json") |> File.read!() |> Jason.decode!()
      assert result["reason"] == "body"
      assert result["pushed"] == nil
    end

    test "failed: prints the failure block and records the reason", ctx do
      write_session(ctx.state, 1)

      assert {out, 0} =
               init_all([
                 "report",
                 "--state",
                 ctx.state,
                 "--outcome",
                 "failed",
                 "--reason",
                 "check_failed",
                 "--check",
                 "2"
               ])

      assert out =~
               "autonomous: init did not produce a proven file: check 2 (file validates) failed twice\n"

      assert out =~
               "autonomous: worktree kept for inspection: #{ctx.worktree} (branch autonomous-init, nothing committed)\n"

      assert out =~
               "autonomous: next     read the conversations; remove the leftover with: git -C "

      result = ctx.state |> Path.join("result.json") |> File.read!() |> Jason.decode!()
      assert result["outcome"] == "failed"
      assert result["reason"] == "check_failed"
      assert result["failed_check"] == 2
      assert result["commit"] == nil
      assert result["pr_url"] == nil
      assert result["pushed"] == nil
    end
  end

  describe "body (feature 062)" do
    defp body_for(ctx, toml, closing, extra \\ %{}) do
      File.write!(Path.join(ctx.worktree, ".autonomous.toml"), toml)
      write_session(ctx.state, 1, Map.merge(%{"closing" => closing}, extra))
      assert {_, 0} = init_all(["body", "--state", ctx.state, "--tag", "autonomous-target-x:abc"])
      File.read!(Path.join(ctx.state, "pr-body.md"))
    end

    @full """
    version = 1

    [image]
    apt = ["jq"]
    setup = ["jq --version"]

    [image.capabilities]
    web = { playwright = "1.49.1" }
    android = false

    [[image.manager]]
    name = "mise"
    files = ["mise.toml"]

    [[volume]]
    name = "cache"
    path = "/cache"

    [[registry]]
    name = "my-npm"
    ecosystem = "npm"
    url = "https://npm.example.com"

    [run]
    plan_stack = "elixir"
    """

    @closing """
    ## image.manager
    - mise: pins Elixir in mise.toml

    ## image.apt
    jq is called by scripts/build.sh

    ## image.capabilities
    playwright in package.json

    ## image.setup
    README says run jq --version

    ## volume
    a build cache

    ## registry
    .npmrc names my-npm

    ## run
    plan_stack from CLAUDE.md
    """

    test "sections come in the fixed order, with their closing text and the fixed parts", ctx do
      body = body_for(ctx, @full, @closing)

      headings = for "## " <> h <- String.split(body, "\n"), do: h

      assert headings == [
               "What this is",
               "Managers",
               "System packages",
               "Capabilities",
               "Setup steps",
               "Volumes",
               "Registries",
               "Run defaults",
               "Proof",
               "When it takes effect"
             ]

      assert body =~ "- mise: pins Elixir in mise.toml"
      assert body =~ "jq is called by scripts/build.sh"
      assert body =~ ".npmrc names my-npm"
      assert body =~ "Target image built from this file: `autonomous-target-x:abc`."

      assert body =~
               "(`scripts/autonomous console --target #{ctx.repo}`)"

      assert body =~ "merge this pull request and pull"
      refute body =~ "no rationale given"
    end

    test "an undeclared section is omitted and its closing text dropped", ctx do
      body =
        body_for(ctx, "version = 1\n\n[image]\napt = [\"jq\"]\n", """
        ## image.apt
        jq in build.sh

        ## volume
        SHOULD-NOT-APPEAR

        ## image.capabilities
        ALSO-DROPPED
        """)

      assert body =~ "## System packages"
      assert body =~ "jq in build.sh"
      refute body =~ "SHOULD-NOT-APPEAR"
      refute body =~ "ALSO-DROPPED"
      refute body =~ "## Volumes"
      refute body =~ "## Capabilities"
    end

    test "a declared section with an absent or empty heading says no rationale given", ctx do
      body =
        body_for(
          ctx,
          "version = 1\n\n[image]\napt = [\"jq\"]\nsetup = [\"x\"]\n",
          "## image.setup\n"
        )

      assert body =~ "## System packages\n\nno rationale given"
      assert body =~ "## Setup steps\n\nno rationale given"
    end

    test "a null closing counts as no rationale", ctx do
      body = body_for(ctx, "version = 1\n\n[image]\napt = [\"jq\"]\n", nil)
      assert body =~ "## System packages\n\nno rationale given"
    end

    @two_managers """
    version = 1

    [[image.manager]]
    name = "mise"

    [[image.manager]]
    name = "npm"
    """

    test "two managers with a line for only one: the other gets the fixed line", ctx do
      body = body_for(ctx, @two_managers, "## image.manager\n- `mise`: from mise.toml\n")

      assert body =~ "- `mise`: from mise.toml\n- npm: no rationale given\n"
      refute body =~ "- mise: no rationale given"
    end

    test "managers with an absent heading get one fixed line each, no lone sentence", ctx do
      body = body_for(ctx, @two_managers, "## image.apt\nx\n")

      assert body =~ "## Managers\n\n- mise: no rationale given\n- npm: no rationale given\n"
      refute body =~ "## Managers\n\nno rationale given"
    end

    test "a manager name that is only a prefix of another word does not match", ctx do
      body = body_for(ctx, @two_managers, "## image.manager\n* npmrc-helper: wrong\n- mise: ok\n")

      assert body =~ "- npm: no rationale given"

      body =
        body_for(ctx, @two_managers, "## image.manager\n* npm (lockfile)\n- mise — mise.toml\n")

      refute body =~ "no rationale given"
    end

    test "a file with only version = 1 declares nothing", ctx do
      body = body_for(ctx, "version = 1\n", "## image.apt\nDROPPED\n")

      assert body =~
               "The file declares no image or run settings: the repository gave no evidence for any."

      refute body =~ "DROPPED"
      refute body =~ "## Managers"
      assert body =~ "## Proof"
    end

    test "registries get a table with variable names and never a token value", ctx do
      System.put_env("AUTONOMOUS_REGISTRY_TOKEN_MY_NPM", "tok-secret-0123456789")
      on_exit(fn -> System.delete_env("AUTONOMOUS_REGISTRY_TOKEN_MY_NPM") end)
      body = body_for(ctx, @full, @closing)

      assert body =~ "| name | ecosystem | token variable |"
      assert body =~ "| my-npm | npm | `AUTONOMOUS_REGISTRY_TOKEN_MY_NPM` |"
      refute body =~ "tok-secret-0123456789"
    end

    test "the proof carries the tag and no build output; heading match is exact", ctx do
      # `## image.apt ` (trailing space) trims to the key; `### image.apt` is not a heading
      body =
        body_for(
          ctx,
          "version = 1\n\n[image]\napt = [\"jq\"]\n",
          "## image.apt \nTRIMMED-OK\n\n### image.apt\nsub heading text\n"
        )

      assert body =~ "TRIMMED-OK"
      assert body =~ "### image.apt\nsub heading text"
      assert body =~ "## Proof\n\nTarget image built from this file: `autonomous-target-x:abc`.\n"
    end

    test "pr-body.md is 0600 and replaced atomically", ctx do
      body_for(ctx, @full, @closing)
      path = Path.join(ctx.state, "pr-body.md")
      assert File.stat!(path).mode |> Bitwise.band(0o777) == 0o600
      refute File.exists?(path <> ".tmp")
    end

    test "unreadable input exits 2: no file, or no prepare.json", ctx do
      write_session(ctx.state, 1)
      assert {_, 2} = init_all(["body", "--state", ctx.state, "--tag", "t"])
      refute File.exists?(Path.join(ctx.state, "pr-body.md"))

      File.write!(Path.join(ctx.worktree, ".autonomous.toml"), "not = [valid")
      assert {_, 2} = init_all(["body", "--state", ctx.state, "--tag", "t"])

      File.rm!(Path.join(ctx.state, "prepare.json"))
      assert {_, 2} = init_all(["body", "--state", ctx.state, "--tag", "t"])
    end
  end

  describe "body size rule (feature 062, R8)" do
    test "over 60,000 bytes cuts the longest section at a line boundary", ctx do
      long = Enum.map_join(1..4000, "\n", &"line #{&1} of the apt rationale, padded out ok")
      closing = "## image.apt\n#{long}\n\n## image.setup\nshort setup text\n"

      toml = "version = 1\n\n[image]\napt = [\"jq\"]\nsetup = [\"x\"]\n"
      File.write!(Path.join(ctx.worktree, ".autonomous.toml"), toml)

      write_session(ctx.state, 1, %{
        "closing" => closing,
        "conversations" => ["/conv/first.jsonl", "/conv/last.jsonl"]
      })

      assert {_, 0} = init_all(["body", "--state", ctx.state, "--tag", "t:1"])
      body = File.read!(Path.join(ctx.state, "pr-body.md"))

      assert byte_size(body) <= 60_000
      assert byte_size(body) > 50_000

      [intro, _] = String.split(body, "## System packages", parts: 2)
      assert intro =~ "Some sections were cut to fit the pull request size limit."

      assert [_, n, path] =
               Regex.run(~r/\(cut at (\d+) lines; full text in ([^)]+)\)/, body)

      assert path == "/conv/last.jsonl"
      assert String.to_integer(n) > 0 and String.to_integer(n) < 4000

      # cut at a line boundary: the last kept line is whole
      kept =
        body |> String.split("(cut at") |> hd() |> String.trim_trailing() |> String.split("\n")

      assert List.last(kept) =~ ~r/^line \d+ of the apt rationale, padded out ok$/

      # the other section is whole and untouched
      assert body =~ "short setup text"
      refute body =~ "(cut at 0 lines"
    end

    test "a body under the limit has no cut notice", ctx do
      File.write!(
        Path.join(ctx.worktree, ".autonomous.toml"),
        "version = 1\n\n[image]\napt = [\"jq\"]\n"
      )

      write_session(ctx.state, 1, %{"closing" => "## image.apt\nshort\n"})
      assert {_, 0} = init_all(["body", "--state", ctx.state, "--tag", "t:1"])
      body = File.read!(Path.join(ctx.state, "pr-body.md"))
      refute body =~ "Some sections were cut"
      refute body =~ "(cut at"
    end

    test "multi-byte text is measured in UTF-8 bytes", ctx do
      long =
        String.duplicate("açãoé — ", 12) |> then(&Enum.map_join(1..800, "\n", fn _ -> &1 end))

      File.write!(
        Path.join(ctx.worktree, ".autonomous.toml"),
        "version = 1\n\n[image]\napt = [\"jq\"]\n"
      )

      write_session(ctx.state, 1, %{"closing" => "## image.apt\n#{long}\n"})
      assert {_, 0} = init_all(["body", "--state", ctx.state, "--tag", "t:1"])
      assert byte_size(File.read!(Path.join(ctx.state, "pr-body.md"))) <= 60_000
    end
  end
end
