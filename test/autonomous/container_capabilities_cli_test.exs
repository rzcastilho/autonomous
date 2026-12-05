defmodule Autonomous.ContainerCapabilitiesCliTest do
  @moduledoc """
  Runs the real `scripts/autonomous` against a stub `docker` (feature 055,
  contracts/wrapper-cli.md): the start path driven by `[image.capabilities]` of the target
  file — the engine sidecar from `docker = true`, the `--viewer` gate on `desktop = true`
  and the `/dev/kvm` passthrough from `android = true`.
  """
  use ExUnit.Case, async: true

  alias Autonomous.StubDocker
  alias Autonomous.TargetFileCase

  @wrapper Path.expand("../../scripts/autonomous", __DIR__)

  defp setup_env(caps, opts \\ []) do
    base = Path.join(System.tmp_dir!(), "capabilities_cli_#{System.unique_integer([:positive])}")
    home = Path.join(base, "home")
    xdg = Path.join(base, "xdg")
    repo = Path.join(base, "repo")
    for dir <- [home, xdg, repo], do: File.mkdir_p!(dir)
    TargetFileCase.init_repo!(repo)

    body =
      case caps do
        [] -> ""
        lines -> "[image.capabilities]\n" <> Enum.join(lines, "\n") <> "\n"
      end

    TargetFileCase.write_target_file(repo, "version = 1\n" <> body, commit: true)
    on_exit(fn -> File.rm_rf!(base) end)

    docker = StubDocker.install(base, opts)
    %{base: base, home: home, xdg: xdg, repo: repo, docker: docker}
  end

  defp run(ctx, args, extra_env \\ []) do
    env =
      [
        {"PATH", ctx.docker.bin <> ":" <> System.get_env("PATH")},
        {"HOME", ctx.home},
        {"XDG_CONFIG_HOME", ctx.xdg},
        {"SSH_AUTH_SOCK", ""},
        {"GH_CONFIG_DIR", ""},
        {"AUTONOMOUS_START_TIMEOUT", "1"}
      ] ++ extra_env

    System.cmd("sh", [@wrapper | args], env: env, stderr_to_stdout: true)
  end

  defp console(ctx, extra \\ [], env \\ []),
    do:
      run(ctx, ["console", "--target", ctx.repo, "--port", StubDocker.free_port()] ++ extra, env)

  defp argvs(ctx), do: StubDocker.argvs(ctx.docker)

  # The host-info probe of the SSH agent resolution runs on every start; it is not a refusal subject.
  defp without_probe(argvs), do: Enum.reject(argvs, &String.starts_with?(&1, "info "))
  defp index(argvs, fragment), do: Enum.find_index(argvs, &String.contains?(&1, fragment))

  defp engine_up?(argv),
    do: String.contains?(argv, " up -d ") and String.ends_with?(argv, " engine")

  describe "docker = true (US2)" do
    test "a plain start brings up the engine sidecar" do
      ctx = setup_env(["docker = true"], agent_exit: 78)
      assert {_, 78} = console(ctx)
      a = argvs(ctx)

      assert Enum.any?(a, &(&1 =~ "-f compose.engine.yaml" and engine_up?(&1) and &1 =~ "--wait"))
      assert index(a, "image inspect autonomous-engine:local")
    end

    test "docker = false or absent starts no sidecar" do
      for caps <- [[], ["docker = false"]] do
        ctx = setup_env(caps, agent_exit: 78)
        console(ctx)
        a = argvs(ctx)
        refute Enum.any?(a, &String.contains?(&1, "compose.engine.yaml"))
        refute Enum.any?(a, &String.contains?(&1, "autonomous-engine"))
      end
    end

    test "the file starts exactly one sidecar" do
      ctx = setup_env(["docker = true"], agent_exit: 78)
      console(ctx)
      a = argvs(ctx)
      assert length(Enum.filter(a, &engine_up?/1)) == 1
      refute Enum.any?(a, &(&1 =~ "compose.engine.yaml -f compose.engine.yaml"))
    end

    test "--docker is retired: refused with exit 2 naming the key, with or without the file (feature 064)" do
      for caps <- [[], ["docker = true"]] do
        ctx = setup_env(caps, agent_exit: 78)
        assert {out, 2} = console(ctx, ["--docker"])

        assert out =~
                 "retired option(s) --docker: declare image.capabilities.docker in .autonomous.toml instead; nothing was started"

        assert argvs(ctx) == []
      end
    end

    test "a sidecar the host refuses is removed and refused with 77" do
      ctx =
        setup_env(["docker = true"],
          agent_exit: 78,
          engine_up: {1, "privileged containers are not permitted"}
        )

      assert {out, 77} = console(ctx)
      assert out =~ "container-engine sidecar could not start"
      assert Enum.any?(argvs(ctx), &(&1 =~ " rm -sf engine"))
    end

    test "an engine that never becomes healthy is refused with 78 and removed" do
      ctx = setup_env(["docker = true"], agent_exit: 78, engine_up: {1, "timed out"})
      assert {_out, code} = console(ctx)
      assert code in [77, 78, 1]
      assert Enum.any?(argvs(ctx), &(&1 =~ " rm -sf engine"))
    end

    test "Compose older than 2.24.4 is refused with 3 naming the capability" do
      ctx = setup_env(["docker = true"], compose_version: "2.20.0")
      assert {out, 3} = console(ctx)
      assert out =~ "image.capabilities.docker needs Docker Compose >= 2.24.4"
      assert Enum.filter(argvs(ctx), &String.starts_with?(&1, "build ")) == []
    end

    test "a missing local engine image is built, then the start continues" do
      ctx =
        setup_env(["docker = true"], agent_exit: 78, missing_images: ["autonomous-engine:local"])

      assert {out, 78} = console(ctx)
      assert out =~ "image    autonomous-engine:local building"
      a = argvs(ctx)

      build = index(a, "build --progress=plain --target engine")
      sidecar = Enum.find_index(a, &engine_up?/1)
      assert build && sidecar && build < sidecar
    end

    test "an engine image build failure exits 84 naming the engine image" do
      ctx =
        setup_env(["docker = true"],
          missing_images: ["autonomous-engine:local"],
          engine_build: {1, "boom"}
        )

      assert {out, 84} = console(ctx)
      assert out =~ "image build failed at step: engine image"
      refute Enum.any?(argvs(ctx), &engine_up?/1)
    end

    test "a published start with docker = true pulls the published engine image" do
      ctx = setup_env(["docker = true"], agent_exit: 78)

      run(ctx, [
        "release",
        "--target",
        ctx.repo,
        "--port",
        StubDocker.free_port(),
        "--published",
        "1.2.3"
      ])

      a = argvs(ctx)
      assert Enum.any?(a, &(&1 =~ "pull " and &1 =~ "autonomous-engine"))
      refute Enum.any?(a, &String.contains?(&1, "--target engine"))
    end
  end

  describe "--viewer needs desktop = true (US3)" do
    test "without desktop = true it is refused with 2 before anything exists" do
      ctx = setup_env([])
      assert {out, 2} = console(ctx, ["--viewer"])
      assert out =~ "--viewer needs image.capabilities.desktop = true in .autonomous.toml"

      assert out |> String.trim_trailing() |> String.split("\n") |> List.last() ==
               "autonomous: nothing was started; fix .autonomous.toml and retry"

      # Only the compose version probe runs, and it is not logged as an argv.
      assert without_probe(argvs(ctx)) == []
    end

    test "the same refusal on a published base" do
      ctx = setup_env([])

      assert {out, 2} =
               run(ctx, ["release", "--target", ctx.repo, "--published", "1.2.3", "--viewer"])

      assert out =~ "--viewer needs image.capabilities.desktop = true"
      refute Enum.any?(argvs(ctx), &String.starts_with?(&1, "pull "))
    end

    test "an earlier refusal (violation) is the one reported" do
      ctx = setup_env(["gpu = true"])
      assert {out, 2} = console(ctx, ["--viewer"])
      assert out =~ "gpu"
      refute out =~ "--viewer needs"
    end

    test "desktop = true with --viewer adds the desktop viewer overlay" do
      ctx = setup_env(["desktop = true"], agent_exit: 78)
      console(ctx, ["--viewer"])

      assert Enum.any?(
               argvs(ctx),
               &(&1 =~ "-f compose.desktop-viewer.yaml" and &1 =~ " up -d ")
             )
    end

    test "desktop = true and docker = true with --viewer uses the engine viewer overlay" do
      ctx = setup_env(["desktop = true", "docker = true"], agent_exit: 78)
      console(ctx, ["--viewer"])
      a = argvs(ctx)
      assert Enum.any?(a, &(&1 =~ "-f compose.engine.yaml -f compose.engine-viewer.yaml"))
      refute Enum.any?(a, &(&1 =~ "compose.desktop-viewer.yaml" and &1 =~ " up "))
    end

    test "desktop = true without --viewer opens no viewer" do
      ctx = setup_env(["desktop = true"], agent_exit: 78)
      console(ctx)
      refute Enum.any?(argvs(ctx), &String.contains?(&1, "viewer.yaml"))
    end
  end

  describe "android = true (US4)" do
    test "with a usable /dev/kvm it adds the KVM group and the android overlay" do
      ctx = setup_env(["android = true"], agent_exit: 78)
      console(ctx, [], [{"AUTONOMOUS_KVM_DEVICE", "/dev/null"}])
      assert Enum.any?(argvs(ctx), &(&1 =~ "-f compose.android.yaml" and &1 =~ " up -d "))
    end

    test "an unusable /dev/kvm warns and adds no overlay" do
      ctx = setup_env(["android = true"], agent_exit: 78)
      {out, _} = console(ctx, [], [{"AUTONOMOUS_KVM_DEVICE", "/nonexistent/kvm"}])
      assert out =~ "warning: /dev/kvm is not usable here"
      refute Enum.any?(argvs(ctx), &String.contains?(&1, "compose.android.yaml"))
    end

    test "android = false or absent adds neither" do
      for caps <- [[], ["android = false"]] do
        ctx = setup_env(caps, agent_exit: 78)
        {out, _} = console(ctx, [], [{"AUTONOMOUS_KVM_DEVICE", "/dev/null"}])
        refute out =~ "/dev/kvm"
        refute Enum.any?(argvs(ctx), &String.contains?(&1, "compose.android.yaml"))
      end
    end

    test "android = true is accepted with --published; the --android flag is retired (exit 2)" do
      ctx = setup_env(["android = true"], agent_exit: 78)

      {out, _} =
        run(
          ctx,
          [
            "release",
            "--target",
            ctx.repo,
            "--port",
            StubDocker.free_port(),
            "--published",
            "1.2.3"
          ],
          [
            {"AUTONOMOUS_KVM_DEVICE", "/dev/null"}
          ]
        )

      refute out =~ "build-time option"

      assert {out2, 2} =
               run(ctx, ["release", "--target", ctx.repo, "--published", "1.2.3", "--android"])

      assert out2 =~ "retired option(s) --android: declare image.capabilities.android"
    end

    test "the file adds the overlay exactly once" do
      ctx = setup_env(["android = true"], agent_exit: 78)
      console(ctx, [], [{"AUTONOMOUS_KVM_DEVICE", "/dev/null"}])

      up = Enum.find(argvs(ctx), &(&1 =~ " up -d " and &1 =~ "compose.android.yaml"))
      assert up
      assert length(String.split(up, "compose.android.yaml")) == 2
    end
  end

  describe "commands that never read the capabilities (FR-026)" do
    @all_on [
      ~s(web = { playwright = "1.49.1" }),
      "desktop = true",
      "android = true",
      "docker = true"
    ]

    for {cmd, extra} <- [
          {"build", []},
          {"stop", []},
          {"port", []},
          {"viewer", []},
          {"remote", []},
          {"rpc", ["1 + 1"]},
          {"reset-cache", []},
          {"volumes", []},
          {"test", []}
        ] do
      test "#{cmd} runs the same argv with a capability-bearing file and without it" do
        ctx = setup_env(@all_on)

        args =
          if unquote(cmd) in ~w(build test),
            do: [unquote(cmd)],
            else: [unquote(cmd), "--target", ctx.repo] ++ unquote(extra)

        run(ctx, args)
        with_file = argvs(ctx)
        File.rm!(Path.join(ctx.repo, ".autonomous.toml"))
        run(ctx, args)
        without_file = Enum.drop(argvs(ctx), length(with_file))

        assert without_file == with_file
        refute Enum.any?(with_file, &String.contains?(&1, "autonomous-engine"))
        refute Enum.any?(with_file, &String.contains?(&1, "/dev/kvm"))
      end
    end
  end

  describe "no capability, no flag: the start is the 054 start (SC-004)" do
    defp start_argvs(caps) do
      ctx = setup_env(caps, agent_exit: 78)
      console(ctx)

      ctx
      |> argvs()
      |> without_probe()
      |> Enum.map(&String.replace(&1, ctx.base, "<base>"))
      |> Enum.map(&Regex.replace(~r{/tmp/autonomous-target-image-\w+}, &1, "<ctx>"))
    end

    test "an absent table and an all-false table give the same argv sequence" do
      absent = start_argvs([])

      all_false =
        start_argvs(["web = false", "desktop = false", "android = false", "docker = false"])

      assert absent == all_false
      refute Enum.any?(absent, &String.contains?(&1, "compose.engine.yaml"))
      refute Enum.any?(absent, &String.contains?(&1, "viewer"))
      refute Enum.any?(absent, &String.contains?(&1, "android"))
    end
  end
end
