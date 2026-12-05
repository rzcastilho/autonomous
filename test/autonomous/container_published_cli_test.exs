defmodule Autonomous.ContainerPublishedCliTest do
  @moduledoc """
  Runs the real `scripts/autonomous` against a stub `docker` and a stub `id`
  (feature 049, contracts/wrapper-published.md).
  """
  use ExUnit.Case, async: true

  alias Autonomous.StubDocker

  @wrapper Path.expand("../../scripts/autonomous", __DIR__)
  @segment "t-1a2b"
  @project "autonomous-#{@segment}"
  @registry "ghcr.io/rzcastilho"
  @release_ref "#{@registry}/autonomous-release:edge"
  @engine_ref "#{@registry}/autonomous-engine:edge"

  defp setup_env(opts \\ []) do
    base = Path.join(System.tmp_dir!(), "published_cli_#{System.unique_integer([:positive])}")
    home = Path.join(base, "home")
    xdg = Path.join(base, "xdg")
    repo = Path.join(base, "repo")
    idbin = Path.join(base, "idbin")
    File.mkdir_p!(home)
    File.mkdir_p!(xdg)
    File.mkdir_p!(repo)
    File.mkdir_p!(idbin)
    {_, 0} = System.cmd("git", ["init", "-q", repo])
    Autonomous.TargetFileCase.seed!(repo)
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
      [
        {"PATH", ctx.idbin <> ":" <> ctx.docker.bin <> ":" <> System.get_env("PATH")},
        {"HOME", ctx.home},
        {"XDG_CONFIG_HOME", ctx.xdg},
        {"SSH_AUTH_SOCK", ""},
        {"GH_CONFIG_DIR", ""},
        {"AUTONOMOUS_START_TIMEOUT", "1"}
      ] ++ extra_env

    System.cmd("sh", [@wrapper | args], env: env, stderr_to_stdout: true)
  end

  defp declare_docker(ctx) do
    Autonomous.TargetFileCase.write_target_file(
      ctx.repo,
      "version = 1\n[image.capabilities]\ndocker = true\n",
      commit: true
    )
  end

  defp release(ctx, extra \\ [], env \\ []),
    do:
      run(ctx, ["release", "--target", ctx.repo, "--port", StubDocker.free_port()] ++ extra, env)

  # Feature 053 adds a target-image start step; this suite asserts the older contracts.
  defp argvs(ctx), do: StubDocker.argvs_without_target_image(ctx.docker)
  defp index(argvs, fragment), do: Enum.find_index(argvs, &String.contains?(&1, fragment))

  defp refute_created(ctx) do
    a = argvs(ctx)
    refute Enum.any?(a, &(&1 =~ " up "))
    refute Enum.any?(a, &String.starts_with?(&1, "volume create"))
    refute Enum.any?(a, &String.starts_with?(&1, "network create"))
  end

  describe "refusals before any container, network or volume" do
    test "a ref outside the grammar is refused with 2" do
      for ref <- ["v1", "latest2", "sha-xyz", "1.2", "Edge", "sha-0123456789abc"] do
        ctx = setup_env()
        assert {out, 2} = release(ctx, ["--published", ref])
        assert out =~ ref
        assert argvs(ctx) == []
      end
    end

    test "console and shell with --published are refused with 79" do
      for cmd <- ~w(console shell) do
        ctx = setup_env()
        assert {out, 79} = run(ctx, [cmd, "--target", ctx.repo, "--published", "edge"])
        assert out =~ "--published works only with release"
        assert out =~ "scripts/autonomous build"
        assert argvs(ctx) == []
      end
    end

    test "--published is an unknown option for the other commands" do
      for cmd <- ~w(stop port viewer remote build) do
        ctx = setup_env()
        assert {out, 2} = run(ctx, [cmd, "--published", "edge"])
        assert out =~ "--published"
        assert argvs(ctx) == []
      end
    end

    test "retired flags with --published are refused with 2, naming the key (feature 064)" do
      for {opt, extra, key} <- [
            {"--android", [], "image.capabilities.android"},
            {"--apt", ["curl"], "image.apt"},
            {"--docker", [], "image.capabilities.docker"}
          ] do
        # also on a non-1000 host
        ctx = setup_env(ids: {1003, 1003})
        assert {out, 2} = release(ctx, ["--published", "edge", opt | extra])
        assert out =~ "retired option(s) #{opt}: declare #{key} in .autonomous.toml instead"
        refute out =~ "build-time option"
        assert argvs(ctx) == []
      end
    end

    test "a retired flag without --published is the same refusal" do
      ctx = setup_env()
      assert {out, 2} = release(ctx, ["--apt", "curl"])
      assert out =~ "retired option(s) --apt"
    end

    test "--agent-root with --published is retired (exit 2, not 79), with no pull (063)" do
      ctx = setup_env()
      assert {out, 2} = release(ctx, ["--published", "edge", "--agent-root"])
      assert out =~ "--agent-root is retired"
      assert out =~ "image.apt"
      assert argvs(ctx) == []
    end

    test "root hosts are refused with 80 before any docker call" do
      for ids <- [{0, 0}, {1003, 0}, {0, 1003}] do
        ctx = setup_env(ids: ids)
        assert {out, 80} = release(ctx, ["--published", "edge"])
        assert out =~ "published images do not run as root"
        {uid, gid} = ids
        assert out =~ "#{uid}:#{gid}"
        refute Enum.any?(argvs(ctx), &String.starts_with?(&1, "pull"))
        refute_created(ctx)
      end
    end

    test "a pre-feature reference (no identity label) on a non-1000 host is refused with 80" do
      ctx = setup_env(ids: {1003, 1003}, image_labels: "1000 1000")
      assert {out, 80} = release(ctx, ["--published", "edge"])
      assert out =~ "predates any-identity support"
      assert out =~ "1003:1003"
      assert out =~ "scripts/autonomous build --release"
      assert index(argvs(ctx), "pull #{@release_ref}")
      refute_created(ctx)
    end

    test "with docker = true an engine image without the identity label is refused, naming it" do
      ctx =
        setup_env(ids: {1003, 1003}, image_labels: "1000 1000 any", engine_labels: "1000 1000")

      declare_docker(ctx)
      assert {out, 80} = release(ctx, ["--published", "edge"])
      assert out =~ "published image #{@engine_ref} predates any-identity support"
      refute_created(ctx)
    end

    test "a pulled image whose labels are not 1000 is refused with 80" do
      ctx = setup_env(image_labels: "1001 1001")
      assert {out, 80} = release(ctx, ["--published", "edge"])
      assert out =~ "1000:1000"
      assert index(argvs(ctx), "pull #{@release_ref}")
      refute_created(ctx)
    end

    test "'manifest unknown' and 'not found' are refused with 81, naming the full reference" do
      for msg <- ["Error response from daemon: manifest unknown", "manifest for x not found"] do
        ctx = setup_env(pull: {1, msg})
        assert {out, 81} = release(ctx, ["--published", "0.4.0"])
        assert out =~ "published image #{@registry}/autonomous-release:0.4.0 not found"
        refute_created(ctx)
      end
    end

    test "'denied', 'unauthorized' and 'forbidden' are refused with 82 with the login hint" do
      for msg <- ["pull access denied", "unauthorized: authentication required", "403 Forbidden"] do
        ctx = setup_env(pull: {1, msg})
        assert {out, 82} = release(ctx, ["--published", "edge"])
        assert out =~ "registry denied access to #{@release_ref}"
        assert out =~ "docker login ghcr.io"
        refute_created(ctx)
      end
    end

    test "any other pull failure exits 1 with the docker message" do
      ctx = setup_env(pull: {1, "net/http: TLS handshake timeout"})
      assert {out, 1} = release(ctx, ["--published", "edge"])
      assert out =~ "TLS handshake timeout"
      refute_created(ctx)
    end

    test "with docker = true the engine image is pulled too, and its failure is classified" do
      ctx = setup_env(pull: {1, "manifest unknown"})
      declare_docker(ctx)
      assert {out, 81} = release(ctx, ["--published", "edge"])
      assert out =~ @release_ref or out =~ @engine_ref
      refute_created(ctx)
    end

    test "AUTONOMOUS_REGISTRY changes the registry prefix" do
      ctx = setup_env(pull: {1, "manifest unknown"})

      assert {out, 81} =
               release(ctx, ["--published", "edge"], [
                 {"AUTONOMOUS_REGISTRY", "registry.example/acme"}
               ])

      assert out =~ "registry.example/acme/autonomous-release:edge"
    end

    test "the wrapper never passes credentials to docker" do
      ctx = setup_env(pull: {1, "unauthorized"})

      release(ctx, ["--published", "edge"], [
        {"GH_TOKEN", "ghp_secret"},
        {"GITHUB_TOKEN", "ghs_secret"}
      ])

      refute StubDocker.calls(ctx.docker) =~ "secret"
      refute Enum.any?(argvs(ctx), &(&1 =~ "login"))
    end
  end

  describe "success path" do
    defp serve_later(port) do
      Task.async(fn ->
        Process.sleep(3000)

        {:ok, l} =
          :gen_tcp.listen(port, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

        for _ <- 1..5 do
          case :gen_tcp.accept(l, 15_000) do
            {:ok, s} ->
              :gen_tcp.send(
                s,
                "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
              )

              :gen_tcp.close(s)

            _ ->
              :ok
          end
        end

        :gen_tcp.close(l)
      end)
    end

    defp free_port do
      {:ok, l} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
      {:ok, p} = :inet.port(l)
      :gen_tcp.close(l)
      p
    end

    test "pulls, adds the published overlay, never builds or pulls at up, records the reference" do
      ctx = setup_env(missing_images: ["autonomous-release:local", "autonomous-dev:local"])
      port = free_port()
      task = serve_later(port)

      assert {out, 0} =
               run(
                 ctx,
                 ["release", "--target", ctx.repo, "--port", "#{port}", "--published", "edge"],
                 [
                   {"AUTONOMOUS_START_TIMEOUT", "30"}
                 ]
               )

      Task.shutdown(task, :brutal_kill)

      assert out =~ "image    #{@release_ref}"
      assert out =~ "console ready at http://127.0.0.1:#{port}/"

      a = argvs(ctx)
      pull = index(a, "pull #{@release_ref}")
      labels = index(a, "image inspect --format")
      identity = index(a, " identity")

      up =
        index(
          a,
          "-f compose.yaml -f compose.published.yaml up -d --no-build --pull never release"
        )

      assert pull && labels && identity && up
      assert pull < labels and labels < identity and identity < up

      assert Enum.at(a, identity) =~
               "-f compose.yaml -f compose.published.yaml run --rm --no-deps -T release identity"

      refute Enum.any?(a, &(&1 =~ "autonomous-release:local"))
      refute Enum.any?(a, &(&1 =~ "compose.published-engine.yaml"))

      file = Path.join([ctx.home, ".autonomous", "published-release"])
      assert File.read!(file) |> String.trim() == @release_ref
      refute File.exists?(file <> ".tmp")
      assert [] == Path.wildcard(file <> ".*")
    end

    test "docker = true adds compose.published-engine.yaml after compose.engine.yaml and uses the pulled engine" do
      ctx = setup_env(agent_exit: 78, missing_images: ["autonomous-engine:local"])
      declare_docker(ctx)
      assert {_, 78} = release(ctx, ["--published", "edge"])
      a = argvs(ctx)

      assert index(a, "pull #{@release_ref}")
      assert index(a, "pull #{@engine_ref}")
      assert index(a, "image inspect #{@engine_ref}")
      assert index(a, "run --rm --entrypoint sh autonomous-target-#{@segment}:")

      files =
        "-f compose.yaml -f compose.published.yaml -f compose.engine.yaml -f compose.published-engine.yaml"

      assert index(a, "#{files} up -d --no-build --pull never --wait --wait-timeout 60 engine")
      assert index(a, "#{files} up -d --no-build --pull never release")
    end

    test "a non-1000 host with identity=any images starts: no identity refusal, published overlay" do
      for {uid, gid} <- [{1003, 1003}, {1003, 100}] do
        ctx = setup_env(ids: {uid, gid}, agent_exit: 78)
        assert {out, 78} = release(ctx, ["--published", "edge"])
        refute out =~ "predates"
        refute out =~ "do not run as root"

        a = argvs(ctx)

        assert index(
                 a,
                 "-f compose.yaml -f compose.published.yaml up -d --no-build --pull never release"
               )

        assert StubDocker.calls(ctx.docker) =~ "ids UID=[#{uid}] GID=[#{gid}]"
        refute Enum.any?(a, &(&1 =~ "compose.published-engine.yaml"))
      end
    end

    test "1000:1000 with identity=any keeps the spec 049 argv; without the label it still starts" do
      for labels <- ["1000 1000 any", "1000 1000"] do
        ctx = setup_env(image_labels: labels, agent_exit: 78)
        assert {_, 78} = release(ctx, ["--published", "edge"])

        assert index(
                 argvs(ctx),
                 "-f compose.yaml -f compose.published.yaml up -d --no-build --pull never release"
               )
      end
    end

    test "1003:1003 with docker = true and both images identity=any adds the published engine overlay" do
      ctx =
        setup_env(ids: {1003, 1003}, agent_exit: 78, missing_images: ["autonomous-engine:local"])

      declare_docker(ctx)
      assert {_, 78} = release(ctx, ["--published", "edge"])

      assert index(
               argvs(ctx),
               "-f compose.yaml -f compose.published.yaml -f compose.engine.yaml -f compose.published-engine.yaml up -d --no-build --pull never release"
             )
    end

    test "a failed console start does not record the reference" do
      ctx = setup_env(agent_exit: 78)
      assert {_, 78} = release(ctx, ["--published", "edge"])
      refute File.exists?(Path.join([ctx.home, ".autonomous", "published-release"]))
    end
  end

  describe "without --published nothing changes" do
    test "release argv is byte-identical to the pre-049 wrapper" do
      ctx = setup_env(agent_exit: 78)
      assert {_, 78} = release(ctx)

      assert argvs(ctx) == [
               "info --format {{.OperatingSystem}}",
               "image inspect autonomous-release:local",
               "compose -p autonomous-bootstrap -f compose.yaml run --rm --no-deps -T release identity",
               "ps --filter label=com.docker.compose.project=#{@project} --format {{.Names}}",
               "compose -p #{@project} -f compose.yaml up -d --no-build --pull never release",
               "compose -p #{@project} -f compose.yaml ps -aq release",
               "inspect -f {{.State.Status}} {{.State.ExitCode}} cid-agent",
               "compose -p #{@project} -f compose.yaml logs --no-log-prefix release"
             ]
    end

    test "console argv is byte-identical to the pre-049 wrapper" do
      ctx = setup_env(agent_exit: 78)

      assert {_, 78} =
               run(ctx, ["console", "--target", ctx.repo, "--port", StubDocker.free_port()])

      assert argvs(ctx) == [
               "info --format {{.OperatingSystem}}",
               "image inspect autonomous-dev:local",
               "compose -p autonomous-bootstrap -f compose.yaml run --rm --no-deps -T dev identity",
               "ps --filter label=com.docker.compose.project=#{@project} --format {{.Names}}",
               "compose -p #{@project} -f compose.yaml up -d --no-build --pull never console",
               "compose -p #{@project} -f compose.yaml ps -aq console",
               "inspect -f {{.State.Status}} {{.State.ExitCode}} cid-agent",
               "compose -p #{@project} -f compose.yaml logs --no-log-prefix console"
             ]
    end

    test "shell argv is byte-identical to the pre-049 wrapper" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["shell", "--target", ctx.repo, "--port", StubDocker.free_port()])

      assert argvs(ctx) == [
               "info --format {{.OperatingSystem}}",
               "image inspect autonomous-dev:local",
               "compose -p autonomous-bootstrap -f compose.yaml run --rm --no-deps -T dev identity",
               "compose -p #{@project} -f compose.yaml run --rm --service-ports -T dev shell"
             ]
    end

    test "release and console argv do not change on a non-1000 host (FR-012)" do
      ctx = setup_env(ids: {1003, 1003}, agent_exit: 78)
      assert {_, 78} = release(ctx)
      refute Enum.any?(argvs(ctx), &(&1 =~ "published"))

      assert "compose -p #{@project} -f compose.yaml up -d --no-build --pull never release" in argvs(
               ctx
             )
    end

    test "no published file is written" do
      ctx = setup_env(agent_exit: 78)
      release(ctx)
      refute File.exists?(Path.join([ctx.home, ".autonomous", "published-release"]))
    end
  end

  describe "identity_image for stop, port, viewer, remote, rpc" do
    defp write_published(ctx, ref) do
      dir = Path.join(ctx.home, ".autonomous")
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "published-release"), ref <> "\n")
    end

    test "a local dev image keeps the pre-049 argv, even with a published file present" do
      for cmd <- ~w(stop port viewer) do
        ctx = setup_env(containers: ["c"], published: %{"c" => "127.0.0.1:1"})
        write_published(ctx, @release_ref)
        run(ctx, [cmd, "--target", ctx.repo])

        assert Enum.take(argvs(ctx), 2) == [
                 "image inspect autonomous-dev:local",
                 "compose -p autonomous-bootstrap -f compose.yaml run --rm --no-deps -T dev identity"
               ]
      end
    end

    test "no dev image: the local release image is used (service release)" do
      ctx =
        setup_env(
          missing_images: ["autonomous-dev:local"],
          containers: ["c"],
          published: %{"c" => "127.0.0.1:7"}
        )

      assert {out, 0} = run(ctx, ["port", "--target", ctx.repo])
      assert out =~ "127.0.0.1:7"
      assert index(argvs(ctx), "-f compose.yaml run --rm --no-deps -T release identity")
    end

    test "neither local image: the recorded published reference is used with the published overlay" do
      ctx =
        setup_env(
          missing_images: ["autonomous-dev:local", "autonomous-release:local"],
          containers: ["c"],
          published: %{"c" => "127.0.0.1:7"}
        )

      write_published(ctx, @release_ref)

      for cmd <- ~w(stop port viewer) do
        run(ctx, [cmd, "--target", ctx.repo])
      end

      a = argvs(ctx)
      assert index(a, "image inspect #{@release_ref}")

      assert index(
               a,
               "compose -p autonomous-bootstrap -f compose.yaml -f compose.published.yaml run --rm --no-deps -T release identity"
             )

      assert index(a, "-f compose.yaml -f compose.published.yaml down")
    end

    # `remote` refuses without a terminal (these tests have none) before any docker
    # call; `rpc` shares its identity path, so it stands in here.
    test "rpc prefers the local release image, then the recorded published reference" do
      ctx = setup_env(missing_images: ["autonomous-release:local"])
      write_published(ctx, @release_ref)
      run(ctx, ["rpc", "--target", ctx.repo, "node()"])

      assert index(
               argvs(ctx),
               "compose -p autonomous-bootstrap -f compose.yaml -f compose.published.yaml run --rm --no-deps -T release identity"
             )
    end

    test "nothing present exits 5 with today's message" do
      for cmd <- ~w(stop port viewer) do
        ctx = setup_env(missing_images: ["autonomous-dev:local", "autonomous-release:local"])
        assert {out, 5} = run(ctx, [cmd, "--target", ctx.repo])
        assert out =~ "image autonomous-dev:local not found; run scripts/autonomous build"
        refute Enum.any?(argvs(ctx), &(&1 =~ " up "))
      end

      ctx = setup_env(missing_images: ["autonomous-release:local"])
      assert {out, 5} = run(ctx, ["rpc", "--target", ctx.repo, "node()"])
      assert out =~ "image autonomous-release:local not found; run scripts/autonomous build"
    end

    test "a recorded reference whose image is gone exits 5" do
      ctx =
        setup_env(
          missing_images: ["autonomous-dev:local", "autonomous-release:local", @release_ref]
        )

      write_published(ctx, @release_ref)
      assert {out, 5} = run(ctx, ["port", "--target", ctx.repo])
      assert out =~ "not found"
    end
  end
end
