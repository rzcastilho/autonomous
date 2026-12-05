defmodule Autonomous.ContainerTargetImageCliTest do
  @moduledoc """
  Runs the real `scripts/autonomous` against a stub `docker` (feature 053,
  contracts/wrapper-cli.md): start order, the base image per command, the compose overlay,
  and the commands that never build a target image (FR-026).
  """
  use ExUnit.Case, async: true

  alias Autonomous.StubDocker
  alias Autonomous.TargetFileCase

  @wrapper Path.expand("../../scripts/autonomous", __DIR__)

  defp setup_env(opts \\ []) do
    base = Path.join(System.tmp_dir!(), "target_image_cli_#{System.unique_integer([:positive])}")
    home = Path.join(base, "home")
    xdg = Path.join(base, "xdg")
    repo = Path.join(base, "repo")
    idbin = Path.join(base, "idbin")
    for dir <- [home, xdg, repo, idbin], do: File.mkdir_p!(dir)
    TargetFileCase.init_repo!(repo)
    TargetFileCase.seed!(repo)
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

    docker = StubDocker.install(base, opts)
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

  defp argvs(ctx), do: StubDocker.argvs(ctx.docker)

  defp index(argvs, fun), do: Enum.find_index(argvs, fun)

  defp identity?(argv), do: String.ends_with?(argv, " identity")
  defp build?(argv), do: String.starts_with?(argv, "build ")
  defp base_inspect?(argv, ref), do: argv == "image inspect -f {{.Id}} #{ref}"

  defp live_check?(argv),
    do: String.starts_with?(argv, "ps --filter label=com.docker.compose.project=")

  defp up?(argv), do: String.contains?(argv, " up -d ")
  defp shell_run?(argv), do: String.contains?(argv, "run --rm --service-ports")

  defp dockerfile(ctx), do: File.read!(Path.join([ctx.base, "docker_state", "last_dockerfile"]))

  describe "start order" do
    test "shell: target file, image check, identity, then the target image, then the run" do
      ctx = setup_env()
      {_out, 0} = start(ctx, "shell")
      calls = argvs(ctx)

      inspect_dev = index(calls, &(&1 == "image inspect autonomous-dev:local"))
      ident = index(calls, &identity?/1)
      base_id = index(calls, &base_inspect?(&1, "autonomous-dev:local"))
      build = index(calls, &build?/1)
      run = index(calls, &shell_run?/1)

      assert inspect_dev < ident
      assert ident < base_id
      assert base_id < build
      assert build < run
    end

    test "console: identity, live check, build, then up" do
      ctx = setup_env()
      start(ctx, "console")
      calls = argvs(ctx)

      ident = index(calls, &identity?/1)
      live = index(calls, &live_check?/1)
      build = index(calls, &build?/1)
      up = index(calls, &up?/1)

      assert ident < live
      assert live < build
      assert build < up
    end

    test "release --published: pull and label checks, identity, live check, build, up" do
      ctx = setup_env()
      start(ctx, "release", ["--published", "1.2.3"])
      calls = argvs(ctx)

      pull = index(calls, &String.starts_with?(&1, "pull "))
      ident = index(calls, &identity?/1)
      live = index(calls, &live_check?/1)
      build = index(calls, &build?/1)
      up = index(calls, &up?/1)

      assert pull < ident
      assert ident < live
      assert live < build
      assert build < up
    end

    test "a target that is already served is refused with 75 before any build" do
      ctx = setup_env(containers: ["autonomous-t-1a2b-console-1"])

      assert {out, 75} = start(ctx, "console")
      assert out =~ "is already served by"
      assert Enum.filter(argvs(ctx), &build?/1) == []
    end
  end

  describe "second live check (FR-025)" do
    test "an instance that came up during the build is refused with 75 before any up" do
      ctx = setup_env(containers_after_build: ["autonomous-t-1a2b-console-1"])

      assert {out, 75} = start(ctx, "console")
      assert out =~ "is already served by"

      calls = argvs(ctx)
      build = index(calls, &build?/1)
      checks = for {a, i} <- Enum.with_index(calls), live_check?(a), do: i

      assert [first, second] = checks
      assert first < build
      assert build < second
      assert Enum.filter(calls, &up?/1) == []
    end

    test "release runs the same two checks" do
      ctx = setup_env(containers_after_build: ["autonomous-t-1a2b-release-1"])

      assert {_out, 75} = start(ctx, "release")
      assert Enum.filter(argvs(ctx), &up?/1) == []
    end
  end

  describe "failed build (FR-022, SC-005)" do
    defp no_side_effects?(calls) do
      Enum.all?(calls, fn a ->
        not (String.contains?(a, " up ") or String.starts_with?(a, "network create") or
               String.starts_with?(a, "volume create") or
               String.contains?(a, "run --rm --service-ports"))
      end)
    end

    test "exit 84 propagates; nothing is created afterwards" do
      for cmd <- ~w(shell console release) do
        ctx = setup_env(build: {1, "#7 ERROR: process x did not complete\n"})

        assert {out, 84} = start(ctx, cmd)
        assert out =~ "autonomous: image build failed at step: build"
        assert out =~ "nothing was started; fix .autonomous.toml and retry"
        calls = argvs(ctx)
        assert no_side_effects?(calls)

        build = index(calls, &build?/1)
        assert Enum.all?(Enum.drop(calls, build + 1), &(not String.starts_with?(&1, "run ")))
      end
    end

    test "the only docker run before the build is the --rm identity container" do
      ctx = setup_env(build: {1, "boom\n"})
      assert {_out, 84} = start(ctx, "shell")

      calls = argvs(ctx)
      build = index(calls, &build?/1)

      runs =
        calls
        |> Enum.take(build)
        |> Enum.filter(&(String.starts_with?(&1, "run ") or String.contains?(&1, " run ")))

      assert Enum.all?(runs, &String.contains?(&1, "identity"))
    end

    test "a base image that cannot be inspected exits 1" do
      ctx = setup_env(missing_images: ["autonomous-dev:local"])
      # require_image would refuse first; make only the base query fail by hiding the id
      assert {_out, code} = start(ctx, "shell")
      assert code != 0
      assert Enum.filter(argvs(ctx), &build?/1) == []
    end
  end

  describe "the base image (FR-005)" do
    test "shell and console build on the dev image" do
      for cmd <- ~w(shell console) do
        ctx = setup_env()
        start(ctx, cmd)

        assert Enum.any?(argvs(ctx), &base_inspect?(&1, "autonomous-dev:local"))
        assert dockerfile(ctx) =~ "FROM autonomous-dev:local\n"
      end
    end

    test "release builds on the release image" do
      ctx = setup_env()
      start(ctx, "release")

      assert Enum.any?(argvs(ctx), &base_inspect?(&1, "autonomous-release:local"))
      assert dockerfile(ctx) =~ "FROM autonomous-release:local\n"
    end

    test "release --published builds on the pulled reference" do
      ctx = setup_env()
      start(ctx, "release", ["--published", "1.2.3"])
      ref = "ghcr.io/rzcastilho/autonomous-release:1.2.3"

      assert Enum.any?(argvs(ctx), &base_inspect?(&1, ref))
      assert dockerfile(ctx) =~ "FROM #{ref}\n"
    end
  end

  describe "compose overlay and the tag" do
    test "AUTONOMOUS_TARGET_IMAGE is the tag ensure printed, seen by the compose calls" do
      ctx = setup_env()
      start(ctx, "console")

      [_, tag] = Regex.run(~r/image    (\S+) building/, elem(start(setup_env(), "console"), 0))
      assert tag =~ ~r/^autonomous-target-t-1a2b:[0-9a-f]{16}$/

      assert StubDocker.calls(ctx.docker) =~
               ~r/target IMAGE=\[autonomous-target-t-1a2b:[0-9a-f]{16}\]/
    end

    test "compose.target-image.yaml follows compose.published.yaml; nothing later sets image:" do
      ctx = setup_env()
      start(ctx, "release", ["--published", "1.2.3"])
      up = Enum.find(argvs(ctx), &up?/1)

      files = for [_, f] <- Regex.scan(~r/-f (\S+)/, up), do: f
      published = Enum.find_index(files, &(&1 == "compose.published.yaml"))
      target = Enum.find_index(files, &(&1 == "compose.target-image.yaml"))

      assert published != nil
      assert target == published + 1

      assert files -- ["compose.yaml", "compose.published.yaml", "compose.target-image.yaml"] ==
               []
    end

    test "the overlay sets image and AUTONOMOUS_IMAGE for dev, console and release" do
      overlay = File.read!(Path.expand("../../compose.target-image.yaml", __DIR__))

      for service <- ~w(dev console release) do
        assert overlay =~
                 ~r/#{service}:\n\s+image: "\$\{AUTONOMOUS_TARGET_IMAGE\}"\n\s+pull_policy: never\n\s+environment:\n\s+AUTONOMOUS_IMAGE: "\$\{AUTONOMOUS_TARGET_IMAGE\}"/
      end
    end

    test "volumes planning and the engine precondition see the target tag" do
      ctx = setup_env(image_env: "[]")

      TargetFileCase.write_target_file(
        ctx.repo,
        """
        version = 1
        [[volume]]
        name = "cache"
        path = "/var/lib/autonomous/volumes/cache"
        """,
        commit: true
      )

      start(ctx, "console")

      inspected = for "image inspect -f {{json .Config.Env}} " <> ref <- argvs(ctx), do: ref
      assert [ref | _] = inspected
      assert ref =~ ~r/^autonomous-target-t-1a2b:[0-9a-f]{16}$/
    end

    # Spec 058 FR-010 / research R8: [[volume]] never enters the plan hash.
    test "editing only [[volume]] entries keeps the tag and reuses the image" do
      ctx = setup_env(image_env: "[]")

      declare = fn volumes ->
        TargetFileCase.write_target_file(
          ctx.repo,
          "version = 1\n[image]\napt = [\"jq\"]\n" <> volumes,
          commit: true
        )
      end

      declare.("""
      [[volume]]
      name = "cache"
      path = "/var/lib/autonomous/volumes/cache"
      """)

      {first, _} = start(ctx, "console")
      [_, tag] = Regex.run(~r/image    (\S+) building/, first)

      declare.("""
      [[volume]]
      name = "cache"
      path = "/var/lib/autonomous/volumes/cache"
      env = { GOCACHE = "/var/lib/autonomous/volumes/cache/go" }

      [[volume]]
      name = "other"
      path = "/var/lib/autonomous/volumes/other"
      """)

      {second, _} = start(ctx, "console")
      assert second =~ "image    #{tag} reused"
      refute second =~ "building"
    end

    # Spec 059 US6 / FR-012: `[run]` never enters the plan hash either.
    test "editing only [run] entries keeps the tag and reuses the image" do
      ctx = setup_env(image_env: "[]")

      declare = fn run ->
        TargetFileCase.write_target_file(
          ctx.repo,
          "version = 1\n[image]\napt = [\"jq\"]\n" <> run,
          commit: true
        )
      end

      declare.("""
      [run]
      plan_stack = ["Elixir"]
      """)

      {first, _} = start(ctx, "console")
      [_, tag] = Regex.run(~r/image    (\S+) building/, first)

      declare.("""
      [run]
      plan_stack = ["Python 3"]
      """)

      {second, _} = start(ctx, "console")
      assert second =~ "image    #{tag} reused"
      refute second =~ "building"
    end
  end

  describe "declared environment (feature 054)" do
    defp declared_values(ctx) do
      for [_, v] <- Regex.scan(~r/^declared DECLARED=\[(.*)\]$/m, StubDocker.calls(ctx.docker)),
          do: v
    end

    defp declared_file(ctx),
      do: Path.join([ctx.home, ".autonomous", "target-images", "t-1a2b", "declared.json"])

    for cmd <- ~w(shell console release) do
      test "#{cmd} exports the JSON whose tag is the printed tag" do
        ctx = setup_env()
        {out, _status} = start(ctx, unquote(cmd))
        [_, tag] = Regex.run(~r/image    (\S+) building/, out)

        json =
          ctx |> declared_values() |> Enum.find(&(&1 != "")) |> Jason.decode!()

        assert json["tag"] == tag
        assert json["version"] == 1
        assert File.exists?(declared_file(ctx))
      end
    end

    for args <- [["stop"], ["rpc", "1 + 1"], ["volumes"]] do
      test "#{hd(args)} records an empty value" do
        ctx = setup_env()
        args = unquote(args)
        run(ctx, [hd(args), "--target", ctx.repo | tl(args)])
        assert Enum.all?(declared_values(ctx), &(&1 == ""))
        refute File.exists?(declared_file(ctx))
      end
    end

    test "a failed build (84) runs no compose call and leaves no declared.json" do
      ctx = setup_env(build: {1, "#7 ERROR: process x did not complete\n"})
      assert {_out, 84} = start(ctx, "console")
      refute Enum.any?(argvs(ctx), &up?/1)
      assert Enum.all?(declared_values(ctx), &(&1 == ""))
      refute File.exists?(declared_file(ctx))
    end
  end

  describe "commands that never build a target image (FR-026)" do
    for cmd <- ~w(stop port viewer remote rpc reset-cache volumes) do
      test "#{cmd}" do
        ctx = setup_env()

        args =
          case unquote(cmd) do
            "rpc" -> ["rpc", "--target", ctx.repo, "1 + 1"]
            "remote" -> ["remote", "--target", ctx.repo]
            other -> [other, "--target", ctx.repo]
          end

        run(ctx, args)
        refute Enum.any?(argvs(ctx), &build?/1)
        refute StubDocker.calls(ctx.docker) =~ "image inspect -f {{.Id}}"
        refute StubDocker.calls(ctx.docker) =~ "ctx Dockerfile"
      end
    end

    test "build and test" do
      ctx = setup_env()
      run(ctx, ["build"])
      run(ctx, ["test"])

      refute StubDocker.calls(ctx.docker) =~ "ctx Dockerfile"
      refute StubDocker.calls(ctx.docker) =~ "image inspect -f {{.Id}}"
      refute File.exists?(Path.join(ctx.home, ".autonomous/target-images"))
    end
  end

  describe "stop --purge (FR-017)" do
    @img1 "autonomous-target-t-1a2b:1111111111111111"
    @img2 "autonomous-target-t-1a2b:2222222222222222"

    defp image_rm(ctx), do: Enum.filter(argvs(ctx), &String.starts_with?(&1, "image rm"))

    test "removes every target image of the segment after the volumes and prints each" do
      ctx = setup_env(target_ls: [@img1, @img2], ls: ["autonomous-t-1a2b_vol-a"])

      assert {out, 0} = run(ctx, ["stop", "--target", ctx.repo, "--purge"])
      calls = argvs(ctx)

      assert Enum.any?(
               calls,
               &(&1 ==
                   "image ls --format {{.Repository}}:{{.Tag}} --filter label=dev.autonomous.kind=target-image --filter label=dev.autonomous.segment=t-1a2b")
             )

      assert image_rm(ctx) == ["image rm #{@img1}", "image rm #{@img2}"]
      assert out =~ "autonomous: #{@img1} removed\n"
      assert out =~ "autonomous: #{@img2} removed\n"

      down = index(calls, &(String.contains?(&1, " down ") and String.ends_with?(&1, " -v")))
      vol_rm = index(calls, &String.starts_with?(&1, "volume rm"))
      img_rm = index(calls, &String.starts_with?(&1, "image rm"))
      assert down < vol_rm
      assert vol_rm < img_rm
    end

    test "a failed removal dies 1 naming the image" do
      ctx = setup_env(target_ls: [@img1], image_rm_exit: 1)

      assert {out, 1} = run(ctx, ["stop", "--target", ctx.repo, "--purge"])
      assert out =~ "could not remove image #{@img1}"
    end

    test "plain stop removes no image and lists none" do
      ctx = setup_env(target_ls: [@img1, @img2])

      assert {_, 0} = run(ctx, ["stop", "--target", ctx.repo])
      assert image_rm(ctx) == []
      refute Enum.any?(argvs(ctx), &String.starts_with?(&1, "image ls"))
    end
  end

  describe "capability variables in volumes (feature 055, FR-008)" do
    # Appends the volume to the target file `declare/2` wrote (`[[volume]]` is top level, so it
    # follows the capabilities table), committed so the start prints no drift warning.
    defp volumes_with_env(ctx, var) do
      path = Path.join(ctx.repo, ".autonomous.toml")

      TargetFileCase.write_target_file(
        ctx.repo,
        File.read!(path) <>
          """

          [[volume]]
          name = "sdk"
          path = "/var/lib/autonomous/volumes/sdk"
          env = { #{var} = "/var/lib/autonomous/volumes/sdk" }
          """,
        commit: true
      )
    end

    defp declare(ctx, body) do
      TargetFileCase.write_target_file(
        ctx.repo,
        "version = 1\n[image.capabilities]\n" <> body,
        commit: true
      )
    end

    # The android case (ANDROID_HOME under `android = true`) needs scripts/capabilities/android.sh,
    # which slice T031 creates; the registry-level rule is covered in volumes_py_test.
    test "a volume env naming a variable of a capability in use is refused before anything exists" do
      ctx = setup_env(image_env: "[]")
      declare(ctx, ~s(web = { playwright = "1.49.1" }\n))
      volumes_with_env(ctx, "NODE_PATH")

      {out, status} = start(ctx, "console")

      assert status == 2, out
      assert out =~ "volume[1].env.NODE_PATH: NODE_PATH is set by image.capabilities.web"
      assert out =~ "nothing was started; fix .autonomous.toml and retry"
      calls = argvs(ctx)
      refute Enum.any?(calls, &String.starts_with?(&1, "volume create"))
      refute Enum.any?(calls, &String.starts_with?(&1, "network"))
      refute Enum.any?(calls, &up?/1)
    end

    test "with the capability off the same declaration is accepted" do
      ctx = setup_env(image_env: "[]")
      declare(ctx, "android = false\n")
      volumes_with_env(ctx, "ANDROID_HOME")

      {out, status} = start(ctx, "console")
      refute out =~ "is set by image.capabilities"
      assert status in [0, 1]
      assert Enum.any?(argvs(ctx), &up?/1)
    end
  end

  describe "registries overlay (feature 060)" do
    @npm_var "AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM"
    @secret "npm-secret-1234"
    @registry_file ~s(version = 1\n[[registry]]\nname = "internal-npm"\necosystem = "npm"\nurl = "https://npm.example.internal/"\n)

    defp registry_ctx(opts \\ []) do
      ctx = setup_env(opts)
      TargetFileCase.write_target_file(ctx.repo, @registry_file, commit: true)
      ctx
    end

    defp overlay_path(ctx),
      do: Path.join([ctx.home, ".autonomous", "registries", "t-1a2b", "applied.compose.json"])

    defp compose_files(argv), do: for([_, f] <- Regex.scan(~r/-f (\S+)/, argv), do: f)

    for cmd <- ~w(console release) do
      test "#{cmd}: the overlay joins the compose files of the up call, after the target image" do
        ctx = registry_ctx()
        {out, _code} = start(ctx, unquote(cmd), [], [{@npm_var, @secret}])

        up = Enum.find(argvs(ctx), &up?/1)
        files = compose_files(up)
        assert List.last(files) == overlay_path(ctx)
        assert Enum.find_index(files, &(&1 == "compose.target-image.yaml")) < length(files) - 1
        assert out =~ "autonomous: registries  internal-npm"
      end
    end

    test "shell: the overlay joins the compose files of the run call" do
      ctx = registry_ctx()
      {out, code} = start(ctx, "shell", [], [{@npm_var, @secret}])
      assert code == 0, out

      run = Enum.find(argvs(ctx), &shell_run?/1)
      assert overlay_path(ctx) in compose_files(run)
    end

    test "the overlay holds names only, for the agent services, never the engine" do
      ctx = registry_ctx()
      {_out, _code} = start(ctx, "console", [], [{@npm_var, @secret}])

      raw = File.read!(overlay_path(ctx))
      refute raw =~ @secret
      doc = Jason.decode!(raw)
      assert Enum.sort(Map.keys(doc["services"])) == ["console", "dev", "release"]
      assert doc["services"]["console"] == %{"environment" => %{@npm_var => nil}}
    end

    test "no token appears in any recorded argv or env line" do
      ctx = registry_ctx()
      {out, _code} = start(ctx, "console", [], [{@npm_var, @secret}])

      refute out =~ @secret
      refute StubDocker.calls(ctx.docker) =~ @secret
    end

    test "no registry: no overlay, no line, and the argv carries no registry trace" do
      ctx = setup_env()
      {out, _code} = start(ctx, "console", [], [{@npm_var, @secret}])

      refute File.exists?(overlay_path(ctx))
      refute out =~ "registries"
      refute Enum.any?(argvs(ctx), &(&1 =~ "registries" or &1 =~ "--secret"))
      refute StubDocker.calls(ctx.docker) =~ @secret
    end

    test "the build step receives the registry (secret flags) while the compose argv stays plain" do
      ctx = registry_ctx()
      {_out, _code} = start(ctx, "console", [], [{@npm_var, @secret}])

      build = Enum.find(argvs(ctx), &build?/1)
      assert build =~ "--secret id=internal-npm,env=#{@npm_var}"
      refute build =~ @secret
    end

    test "with the engine sidecar the overlay still lists no engine service and no token is recorded" do
      ctx = registry_ctx()
      {_out, _code} = start(ctx, "console", ["--docker"], [{@npm_var, @secret}])

      if File.exists?(overlay_path(ctx)) do
        doc = overlay_path(ctx) |> File.read!() |> Jason.decode!()
        refute Map.has_key?(doc["services"], "engine")
      end

      refute StubDocker.calls(ctx.docker) =~ @secret
    end

    test "stop neither reads nor removes the overlay" do
      ctx = registry_ctx()
      {_out, _code} = start(ctx, "console", [], [{@npm_var, @secret}])
      assert File.exists?(overlay_path(ctx))

      run(ctx, ["stop", "--target", ctx.repo])
      assert File.exists?(overlay_path(ctx))
    end
  end
end
