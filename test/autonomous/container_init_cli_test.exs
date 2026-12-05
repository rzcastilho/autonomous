defmodule Autonomous.ContainerInitCliTest do
  @moduledoc """
  Runs the real `scripts/autonomous init` against a stub `docker` (feature 061,
  contracts/wrapper-init-cli.md). The stub plays the `init-session` container: it prepares the
  worktree, writes the agent's files and the session record (`StubDocker` `:init`).
  """
  use ExUnit.Case, async: true

  alias Autonomous.StubDocker
  alias Autonomous.TargetFileCase

  @wrapper Path.expand("../../scripts/autonomous", __DIR__)
  @segment "t-1a2b"

  @pr_url "https://github.com/o/r/pull/7"

  defp published_record(extra \\ %{}) do
    Map.merge(
      %{
        version: 1,
        status: "published",
        branch: "autonomous-init",
        remote: "origin",
        base: "main",
        pushed: true,
        url: @pr_url,
        failure: nil
      },
      extra
    )
  end

  # A target checkout with a local bare remote already holding `main` (so `origin/main` exists).
  defp setup_env(opts \\ []) do
    base = Path.join(System.tmp_dir!(), "init_cli_#{System.unique_integer([:positive])}")
    home = Path.join(base, "home")
    repo = Path.join(base, "repo")
    remote = Path.join(base, "remote.git")
    idbin = Path.join(base, "idbin")
    for dir <- [home, repo, idbin], do: File.mkdir_p!(dir)
    System.cmd("git", ["init", "-q", "--bare", "-b", "main", remote])
    TargetFileCase.init_repo!(repo)
    TargetFileCase.git!(repo, ["remote", "add", "origin", remote])
    TargetFileCase.git!(repo, ["push", "-q", "origin", "main"])
    on_exit(fn -> File.rm_rf!(base) end)

    id = Path.join(idbin, "id")

    File.write!(id, """
    #!/bin/sh
    case "$1" in
      -u) echo 1000 ;;
      -g) echo 1000 ;;
      *) echo "uid=1000 gid=1000" ;;
    esac
    """)

    File.chmod!(id, 0o755)

    state_root = Path.join(home, ".autonomous")
    worktree = Path.join([state_root, "worktrees", @segment, "init"])

    init =
      Map.merge(
        %{
          repo: repo,
          worktree: worktree,
          fork_ref: "origin/main",
          segment: @segment,
          attempts: %{
            "1" => %{files: %{".autonomous.toml" => "version = 1\n"}, cost_source: "estimate"}
          }
        },
        Keyword.get(opts, :init, %{})
      )

    # Feature 062: the publish container (third run) succeeds unless a test scripts it.
    init =
      Map.update!(init, :attempts, fn attempts ->
        Map.put_new(attempts, "publish", %{exit: 0, record: published_record()})
      end)

    docker = StubDocker.install(base, Keyword.put(Keyword.drop(opts, [:init]), :init, init))

    %{
      base: base,
      home: home,
      repo: repo,
      remote: remote,
      idbin: idbin,
      docker: docker,
      state_root: state_root,
      worktree: worktree
    }
  end

  defp run(ctx, args \\ nil, extra_env \\ []) do
    args = args || ["init", "--target", ctx.repo, "--no-ssh-agent"]

    # `extra_env` comes last so a test can override a variable (a later entry wins).
    env =
      [
        {"PATH", ctx.idbin <> ":" <> ctx.docker.bin <> ":" <> System.get_env("PATH")},
        {"HOME", ctx.home},
        {"XDG_CONFIG_HOME", Path.join(ctx.base, "xdg")},
        {"SSH_AUTH_SOCK", ""},
        {"GH_CONFIG_DIR", ""}
      ] ++ extra_env

    System.cmd("sh", [@wrapper | args], env: env, stderr_to_stdout: true)
  end

  # The wrapper's own lines, without the target image build's progress (`image` lines, check 3's
  # stderr, shown live).
  defp wrapper_lines({out, code}) do
    lines =
      out
      |> String.split("\n")
      |> Enum.filter(&String.starts_with?(&1, "autonomous:"))
      |> Enum.reject(&String.starts_with?(&1, "autonomous: image    "))

    {lines, code}
  end

  defp state_dir(ctx) do
    [dir] = Path.wildcard(Path.join([ctx.state_root, "init", @segment, "2*"]))
    dir
  end

  defp argvs(ctx), do: StubDocker.argvs(ctx.docker)

  describe "happy path" do
    test "one session, three checks, one commit; success block line for line" do
      ctx = setup_env()
      main_before = TargetFileCase.git!(ctx.repo, ["rev-parse", "main"])

      {out, code} = run(ctx)
      assert code == 0, out
      state = state_dir(ctx)
      fork = TargetFileCase.git!(ctx.repo, ["rev-parse", "origin/main"]) |> String.trim()

      commit =
        TargetFileCase.git!(ctx.repo, ["rev-parse", "--short", "autonomous-init"])
        |> String.trim()

      [tag] = for "autonomous-target-" <> _ = line <- target_tags(ctx), do: line

      {lines, 0} = wrapper_lines({out, code})

      assert lines == [
               "autonomous: init     #{ctx.repo}",
               "autonomous: base     origin/main @ #{String.slice(fork, 0, 7)}",
               "autonomous: worktree #{ctx.worktree}",
               "autonomous: attempt 1  session ok  (conversation /conv/init/#{Path.basename(state)}/c1.jsonl)",
               "autonomous: check 1  only .autonomous.toml changed  ok",
               "autonomous: check 2  file validates  ok",
               "autonomous: check 3  target image builds  ok (#{tag})",
               "autonomous: committed #{commit} on autonomous-init (adds .autonomous.toml)",
               "autonomous: pushed   autonomous-init to origin",
               "autonomous: pull request #{@pr_url}",
               "autonomous: worktree removed #{ctx.worktree} (branch autonomous-init kept: it is the pull request's head)",
               "autonomous: conversations",
               "autonomous:   /conv/init/#{Path.basename(state)}/c1.jsonl",
               "autonomous: proof    #{tag}",
               "autonomous: cost     $0.60 (estimate)",
               "autonomous: next     review and merge the pull request, pull it into #{ctx.repo}, then start with: scripts/autonomous console --target #{ctx.repo}"
             ]

      # exactly one commit adding only the file; the operator's checkout and base are untouched
      assert TargetFileCase.git!(ctx.repo, [
               "show",
               "--name-status",
               "--format=",
               "autonomous-init"
             ]) ==
               "A\t.autonomous.toml\n"

      assert TargetFileCase.git!(ctx.repo, ["rev-parse", "main"]) == main_before
      assert TargetFileCase.git!(ctx.repo, ["symbolic-ref", "HEAD"]) == "refs/heads/main\n"
      refute File.exists?(Path.join(ctx.repo, ".autonomous.toml"))

      # the worktree is gone, the local branch (the pull request's head) stays (FR-016)
      refute File.exists?(ctx.worktree)

      assert TargetFileCase.git!(ctx.repo, ["branch", "--list", "autonomous-init"]) =~
               "autonomous-init"

      assert result(ctx)["outcome"] == "published"
      assert result(ctx)["pr_url"] == @pr_url
      assert result(ctx)["pushed"] == true
      assert result(ctx)["worktree_removed"] == true
    end

    test "publish: body, then the publish container with the session's overlays, then the report (062)" do
      ctx = setup_env()
      log = Path.join(ctx.base, "python.log")
      python = Path.join(ctx.docker.bin, "python3")
      {real, 0} = System.cmd("python3", ["-c", "import sys; print(sys.executable)"])
      File.rm!(python)

      File.write!(python, """
      #!/bin/sh
      echo "$(basename "$1") $2 $*" >> "#{log}"
      exec #{String.trim(real)} "$@"
      """)

      File.chmod!(python, 0o755)
      {out, code} = run(ctx)
      assert code == 0, out
      state = state_dir(ctx)

      [tag] = for "autonomous-target-" <> _ = line <- target_tags(ctx), do: line

      calls = log |> File.read!() |> String.split("\n", trim: true)
      index = fn prefix -> Enum.find_index(calls, &String.starts_with?(&1, prefix)) end
      assert index.("target_init.py commit") < index.("target_init.py body")
      assert Enum.any?(calls, &(&1 =~ ~r/target_init.py body .*--state #{state} --tag #{tag}$/))
      field = Enum.find_index(calls, &(&1 =~ "target_init.py field" and &1 =~ "--file publish"))
      assert index.("target_init.py body") < field
      assert field < Enum.find_index(calls, &String.starts_with?(&1, "target_init.py report"))
      assert Enum.any?(calls, &(&1 =~ "--outcome published --url #{@pr_url} --tag #{tag}"))
      refute Enum.any?(calls, &(&1 =~ "--outcome committed"))

      session_argv = session_argv(ctx, "1")
      publish_argv = publish_argv(ctx)

      assert String.contains?(
               publish_argv,
               " run --rm --no-deps -T -e AUTONOMOUS_INIT_STATE=#{state} -e AUTONOMOUS_INIT_ATTEMPT=publish dev init-session"
             )

      # same compose project and overlay files as the session run
      [session_head | _] = String.split(session_argv, " run --rm ")
      [publish_head | _] = String.split(publish_argv, " run --rm ")
      assert session_head == publish_head

      # one publish run, after both session-less steps; no model run in it
      assert publish_runs(ctx) == 1
      assert session_attempts(ctx) == ["1"]
    end

    test "the publish run comes after the checks: argv order" do
      ctx = setup_env()
      assert {_, 0} = run(ctx)
      all = argvs(ctx)

      session = Enum.find_index(all, &String.contains?(&1, "AUTONOMOUS_INIT_ATTEMPT=1"))
      build = Enum.find_index(all, &String.starts_with?(&1, "build "))
      publish = Enum.find_index(all, &String.contains?(&1, "AUTONOMOUS_INIT_ATTEMPT=publish"))
      assert session < build and build < publish
    end

    test "the worktree is removed with hardened git; a removal failure is a warning, exit 0" do
      ctx2 =
        setup_env(
          init: %{
            attempts: %{
              "1" => %{files: %{".autonomous.toml" => "version = 1\n"}},
              "publish" => %{
                exit: 0,
                record: published_record(),
                after_files: %{"stray.txt" => "left by someone\n"}
              }
            }
          }
        )

      {out, code} = run(ctx2)
      assert code == 0, out

      assert out =~
               "autonomous: worktree kept #{ctx2.worktree}: "

      assert out =~
               "remove it with: git -C #{ctx2.repo} worktree remove --force #{ctx2.worktree}"

      refute out =~ "worktree removed"
      assert File.dir?(ctx2.worktree)
      assert result(ctx2)["outcome"] == "published"
      assert result(ctx2)["worktree_removed"] == false
      assert out =~ "autonomous: pull request #{@pr_url}"
    end

    test "a body failure publishes nothing: 91, the commit kept, --fill hand-publish lines (062)" do
      ctx = setup_env()
      python = Path.join(ctx.docker.bin, "python3")
      {real, 0} = System.cmd("python3", ["-c", "import sys; print(sys.executable)"])
      File.rm!(python)

      File.write!(python, """
      #!/bin/sh
      if [ "$(basename "$1")" = target_init.py ] && [ "$2" = body ]; then
        echo "autonomous: body: cannot read the closing message" >&2
        exit 2
      fi
      exec #{String.trim(real)} "$@"
      """)

      File.chmod!(python, 0o755)
      {out, code} = run(ctx)
      assert code == 91, out

      assert out =~ "autonomous: body: cannot read the closing message"
      assert out =~ "autonomous: publish failed: the pull request body could not be built"

      assert out =~
               "autonomous: publish failed; branch autonomous-init and worktree #{ctx.worktree} kept, the commit is unchanged"

      assert out =~ "autonomous: next     git -C #{ctx.repo} push origin autonomous-init"

      assert out =~
               "autonomous: next     cd #{ctx.repo} && gh pr create --head autonomous-init --base main --fill"

      refute out =~ "--body-file"
      assert out =~ "autonomous: proof    autonomous-target-"

      assert publish_runs(ctx) == 0
      assert File.dir?(ctx.worktree)
      assert commits_on_branch(ctx) == "1"
      assert result(ctx)["outcome"] == "publish_failed"
      assert result(ctx)["reason"] == "body"
      assert result(ctx)["pr_url"] == nil
    end

    test "the session container argv and the state directory" do
      ctx = setup_env()
      assert {_, 0} = run(ctx)
      state = state_dir(ctx)

      assert Enum.any?(argvs(ctx), fn argv ->
               String.contains?(argv, "compose -p autonomous-#{@segment} ") and
                 String.contains?(
                   argv,
                   " run --rm --no-deps -T -e AUTONOMOUS_INIT_STATE=#{state} -e AUTONOMOUS_INIT_ATTEMPT=1 dev init-session"
                 )
             end)

      assert File.stat!(state).mode |> Bitwise.band(0o777) == 0o700
      assert File.exists?(Path.join(state, "attempt-1.gitdir.json"))
      assert File.exists?(Path.join(state, "result.json"))
      # the lock file sits beside the stamped directory
      assert File.exists?(Path.join([ctx.state_root, "init", @segment, "init.lock"]))
    end

    test "check 3 builds the image on the base image from the worktree" do
      ctx = setup_env()
      assert {_, 0} = run(ctx)

      assert Enum.any?(argvs(ctx), &String.starts_with?(&1, "build "))
      # no engine image unless the file declares docker = true
      refute Enum.any?(argvs(ctx), &String.contains?(&1, "--target engine"))
    end

    test "host-side git is hardened for steps 11-14 only (FR-009a)" do
      ctx = setup_env()
      log = Path.join(ctx.base, "python.log")
      python = Path.join(ctx.docker.bin, "python3")
      {real, 0} = System.cmd("python3", ["-c", "import sys; print(sys.executable)"])
      File.rm!(python)

      File.write!(python, """
      #!/bin/sh
      echo "$(basename "$1") $2 count=${GIT_CONFIG_COUNT:-unset} fsmonitor=${GIT_CONFIG_VALUE_0:-} hooks=${GIT_CONFIG_VALUE_1:-}" >> "#{log}"
      exec #{String.trim(real)} "$@"
      """)

      File.chmod!(python, 0o755)
      {out, code} = run(ctx)
      assert code == 0, out

      calls = log |> File.read!() |> String.split("\n", trim: true)

      forced = "count=2 fsmonitor=false hooks=/dev/null"
      assert "target_init.py snapshot count=unset fsmonitor= hooks=" in calls
      assert "target_init.py scope #{forced}" in calls
      assert "target_file.py check #{forced}" in calls
      assert "target_file.py registries #{forced}" in calls
      assert "target_image.py ensure #{forced}" in calls
      assert "target_init.py commit #{forced}" in calls
    end

    test "a declared registry prints the token hand-over line" do
      ctx =
        setup_env(
          init: %{
            attempts: %{
              "1" => %{
                files: %{
                  ".autonomous.toml" =>
                    "version = 1\n[[registry]]\nname = \"acme\"\necosystem = \"npm\"\nurl = \"https://npm.acme.test/\"\n"
                }
              }
            }
          }
        )

      {out, code} = run(ctx, nil, [{"AUTONOMOUS_REGISTRY_TOKEN_ACME", "tok-123456789"}])
      assert code == 0, out

      assert out =~
               "autonomous: check 3  hands $AUTONOMOUS_REGISTRY_TOKEN_ACME to build steps written by the agent (not yet reviewed)"

      refute out =~ "tok-123456789"
    end
  end

  describe "--harness / --model (066)" do
    defp init_args(ctx, extra), do: ["init", "--target", ctx.repo, "--no-ssh-agent"] ++ extra

    defp session_argvs(ctx), do: Enum.filter(argvs(ctx), &String.contains?(&1, " init-session"))

    test "without either flag the session argv carries neither variable (byte-identical to 062)" do
      ctx = setup_env()
      assert {_, 0} = run(ctx)

      for argv <- session_argvs(ctx) do
        refute argv =~ "AUTONOMOUS_INIT_HARNESS"
        refute argv =~ "AUTONOMOUS_INIT_MODEL"
      end
    end

    test "both flags travel in the init-session input env, after the attempt" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, init_args(ctx, ["--harness", "claude", "--model", "sonnet"]))

      assert Enum.any?(argvs(ctx), fn argv ->
               argv =~
                 " -e AUTONOMOUS_INIT_ATTEMPT=1 -e AUTONOMOUS_INIT_HARNESS=claude -e AUTONOMOUS_INIT_MODEL=sonnet dev init-session"
             end)
    end

    test "the --flag=value forms, and --model alone, are accepted" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, init_args(ctx, ["--harness=claude", "--model=opus"]))
      ctx = setup_env()
      assert {_, 0} = run(ctx, init_args(ctx, ["--model", "opus"]))

      assert Enum.any?(argvs(ctx), fn argv ->
               argv =~
                 " -e AUTONOMOUS_INIT_ATTEMPT=1 -e AUTONOMOUS_INIT_MODEL=opus dev init-session"
             end)
    end

    test "an unknown harness is 2, one line, before any docker call" do
      ctx = setup_env()
      {out, code} = run(ctx, init_args(ctx, ["--harness", "nope"]))
      assert code == 2, out
      assert out =~ "autonomous: --harness: is not one of claude"
      assert argvs(ctx) == []
      assert no_state?(ctx)
    end

    test "a model the harness does not accept is 2 with the rule, before any docker call" do
      ctx = setup_env()
      {out, code} = run(ctx, init_args(ctx, ["--model", "haiku"]))
      assert code == 2, out
      assert out =~ "autonomous: --model: is not accepted by harness claude (one of opus, sonnet)"
      assert argvs(ctx) == []
    end

    test "a repeated or empty flag is 2" do
      for args <- [
            ["--harness", "claude", "--harness", "claude"],
            ["--model", "opus", "--model=opus"],
            ["--harness", ""],
            ["--model="]
          ] do
        ctx = setup_env()
        {out, code} = run(ctx, init_args(ctx, args))
        assert code == 2, "#{inspect(args)}: #{out}"
        assert argvs(ctx) == []
      end
    end

    test "the flags are init's own: another command refuses them as unknown options" do
      ctx = setup_env()
      {out, code} = run(ctx, ["console", "--target", ctx.repo, "--harness", "claude"])
      assert code == 2, out
      assert out =~ "unknown option"
    end

    test "the existing-file refusal (86) is checked before the flags" do
      ctx = setup_env()
      File.write!(Path.join(ctx.repo, ".autonomous.toml"), "version = 1\n")
      {_out, code} = run(ctx, init_args(ctx, ["--harness", "nope"]))
      assert code == 86
    end
  end

  describe "refusals before any session (US2)" do
    defp no_state?(ctx) do
      not File.exists?(ctx.worktree) and
        TargetFileCase.git!(ctx.repo, ["branch", "--list", "autonomous-init"]) == ""
    end

    test "a file in the checkout is 86 with no docker call" do
      for kind <- [:file, :dangling_symlink] do
        ctx = setup_env()
        path = Path.join(ctx.repo, ".autonomous.toml")

        case kind do
          :file -> File.write!(path, "version = 1\n")
          :dangling_symlink -> File.ln_s!("nowhere.toml", path)
        end

        {out, code} = run(ctx)
        assert code == 86, out

        assert out =~
                 "autonomous: #{ctx.repo} already has .autonomous.toml (in the checkout); " <>
                   "init writes only a first file. Edit it and start with: " <>
                   "scripts/autonomous console --target #{ctx.repo}"

        assert argvs(ctx) == []
        assert no_state?(ctx)
        refute File.exists?(Path.join(ctx.state_root, "init"))
      end
    end

    test "python3 older than 3.11 is 2, naming the tool" do
      ctx = setup_env()
      python = Path.join(ctx.docker.bin, "python3")
      {real, 0} = System.cmd("python3", ["-c", "import sys; print(sys.executable)"])
      File.rm!(python)

      File.write!(python, """
      #!/bin/sh
      case "$2" in *version_info*) exit 1 ;; esac
      exec #{String.trim(real)} "$@"
      """)

      File.chmod!(python, 0o755)
      {out, code} = run(ctx)
      assert code == 2, out
      assert out =~ "autonomous: init needs python3 >= 3.11"
      assert argvs(ctx) == []
    end

    test "a host without flock is 2, naming the tool" do
      ctx = setup_env()
      farm = Path.join(ctx.base, "nobin")
      File.mkdir_p!(farm)

      for dir <- String.split(System.get_env("PATH"), ":"),
          File.dir?(dir),
          name <- File.ls!(dir),
          name not in ["flock", "docker", "python3", "id"] do
        File.ln_s(Path.join(dir, name), Path.join(farm, name))
      end

      path = Enum.join([ctx.idbin, ctx.docker.bin, farm], ":")
      {out, code} = run(ctx, nil, [{"PATH", path}])
      assert code == 2, out
      assert out =~ "autonomous: init needs flock (util-linux) on the host (not found)"
      assert argvs(ctx) == []
    end

    test "no base image is 5, unchanged" do
      ctx = setup_env(image: false)
      {out, code} = run(ctx)
      assert code == 5, out
      assert out =~ "not found; run scripts/autonomous build"
      assert no_state?(ctx)
    end

    test "a second init while one holds the lock is 87" do
      ctx = setup_env()
      lock_dir = Path.join([ctx.state_root, "init", @segment])
      File.mkdir_p!(lock_dir)
      lock = Path.join(lock_dir, "init.lock")
      flock = System.find_executable("flock")

      port =
        Port.open({:spawn_executable, flock}, [:binary, args: [lock, "sleep", "30"]])

      {:os_pid, os_pid} = Port.info(port, :os_pid)
      Process.sleep(500)

      try do
        {out, code} = run(ctx)
        assert code == 87, out

        assert out =~
                 "autonomous: another init is running for #{ctx.repo} " <>
                   "(branch autonomous-init, worktree #{ctx.worktree}); " <>
                   "wait for it to finish, then run init again"

        assert no_state?(ctx)
        # no stamped state directory was created by the loser
        assert Path.wildcard(Path.join(lock_dir, "2*")) == []
      after
        System.cmd("kill", [Integer.to_string(os_pid)])
      end
    end

    test "a container refusal (86/87/88/90/92/93) is passed through; no check, no commit; state dir removed (062)" do
      for code <- [86, 87, 88, 90, 92, 93] do
        ctx = setup_env(init: %{prepare: false, attempts: %{"1" => %{exit: code}}})
        {out, exit} = run(ctx)
        assert exit == code, out

        refute Enum.any?(argvs(ctx), &String.starts_with?(&1, "build "))
        assert no_state?(ctx)
        refute out =~ "check 1"
        # a refusal leaves no stamped state directory (FR-009, SC-002); the lock file and the
        # segment's init directory stay
        assert Path.wildcard(Path.join([ctx.state_root, "init", @segment, "2*"])) == []
        assert File.exists?(Path.join([ctx.state_root, "init", @segment, "init.lock"]))
        # no second attempt, no publish run
        assert session_runs(ctx) == 1
        refute Enum.any?(argvs(ctx), &String.contains?(&1, "AUTONOMOUS_INIT_ATTEMPT=publish"))
      end
    end

    test "a failed session (89) keeps the state directory (062)" do
      ctx = setup_env(init: %{attempts: %{"1" => %{exit: 89, session: "failed"}}})
      {out, exit} = run(ctx)
      assert exit == 89, out
      assert publish_runs(ctx) == 0
      assert [dir] = Path.wildcard(Path.join([ctx.state_root, "init", @segment, "2*"]))
      assert File.exists?(Path.join(dir, "result.json"))
    end
  end

  # Two attempts that behave the same: a check fails twice at the same place.
  defp both(files, extra \\ %{}) do
    attempt = Map.merge(%{files: files}, extra)
    %{attempts: %{"1" => attempt, "2" => attempt}}
  end

  defp read_state(ctx, name), do: ctx |> state_dir() |> Path.join(name) |> File.read!()

  # Session runs only (attempts 1 and 2); the publish run (062) is counted apart.
  defp session_runs(ctx), do: length(session_attempts(ctx))

  defp session_attempts(ctx) do
    for argv <- argvs(ctx),
        String.ends_with?(argv, " init-session"),
        [_, n] <- [Regex.run(~r/AUTONOMOUS_INIT_ATTEMPT=(\d)/, argv)],
        do: n
  end

  defp publish_runs(ctx),
    do: Enum.count(argvs(ctx), &String.contains?(&1, "AUTONOMOUS_INIT_ATTEMPT=publish"))

  defp session_argv(ctx, attempt),
    do: Enum.find(argvs(ctx), &String.contains?(&1, "AUTONOMOUS_INIT_ATTEMPT=#{attempt} "))

  defp publish_argv(ctx),
    do: Enum.find(argvs(ctx), &String.contains?(&1, "AUTONOMOUS_INIT_ATTEMPT=publish"))

  defp built?(ctx), do: Enum.any?(argvs(ctx), &String.starts_with?(&1, "build "))

  defp commits_on_branch(ctx) do
    fork = TargetFileCase.git!(ctx.repo, ["rev-parse", "origin/main"]) |> String.trim()

    TargetFileCase.git!(ctx.repo, ["rev-list", "--count", "#{fork}..autonomous-init"])
    |> String.trim()
  end

  defp result(ctx), do: read_state(ctx, "result.json") |> Jason.decode!()

  describe "publish outcomes (062, US3)" do
    defp failed_publish(extra \\ %{}) do
      setup_env(
        init: %{
          attempts: %{
            "1" => %{files: %{".autonomous.toml" => "version = 1\n"}, cost_source: "estimate"},
            "publish" =>
              Map.merge(
                %{
                  exit: 91,
                  record:
                    published_record(%{
                      status: "push_failed",
                      pushed: false,
                      url: nil,
                      failure: "publish failed: push rejected"
                    })
                },
                extra
              )
          }
        }
      )
    end

    defp push_line(ctx), do: "autonomous: next     git -C #{ctx.repo} push origin autonomous-init"

    test "exit 91 keeps branch and worktree and prints both hand-publish lines" do
      ctx = failed_publish()
      {out, code} = run(ctx)
      assert code == 91, out

      assert out =~
               "autonomous: publish failed; branch autonomous-init and worktree #{ctx.worktree} kept, the commit is unchanged"

      assert out =~ "autonomous: conversations"
      assert out =~ "autonomous: proof    autonomous-target-"
      assert out =~ push_line(ctx)

      dir = state_dir(ctx)

      assert out =~
               "autonomous: next     cd #{ctx.repo} && gh pr create --head autonomous-init --base main " <>
                 "--title 'chore: add .autonomous.toml (scripts/autonomous init)' --body-file #{dir}/pr-body.md"

      refute out =~ "--force"
      assert File.dir?(ctx.worktree)
      assert commits_on_branch(ctx) == "1"

      assert %{"outcome" => "publish_failed", "reason" => "push_failed", "pushed" => false} =
               result(ctx)
    end

    test "the push line is omitted when the push already landed (pr_failed)" do
      ctx =
        failed_publish(%{
          record:
            published_record(%{status: "pr_failed", pushed: true, url: nil, failure: "pr failed"})
        })

      {out, code} = run(ctx)
      assert code == 91, out
      refute out =~ push_line(ctx)
      assert out =~ "autonomous: next     cd #{ctx.repo} && gh pr create --head autonomous-init"
      assert %{"pushed" => true, "reason" => "pr_failed"} = result(ctx)
    end

    test "a publish container interrupted (130) is 91 interrupted" do
      ctx = failed_publish(%{exit: 130, record: nil})
      {out, code} = run(ctx)
      assert code == 91, out
      assert %{"outcome" => "publish_failed", "reason" => "interrupted"} = result(ctx)
      assert File.dir?(ctx.worktree)
      assert out =~ push_line(ctx)
    end

    test "any other container exit is 91 publish_container" do
      ctx = failed_publish(%{exit: 7, record: nil})
      {out, code} = run(ctx)
      assert code == 91, out
      assert %{"outcome" => "publish_failed", "reason" => "publish_container"} = result(ctx)
      assert File.dir?(ctx.worktree)
      assert commits_on_branch(ctx) == "1"
    end

    test "the publish container is run once: no retry" do
      ctx = failed_publish()
      {_out, 91} = run(ctx)
      assert publish_runs(ctx) == 1
      assert session_runs(ctx) == 1
    end
  end

  describe "pre-session publish refusals (062, US2 and US4)" do
    test "90, 92 and 93: no second attempt, no publish run, no check, no state dir" do
      for code <- [90, 92, 93] do
        ctx = setup_env(init: %{prepare: false, attempts: %{"1" => %{exit: code}}})
        {out, exit} = run(ctx)
        assert exit == code, out
        assert session_runs(ctx) == 1
        assert publish_runs(ctx) == 0
        refute out =~ "check 1"
        assert Path.wildcard(Path.join([ctx.state_root, "init", @segment, "2*"])) == []
        assert no_state?(ctx)
      end
    end
  end

  describe "checks gate the commit (US3)" do
    test "a stray path stops at check 1 and nothing after it runs" do
      ctx =
        setup_env(init: both(%{".autonomous.toml" => "version = 1\n", "extra.txt" => "x\n"}))

      {out, code} = run(ctx)
      assert code == 89, out

      expected = "?? extra.txt\nonly .autonomous.toml may change; every other change is stray\n"
      assert out =~ expected
      assert read_state(ctx, "attempt-1.check1.txt") == expected
      refute out =~ "check 2"
      refute built?(ctx)
      assert commits_on_branch(ctx) == "0"
      assert result(ctx)["failed_check"] == 1
    end

    test "an invalid file shows the validator's text with its closing line; no build" do
      ctx = setup_env(init: both(%{".autonomous.toml" => "version = 1\nbogus = 1\n"}))

      {out, code} = run(ctx)
      assert code == 89, out

      text = read_state(ctx, "attempt-1.check2.txt")
      assert text =~ "bogus: unknown key"
      assert text =~ "autonomous: nothing was started; fix .autonomous.toml and retry"
      assert out =~ text
      refute out =~ "check 3"
      refute built?(ctx)
      assert commits_on_branch(ctx) == "0"
    end

    test "a manager file missing from the worktree fails check 2 without a build" do
      toml = """
      version = 1
      [[image.manager]]
      name = "mise"
      install = ["i"]
      run = ["r"]
      files = ["mise.toml"]
      """

      ctx = setup_env(init: both(%{".autonomous.toml" => toml}))
      {out, code} = run(ctx)
      assert code == 89, out

      assert read_state(ctx, "attempt-1.check2.txt") =~
               "mise.toml is not a regular file in the checkout"

      refute built?(ctx)
      assert commits_on_branch(ctx) == "0"
    end

    test "no file written fails check 2 with the validator's own text" do
      ctx = setup_env(init: both(%{}))
      {out, code} = run(ctx)
      assert code == 89, out

      text = read_state(ctx, "attempt-1.check2.txt")
      assert text =~ "autonomous: nothing was started; fix .autonomous.toml and retry"
      refute built?(ctx)
      assert commits_on_branch(ctx) == "0"
    end

    test "an unset registry token is check 3 with the 85 text" do
      toml =
        "version = 1\n[[registry]]\nname = \"acme\"\necosystem = \"npm\"\nurl = \"https://npm.acme.test/\"\n"

      ctx = setup_env(init: both(%{".autonomous.toml" => toml}))
      {out, code} = run(ctx, nil, [{"AUTONOMOUS_REGISTRY_TOKEN_ACME", ""}])
      assert code == 89, out

      text = read_state(ctx, "attempt-1.check3.txt")
      assert text =~ "AUTONOMOUS_REGISTRY_TOKEN_ACME is not set (registry acme)"
      refute built?(ctx)
      assert commits_on_branch(ctx) == "0"
      assert result(ctx)["failed_check"] == 3
    end

    test "a build failure is check 3 with the 84 text" do
      ctx =
        setup_env(
          init: both(%{".autonomous.toml" => "version = 1\n"}),
          build: {1, "#1 [internal] boom"}
        )

      {out, code} = run(ctx)
      assert code == 89, out

      text = read_state(ctx, "attempt-1.check3.txt")
      assert text =~ "image build failed at step:"
      assert text =~ "full build log:"
      assert commits_on_branch(ctx) == "0"
      assert result(ctx)["failed_check"] == 3
    end

    test "docker = true with a failing engine build is check 3" do
      toml = "version = 1\n[image.capabilities]\ndocker = true\n"

      ctx =
        setup_env(
          init: both(%{".autonomous.toml" => toml}),
          missing_images: ["autonomous-engine:local"],
          engine_build: {1, "boom"}
        )

      {out, code} = run(ctx)
      assert code == 89, out

      assert read_state(ctx, "attempt-1.check3.txt") =~ "image build failed at step: engine image"
      assert commits_on_branch(ctx) == "0"
    end
  end

  describe "one retry (US4)" do
    test "an invalid first file, a valid second one: feedback, attempt 2, one commit" do
      ctx =
        setup_env(
          init: %{
            attempts: %{
              "1" => %{files: %{".autonomous.toml" => "version = 1\nbogus = 1\n"}},
              "2" => %{files: %{".autonomous.toml" => "version = 1\n"}}
            }
          }
        )

      {out, code} = run(ctx)
      assert code == 0, out

      check = read_state(ctx, "attempt-1.check2.txt")
      assert check =~ "bogus: unknown key"

      assert read_state(ctx, "attempt-1.feedback.txt") ==
               "check 2 (file validates) failed:\n" <> check

      assert session_attempts(ctx) == ["1", "2"]
      # the host snapshot for attempt 2 existed before its container started
      assert read_state(ctx, "saw-snapshot-2") == "True"

      assert TargetFileCase.git!(ctx.repo, [
               "show",
               "--name-status",
               "--format=",
               "autonomous-init"
             ]) ==
               "A\t.autonomous.toml\n"

      assert commits_on_branch(ctx) == "1"
      assert result(ctx)["attempts"] == 2
      assert result(ctx)["outcome"] == "published"
      assert out =~ "autonomous: attempt 2  session ok"
      assert out =~ "autonomous: check 3  target image builds  ok"
    end

    test "two failures at different checks end with 89, no third run" do
      ctx =
        setup_env(
          init: %{
            attempts: %{
              "1" => %{files: %{".autonomous.toml" => "version = 1\nbogus = 1\n"}},
              "2" => %{files: %{".autonomous.toml" => "version = 1\n", "extra.txt" => "x\n"}}
            }
          }
        )

      {out, code} = run(ctx)
      assert code == 89, out

      assert session_attempts(ctx) == ["1", "2"]
      assert session_runs(ctx) == 2

      # the second failure's text is shown, the block of the contract closes the run
      assert out =~ "?? extra.txt"

      assert out =~
               "autonomous: init did not produce a proven file: check 1 (only .autonomous.toml changed) failed twice"

      assert out =~
               "autonomous: worktree kept for inspection: #{ctx.worktree} (branch autonomous-init, nothing committed)"

      assert out =~ "autonomous: conversations\n"
      assert out =~ "autonomous:   /conv/init/#{Path.basename(state_dir(ctx))}/c1.jsonl"
      assert out =~ "autonomous:   /conv/init/#{Path.basename(state_dir(ctx))}/c2.jsonl"

      assert out =~
               "autonomous: next     read the conversations; remove the leftover with: git -C #{ctx.repo} worktree remove #{ctx.worktree} && git -C #{ctx.repo} branch -D autonomous-init"

      assert File.dir?(ctx.worktree)
      assert commits_on_branch(ctx) == "0"
      refute built?(ctx)

      assert %{
               "outcome" => "failed",
               "reason" => "check_failed",
               "failed_check" => 1,
               "attempts" => 2
             } =
               result(ctx)
    end

    test "a failed attempt 1 session is 89 with no checks and no retry" do
      ctx =
        setup_env(
          init: %{
            attempts: %{"1" => %{exit: 89, session: "failed", files: %{}}}
          }
        )

      {out, code} = run(ctx)
      assert code == 89, out

      assert out =~ "autonomous: attempt 1  session failed: session failed"
      assert out =~ "autonomous: init did not produce a proven file: attempt 1 session failed"
      refute out =~ "check 1"
      assert session_runs(ctx) == 1
      assert result(ctx)["reason"] == "session_failed"
      assert commits_on_branch(ctx) == "0"
    end

    test "a failed attempt 2 session is 89 without spending a third run" do
      ctx =
        setup_env(
          init: %{
            attempts: %{
              "1" => %{files: %{".autonomous.toml" => "version = 1\nbogus = 1\n"}},
              "2" => %{exit: 89, session: "failed", files: %{}}
            }
          }
        )

      {out, code} = run(ctx)
      assert code == 89, out

      assert out =~ "autonomous: init did not produce a proven file: attempt 2 session failed"
      assert session_runs(ctx) == 2
      assert result(ctx)["reason"] == "session_failed"
      assert commits_on_branch(ctx) == "0"
    end

    test "an interrupted container (130) is 89 interrupted: no check, no commit" do
      ctx = setup_env(init: %{attempts: %{"1" => %{exit: 130}}})
      {out, code} = run(ctx)
      assert code == 89, out

      assert out =~ "autonomous: init did not produce a proven file: interrupted"
      refute out =~ "check 1"
      assert File.dir?(ctx.worktree)
      assert commits_on_branch(ctx) == "0"
      assert %{"reason" => "interrupted", "outcome" => "failed"} = result(ctx)
    end

    test "SIGINT to the wrapper during an attempt stops it with 89 interrupted" do
      ctx = setup_env(init: %{attempts: %{"1" => %{sleep: 4, files: %{}}}})

      env =
        for {k, v} <- [
              {"PATH", ctx.idbin <> ":" <> ctx.docker.bin <> ":" <> System.get_env("PATH")},
              {"HOME", ctx.home},
              {"XDG_CONFIG_HOME", Path.join(ctx.base, "xdg")},
              {"SSH_AUTH_SOCK", ""},
              {"GH_CONFIG_DIR", ""}
            ],
            do: {String.to_charlist(k), String.to_charlist(v)}

      port =
        Port.open({:spawn_executable, System.find_executable("sh")}, [
          :binary,
          :exit_status,
          :stderr_to_stdout,
          args: [@wrapper, "init", "--target", ctx.repo, "--no-ssh-agent"],
          env: env
        ])

      {:os_pid, pid} = Port.info(port, :os_pid)

      wait_for = fn ->
        Enum.reduce_while(1..100, false, fn _, _ ->
          if Path.wildcard(Path.join([ctx.state_root, "init", @segment, "2*", "started-1"])) != [] do
            {:halt, true}
          else
            Process.sleep(100)
            {:cont, false}
          end
        end)
      end

      assert wait_for.()
      System.cmd("kill", ["-INT", Integer.to_string(pid)])

      {output, status} = collect(port, "")
      assert status == 89, output
      assert output =~ "autonomous: init did not produce a proven file: interrupted"
      refute output =~ "check 1"
      assert commits_on_branch(ctx) == "0"
      assert %{"reason" => "interrupted"} = result(ctx)
    end
  end

  defp collect(port, acc) do
    receive do
      {^port, {:data, data}} -> collect(port, acc <> data)
      {^port, {:exit_status, status}} -> {acc, status}
    after
      30_000 -> flunk("wrapper did not exit; output so far: #{acc}")
    end
  end

  defp target_tags(ctx) do
    ctx.docker
    |> StubDocker.argvs()
    |> Enum.flat_map(fn argv ->
      case Regex.run(~r/ -t (autonomous-target-\S+)/, argv) do
        [_, tag] -> [tag]
        _ -> []
      end
    end)
  end

  describe "conversations are listed for every attempt (US6, FR-017)" do
    defp conversation_block(out) do
      out
      |> String.split("\n")
      |> Enum.drop_while(&(&1 != "autonomous: conversations"))
      |> Enum.drop(1)
      |> Enum.take_while(&String.starts_with?(&1, "autonomous:   "))
      |> Enum.map(&String.replace_prefix(&1, "autonomous:   ", ""))
    end

    test "on success after a retry the block lists attempt 1 then attempt 2, as result.json does" do
      ctx =
        setup_env(
          init: %{
            attempts: %{
              "1" => %{
                files: %{".autonomous.toml" => "version = 1\nbogus = 1\n"},
                conversations: ["/conv/a1-first.jsonl", "/conv/a1-restart.jsonl"]
              },
              "2" => %{
                files: %{".autonomous.toml" => "version = 1\n"},
                conversations: ["/conv/a2.jsonl"]
              }
            }
          }
        )

      {out, code} = run(ctx)
      assert code == 0, out

      expected = ["/conv/a1-first.jsonl", "/conv/a1-restart.jsonl", "/conv/a2.jsonl"]
      assert conversation_block(out) == expected
      assert %{"conversations" => ^expected, "outcome" => "published"} = result(ctx)
    end

    test "on 89 after two failed checks the block and result.json list both attempts" do
      ctx =
        setup_env(
          init: %{
            attempts: %{
              "1" => %{
                files: %{".autonomous.toml" => "version = 1\nbogus = 1\n"},
                conversations: ["/conv/a1.jsonl"]
              },
              "2" => %{
                files: %{".autonomous.toml" => "version = 1\nstill_bogus = 1\n"},
                conversations: ["/conv/a2-first.jsonl", "/conv/a2-restart.jsonl"]
              }
            }
          }
        )

      {out, code} = run(ctx)
      assert code == 89, out

      expected = ["/conv/a1.jsonl", "/conv/a2-first.jsonl", "/conv/a2-restart.jsonl"]
      assert conversation_block(out) == expected
      assert %{"conversations" => ^expected, "outcome" => "failed"} = result(ctx)
    end

    test "on 89 from a failed session the block lists that session's conversation" do
      ctx =
        setup_env(
          init: %{
            attempts: %{
              "1" => %{
                exit: 89,
                session: "failed",
                files: %{},
                conversations: ["/conv/dead.jsonl"]
              }
            }
          }
        )

      {out, code} = run(ctx)
      assert code == 89, out
      assert conversation_block(out) == ["/conv/dead.jsonl"]
      assert %{"conversations" => ["/conv/dead.jsonl"]} = result(ctx)
    end

    test "result.json carries the summed cost of every attempt" do
      ctx =
        setup_env(
          init: %{
            attempts: %{
              "1" => %{
                files: %{".autonomous.toml" => "version = 1\nbogus = 1\n"},
                cost: 0.25,
                cost_source: "actual"
              },
              "2" => %{
                files: %{".autonomous.toml" => "version = 1\n"},
                cost: 0.5,
                cost_source: "actual"
              }
            }
          }
        )

      {out, code} = run(ctx)
      assert code == 0, out
      assert %{"cost_usd" => 0.75, "cost_source" => "actual"} = result(ctx)
      assert out =~ "autonomous: cost     $0.75 (reported)"
    end
  end
end
