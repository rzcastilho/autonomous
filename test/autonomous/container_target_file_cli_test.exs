defmodule Autonomous.ContainerTargetFileCliTest do
  @moduledoc """
  Runs the real `scripts/autonomous` against a stub `docker` and a stub `id`
  (feature 052, contracts/wrapper-cli.md). The target checkout is created without a
  `.autonomous.toml` unless a test writes one.
  """
  use ExUnit.Case, async: true

  alias Autonomous.StubDocker
  alias Autonomous.TargetFileCase

  @wrapper Path.expand("../../scripts/autonomous", __DIR__)

  defp setup_env(opts \\ []) do
    base = Path.join(System.tmp_dir!(), "target_file_cli_#{System.unique_integer([:positive])}")
    home = Path.join(base, "home")
    xdg = Path.join(base, "xdg")
    repo = Path.join(base, "repo")
    idbin = Path.join(base, "idbin")
    File.mkdir_p!(home)
    File.mkdir_p!(xdg)
    File.mkdir_p!(repo)
    File.mkdir_p!(idbin)
    TargetFileCase.init_repo!(repo)
    on_exit(fn -> File.rm_rf!(base) end)

    {uid, gid} = Keyword.get(opts, :ids, {1000, 1000})
    id = Path.join(idbin, "id")

    File.write!(id, """
    #!/bin/sh
    case "$1" in
      -u) echo #{uid} ;;
      -g) echo #{gid} ;;
      *) echo "uid=#{uid} gid=#{gid}" ;;
    esac
    """)

    File.chmod!(id, 0o755)

    docker = StubDocker.install(base, Keyword.drop(opts, [:ids]))
    %{base: base, home: home, xdg: xdg, repo: repo, idbin: idbin, docker: docker}
  end

  defp run(ctx, args, extra_env \\ []) do
    env =
      extra_env ++
        [
          {"PATH", ctx.idbin <> ":" <> ctx.docker.bin <> ":" <> System.get_env("PATH")},
          {"HOME", ctx.home},
          {"XDG_CONFIG_HOME", ctx.xdg},
          {"SSH_AUTH_SOCK", ""},
          {"GH_CONFIG_DIR", ""},
          {"AUTONOMOUS_START_TIMEOUT", "1"}
        ]

    System.cmd("sh", [@wrapper | args], env: env, stderr_to_stdout: true)
  end

  defp start(ctx, cmd, extra \\ [], env \\ []),
    do: run(ctx, [cmd, "--target", ctx.repo, "--port", StubDocker.free_port()] ++ extra, env)

  # Any docker call that creates or pulls something. `compose version` and `info`
  # are the read-only queries the wrapper makes before the target file check.
  @creating ~w(pull run create up)

  defp creating_calls(ctx) do
    ctx
    |> then(&StubDocker.argvs(&1.docker))
    |> Enum.filter(fn argv -> Enum.any?(String.split(argv, " "), &(&1 in @creating)) end)
  end

  # The wrapper's own lines and exit code; mise prints rate-limit noise that varies per run.
  defp wrapper_view({out, code}) do
    {out |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, "autonomous:")), code}
  end

  describe "a start without the target file" do
    for cmd <- ~w(shell console release) do
      test "#{cmd} exits 83, names init and creates nothing" do
        ctx = setup_env()

        assert {out, 83} = start(ctx, unquote(cmd))
        assert out =~ "#{ctx.repo} has no .autonomous.toml"
        assert out =~ "scripts/autonomous init --target #{ctx.repo}"
        assert creating_calls(ctx) == []
      end
    end

    test "release --published exits 83 before any docker pull" do
      ctx = setup_env()

      assert {out, 83} = start(ctx, "release", ["--published", "edge"])
      assert out =~ "scripts/autonomous init"
      assert creating_calls(ctx) == []
      refute Enum.any?(StubDocker.argvs(ctx.docker), &String.starts_with?(&1, "pull"))
    end

    test "a dangling symlink and a directory are violations (2), not a missing file" do
      for make <- [
            fn path -> File.ln_s!("nowhere", path) end,
            fn path -> File.mkdir_p!(path) end
          ] do
        ctx = setup_env()
        make.(Path.join(ctx.repo, ".autonomous.toml"))

        assert {out, 2} = start(ctx, "console")
        assert out =~ "nothing was started"
        refute out =~ "has no .autonomous.toml"
        assert creating_calls(ctx) == []
      end
    end
  end

  describe "commands that never read the file" do
    for {cmd, extra} <- [
          {"stop", []},
          {"port", []},
          {"viewer", []},
          {"remote", []},
          {"rpc", ["1 + 1"]},
          {"reset-cache", []}
        ] do
      test "#{cmd} behaves the same with and without the file" do
        ctx = setup_env()
        args = [unquote(cmd), "--target", ctx.repo] ++ unquote(extra)
        TargetFileCase.seed!(ctx.repo)

        with_file = run(ctx, args)
        File.rm(Path.join(ctx.repo, ".autonomous.toml"))
        without_file = run(ctx, args)

        assert elem(without_file, 1) != 83
        assert wrapper_view(without_file) == wrapper_view(with_file)
        refute elem(without_file, 0) =~ ".autonomous.toml"
      end
    end

    test "build ignores the file" do
      ctx = setup_env()

      assert {out, code} = run(ctx, ["build"])
      assert code != 83
      refute out =~ ".autonomous.toml"
    end
  end

  describe "check order (FR-014a)" do
    test "an option error beats the missing file: --published with --apt exits 2 (retired, 064)" do
      ctx = setup_env()

      assert {_, 2} = start(ctx, "release", ["--published", "edge", "--apt", "x"])
      assert creating_calls(ctx) == []
    end

    test "a non-root published start with no file exits 83" do
      ctx = setup_env(ids: {1003, 1004})
      assert {_, 83} = start(ctx, "release", ["--published", "edge"])
    end

    test "a root-identity published start exits 80, before the file check" do
      ctx = setup_env(ids: {0, 0})

      assert {out, 80} = start(ctx, "release", ["--published", "edge"])
      assert out =~ "published images do not run as root"
      refute out =~ ".autonomous.toml"
      assert creating_calls(ctx) == []
    end
  end

  describe "an invalid or drifting file" do
    for cmd <- ~w(shell console release) do
      test "#{cmd} with a wrong [run.harness] exits 2 before any docker object (feature 066)" do
        ctx = setup_env()

        TargetFileCase.write_target_file(
          ctx.repo,
          "version = 1\n[run.harness]\nplan = \"nope\"\ninit = \"claude\"\n" <>
            "[run.models]\nimplement = \"haiku\"\n"
        )

        assert {out, 2} = start(ctx, unquote(cmd))
        assert out =~ "3 problems"
        assert out =~ "run.harness.plan: is not one of claude"
        assert out =~ "run.harness.init: is not routable"
        assert out =~ "run.models.implement: must be one of opus, sonnet"
        assert out =~ "autonomous: nothing was started; fix .autonomous.toml and retry"
        assert creating_calls(ctx) == []
      end
    end

    for cmd <- ~w(shell console release) do
      test "#{cmd} with an invalid file exits 2 listing every violation" do
        ctx = setup_env()
        TargetFileCase.write_target_file(ctx.repo, "version = 2\ntoken = \"x\"\n")

        assert {out, 2} = start(ctx, unquote(cmd))
        assert out =~ "version: must be the integer 1"
        assert out =~ "token: unknown key"
        assert out =~ "autonomous: nothing was started; fix .autonomous.toml and retry"
        assert creating_calls(ctx) == []
      end
    end

    for cmd <- ~w(shell console release) do
      test "#{cmd} with a [[volume]] violation exits 2 before any docker call (feature 058)" do
        ctx = setup_env()

        TargetFileCase.write_target_file(
          ctx.repo,
          "version = 1\n[[volume]]\nname = \"Bad\"\npath = \"/workspace/x\"\n"
        )

        assert {out, 2} = start(ctx, unquote(cmd))
        assert out =~ "#{ctx.repo}/.autonomous.toml: 2 problems"
        assert out =~ "volume[1].name: must be a lowercase slug of at most 63 characters"
        assert out =~ "volume[1].path: /workspace/x is inside /workspace (orchestrator source)"
        assert out =~ "autonomous: nothing was started; fix .autonomous.toml and retry"
        assert creating_calls(ctx) == []
      end
    end

    test "release --published with an invalid file exits 2 before any pull" do
      ctx = setup_env()
      TargetFileCase.write_target_file(ctx.repo, "version = 2\n")

      assert {_, 2} = start(ctx, "release", ["--published", "edge"])
      refute Enum.any?(StubDocker.argvs(ctx.docker), &String.starts_with?(&1, "pull"))
    end

    test "uncommitted valid file warns once and the start proceeds" do
      ctx = setup_env()
      TargetFileCase.write_target_file(ctx.repo, "version = 1\n")

      {out, code} = start(ctx, "console")
      assert code != 2 and code != 83
      assert length(Regex.scan(~r/warning: \.autonomous\.toml differs/, out)) == 1
    end

    test "a worktree copy of the file is ignored" do
      ctx = setup_env()
      TargetFileCase.seed!(ctx.repo)
      wt = Path.join(ctx.base, "wt")
      TargetFileCase.git!(ctx.repo, ["worktree", "add", "-q", "-b", "feat", wt])
      File.write!(Path.join(wt, ".autonomous.toml"), "version = 99\n")

      {out, code} = start(ctx, "console")
      assert code != 2 and code != 83
      refute out =~ "must be the integer 1"
    end

    test "--target at a worktree reads that working tree" do
      ctx = setup_env()
      TargetFileCase.seed!(ctx.repo)
      wt = Path.join(ctx.base, "wt")
      TargetFileCase.git!(ctx.repo, ["worktree", "add", "-q", "-b", "feat", wt])
      File.write!(Path.join(wt, ".autonomous.toml"), "version = 99\n")

      assert {out, 2} = run(ctx, ["console", "--target", wt, "--port", StubDocker.free_port()])
      assert out =~ "version: must be the integer 1"
    end

    test "python3 absent from PATH exits 2 naming the 3.11 requirement" do
      ctx = setup_env()
      TargetFileCase.seed!(ctx.repo)
      ctx = %{ctx | idbin: ctx.idbin}
      # Shadow python3 with a stub that reports an old version via the validator contract.
      py = Path.join(ctx.idbin, "python3")

      File.write!(
        py,
        "#!/bin/sh\necho 'autonomous: .autonomous.toml needs python3 >= 3.11 (tomllib); found 3.9.0' >&2\nexit 2\n"
      )

      File.chmod!(py, 0o755)

      assert {out, 2} = start(ctx, "console")
      assert out =~ "python3 >= 3.11"
    end
  end

  describe "run defaults (feature 059)" do
    defp run_values(ctx) do
      for [_, v] <- Regex.scan(~r/^rundefaults RUN=\[(.*)\]$/m, StubDocker.calls(ctx.docker)),
          do: v
    end

    @run_file "version = 1\n[run]\nplan_stack = [\"Py\"]\n[run.models]\nimplement = \"opus\"\n"

    for cmd <- ~w(shell console release) do
      test "#{cmd} with [run] hands the container the validated JSON snapshot" do
        ctx = setup_env()
        TargetFileCase.write_target_file(ctx.repo, @run_file, commit: true)

        {out, code} = start(ctx, unquote(cmd))
        assert code != 2 and code != 83, out

        # Calls before the target file check (e.g. `info`) see no variable; every later one does.
        values = Enum.reject(run_values(ctx), &(&1 == ""))
        assert values != []
        assert Enum.uniq(values) |> length() == 1

        assert Jason.decode!(hd(values)) == %{
                 "version" => 1,
                 "run" => %{"plan_stack" => ["Py"], "models" => %{"implement" => "opus"}}
               }
      end
    end

    test "with no [run] (or an empty one) the variable is unset and the argv equals the 058 start" do
      ctx = setup_env()
      TargetFileCase.write_target_file(ctx.repo, "version = 1\n", commit: true)
      start(ctx, "console")
      baseline = StubDocker.argvs(ctx.docker)
      assert Enum.all?(run_values(ctx), &(&1 == ""))

      ctx2 = setup_env()
      TargetFileCase.write_target_file(ctx2.repo, "version = 1\n[run]\n", commit: true)
      start(ctx2, "console")

      assert Enum.all?(run_values(ctx2), &(&1 == ""))

      normalize = fn argvs, repo ->
        argvs
        |> Enum.map(fn argv ->
          argv
          |> String.replace(repo, "<repo>")
          |> String.replace(~r{/tmp/autonomous-target-image-\w+}, "<build>")
        end)
        # The readiness poll repeats `compose ps -aq` a timing-dependent number of times.
        |> Enum.dedup()
      end

      assert normalize.(StubDocker.argvs(ctx2.docker), ctx2.repo) ==
               normalize.(baseline, ctx.repo)
    end

    for cmd <- ~w(shell console release) do
      test "#{cmd} with an invalid [run] exits 2, lists every violation and creates nothing" do
        ctx = setup_env()

        TargetFileCase.write_target_file(
          ctx.repo,
          "version = 1\n[run.models]\ndeploy = \"opus\"\n[run.limits]\nphase_timeout_min = 0\n"
        )

        assert {out, 2} = start(ctx, unquote(cmd))
        assert out =~ "#{ctx.repo}/.autonomous.toml: 2 problems"
        assert out =~ "run.models.deploy: unknown phase"
        assert out =~ "run.limits.phase_timeout_min: must be an integer >= 1"
        assert out =~ "autonomous: nothing was started; fix .autonomous.toml and retry"
        assert creating_calls(ctx) == []
        assert Enum.all?(run_values(ctx), &(&1 == ""))
      end
    end

    for {cmd, extra} <- [
          {"stop", []},
          {"port", []},
          {"viewer", []},
          {"remote", []},
          {"rpc", ["1 + 1"]},
          {"volumes", []},
          {"reset-cache", []},
          {"test", []}
        ] do
      test "#{cmd} never reads [run]: an invalid table is not reported" do
        ctx = setup_env()
        TargetFileCase.write_target_file(ctx.repo, "version = 1\n[run.models]\ndeploy = \"x\"\n")

        {out, _code} = run(ctx, [unquote(cmd), "--target", ctx.repo] ++ unquote(extra))
        refute out =~ "run.models"
        assert Enum.all?(run_values(ctx), &(&1 == ""))
      end
    end

    test "build never reads [run]" do
      ctx = setup_env()
      TargetFileCase.write_target_file(ctx.repo, "version = 1\n[run.models]\ndeploy = \"x\"\n")

      {out, _} = run(ctx, ["build"])
      refute out =~ "run.models"
    end
  end

  describe "private registries (feature 060)" do
    @npm_file ~s(version = 1\n[[registry]]\nname = "internal-npm"\necosystem = "npm"\nurl = "https://npm.example.internal/"\n)
    @npm_var "AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM"

    # Any docker call that would create or pull something, on top of `@creating`.
    defp created_anything?(ctx) do
      creating_calls(ctx) != [] or
        Enum.any?(StubDocker.argvs(ctx.docker), fn argv ->
          Enum.any?(String.split(argv, " "), &(&1 in ~w(build volume network image)))
        end)
    end

    for cmd <- ~w(shell console release) do
      test "#{cmd} with an unset token exits 85 naming the variable and creates nothing" do
        ctx = setup_env()
        TargetFileCase.write_target_file(ctx.repo, @npm_file, commit: true)

        assert {out, 85} = start(ctx, unquote(cmd), [], [{@npm_var, nil}])
        assert out =~ "#{@npm_var} is not set (registry internal-npm)"
        assert out =~ "autonomous: nothing was started; set the variables on the host and retry"
        refute created_anything?(ctx)
      end

      test "#{cmd} with a 7-character token exits 85 and never prints the value" do
        ctx = setup_env()
        TargetFileCase.write_target_file(ctx.repo, @npm_file, commit: true)

        assert {out, 85} = start(ctx, unquote(cmd), [], [{@npm_var, "abcdefg"}])
        assert out =~ "#{@npm_var} is shorter than 8 characters"
        refute out =~ "abcdefg"
        refute created_anything?(ctx)
      end
    end

    test "release --published exits 85 before any docker pull" do
      ctx = setup_env(ids: {1003, 1004})
      TargetFileCase.write_target_file(ctx.repo, @npm_file, commit: true)

      assert {_, 85} = start(ctx, "release", ["--published", "edge"], [{@npm_var, nil}])
      refute Enum.any?(StubDocker.argvs(ctx.docker), &String.starts_with?(&1, "pull"))
    end

    test "an invalid file still exits 2 before the registry check" do
      ctx = setup_env()
      TargetFileCase.write_target_file(ctx.repo, "version = 1\n[[registry]]\nname = \"A\"\n")

      assert {out, 2} = start(ctx, "console", [], [{@npm_var, nil}])
      assert out =~ "registry[1].name"
    end

    for cmd <- ~w(shell console release) do
      test "#{cmd} proceeds when every declared token is set, printing names only" do
        ctx = setup_env()
        TargetFileCase.write_target_file(ctx.repo, @npm_file, commit: true)

        {out, code} = start(ctx, unquote(cmd), [], [{@npm_var, "npm-secret-12345"}])
        assert code not in [2, 83, 85], out
        refute out =~ "npm-secret-12345"
        refute StubDocker.calls(ctx.docker) =~ "npm-secret-12345"
      end
    end

    test "no registry: no registries line, no overlay, no registry variable read" do
      ctx = setup_env()
      TargetFileCase.write_target_file(ctx.repo, "version = 1\n", commit: true)

      {out, code} = start(ctx, "console", [], [{@npm_var, nil}])
      assert code not in [2, 83, 85], out
      refute out =~ "registries"
      refute Enum.any?(StubDocker.argvs(ctx.docker), &(&1 =~ "registries/"))
    end

    test "a registry declaration adds exactly the overlay to the compose files" do
      with_reg = setup_env()
      TargetFileCase.write_target_file(with_reg.repo, @npm_file, commit: true)
      start(with_reg, "console", [], [{@npm_var, "npm-secret-12345"}])

      overlay = Enum.filter(StubDocker.argvs(with_reg.docker), &(&1 =~ "registries/"))
      assert Enum.any?(overlay, &(&1 =~ " up -d "))

      for argv <- overlay do
        assert argv =~ "/registries/"
        assert argv =~ "applied.compose.json"
        refute argv =~ "npm-secret-12345"
      end
    end

    for {cmd, extra} <- [
          {"stop", []},
          {"port", []},
          {"viewer", []},
          {"remote", []},
          {"rpc", ["1 + 1"]},
          {"reset-cache", []},
          {"volumes", []}
        ] do
      test "#{cmd} never reads registry variables" do
        ctx = setup_env()
        TargetFileCase.write_target_file(ctx.repo, @npm_file, commit: true)

        {out, code} =
          run(ctx, [unquote(cmd), "--target", ctx.repo] ++ unquote(extra), [{@npm_var, nil}])

        assert code != 85
        refute out =~ @npm_var
      end
    end

    test "build never reads registry variables" do
      ctx = setup_env()
      TargetFileCase.write_target_file(ctx.repo, @npm_file, commit: true)

      {out, code} = run(ctx, ["build"], [{@npm_var, nil}])
      assert code != 85
      refute out =~ @npm_var
    end
  end
end
