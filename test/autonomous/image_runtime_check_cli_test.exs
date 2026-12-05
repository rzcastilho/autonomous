defmodule Autonomous.ImageRuntimeCheckCliTest do
  @moduledoc """
  Runs the real `scripts/ci/image-runtime-check.sh` against `StubDocker`
  (feature 049, contracts/runtime-check.md). A thin wrapper in front of the stub
  scripts the calls the runtime check adds (`inspect -f`, `exec ... node`,
  `logs`); everything else is delegated to `StubDocker`.
  """
  use ExUnit.Case, async: true

  alias Autonomous.StubDocker

  @script Path.expand("../../scripts/ci/image-runtime-check.sh", __DIR__)

  @minimal_groups ~w(browsers container-client display android sudo toolchain env present)
  @minimal_ok Enum.join(
                [
                  "browsers ok none",
                  "container-client ok none",
                  "display ok none",
                  "android ok none",
                  "sudo ok none",
                  "toolchain ok none",
                  "present ok base tools"
                ],
                "\n"
              )

  defp setup_env(opts \\ []) do
    base = Path.join(System.tmp_dir!(), "runtime_check_#{System.unique_integer([:positive])}")
    File.mkdir_p!(base)
    on_exit(fn -> File.rm_rf!(base) end)

    docker = StubDocker.install(base, opts)
    real = Path.join(docker.bin, "docker.real")
    File.rename!(Path.join(docker.bin, "docker"), real)
    argv_log = Path.join(base, "argv.log")

    status = Keyword.get(opts, :status, "running 0")
    exec_rc = Keyword.get(opts, :exec_rc, 0)
    manager_rc = Keyword.get(opts, :manager_rc, 0)
    manager_out = Keyword.get(opts, :manager_out, "/opt/toolchain/fixture/bin/fixture-tool")
    dpkg_rc = Keyword.get(opts, :dpkg_rc, 0)
    dpkg_out = Keyword.get(opts, :dpkg_out, "install ok installed")
    docker_failing = Keyword.get(opts, :docker_failing, nil)
    rc_for = fn comp -> if comp == docker_failing, do: 1, else: 0 end
    docker_rc = rc_for.("docker")
    compose_rc = rc_for.("compose")
    buildx_rc = rc_for.("buildx")

    minimal_out = Keyword.get(opts, :minimal_out, @minimal_ok)

    browser_out =
      Keyword.get(
        opts,
        :browser_out,
        "ok browsers chromium\nok browsers firefox\nok browsers webkit"
      )

    File.write!(Path.join(docker.bin, "docker"), """
    #!/bin/sh
    # one line per call
    printf '%s\\n' "$*" >> "#{argv_log}"
    case "$1" in
      inspect) echo "#{status}"; exit 0 ;;
      logs) echo "log line"; exit 0 ;;
      exec)
        case "$*" in
          *MINIMAL_PROBE*) printf '%s\\n' "#{minimal_out}"; exit 0 ;;
          *" id -un") echo autonomous; exit #{exec_rc} ;;
          *" node -e "*) printf '%s\\n' "#{browser_out}"; exit #{exec_rc} ;;
          *AUTONOMOUS_TARGET_PATH*) printf '%s\\n' "#{manager_out}"; exit #{manager_rc} ;;
          *dpkg-query*) printf '%s' "#{dpkg_out}"; exit #{dpkg_rc} ;;
          *" docker --version") echo "Docker version 27.3.1"; exit #{docker_rc} ;;
          *" docker compose version") echo "Docker Compose version v2.29.7"; exit #{compose_rc} ;;
          *" docker buildx version") echo "github.com/docker/buildx v0.17.1"; exit #{buildx_rc} ;;
          *) exit #{exec_rc} ;;
        esac ;;
    esac
    exec "#{real}" "$@"
    """)

    File.chmod!(Path.join(docker.bin, "docker"), 0o755)

    # `chown` to 1000:1000 must work on any host; sudo is never needed with this stub.
    for tool <- ~w(chown sleep) do
      path = Path.join(docker.bin, tool)
      File.write!(path, "#!/bin/sh\nexit 0\n")
      File.chmod!(path, 0o755)
    end

    %{base: base, docker: docker, argv_log: argv_log}
  end

  defp run(ctx, args, extra_env \\ []) do
    env =
      [
        {"PATH", ctx.docker.bin <> ":" <> System.get_env("PATH")},
        {"RUNNER_TEMP", Path.join(ctx.base, "tmp")},
        {"GITHUB_WORKSPACE", ctx.base},
        {"AUTONOMOUS_CHECK_TIMEOUT", "4"}
      ] ++ extra_env

    File.mkdir_p!(Path.join(ctx.base, "tmp"))
    System.cmd("sh", [@script | args], env: env, stderr_to_stdout: true)
  end

  defp argvs(ctx) do
    if File.exists?(ctx.argv_log),
      do: ctx.argv_log |> File.read!() |> String.split("\n", trim: true),
      else: []
  end

  # Same stub docker, but every `docker exec` now fails.
  defp setup_failing_exec(ctx) do
    bin = ctx.docker.bin
    failing = Path.join(bin, "docker")
    real = Path.join(bin, "docker.wrapped")
    File.rename!(failing, real)

    File.write!(failing, """
    #!/bin/sh
    case "$1" in exec) echo "boom"; exit 1 ;; esac
    exec "#{real}" "$@"
    """)

    File.chmod!(failing, 0o755)
    ctx
  end

  defp start_argv(ctx), do: Enum.find(argvs(ctx), &String.starts_with?(&1, "run -d"))

  describe "start" do
    test "dev: network none, uid:gid 1000, init, shm, no credentials" do
      ctx = setup_env()
      assert {out, 0} = run(ctx, ["start", "dev", "autonomous-dev:ci"])
      assert out =~ "ok start dev"
      argv = start_argv(ctx)
      assert argv =~ "--network none"
      assert argv =~ "--user 1000:1000"
      assert argv =~ "--init"
      assert argv =~ "--shm-size 1g"
      refute argv =~ "AUTONOMOUS_DISPLAY"
      assert argv =~ "-e AUTONOMOUS_SERVICE=dev"
      assert argv =~ ":/workspace"
      assert argv =~ ~r/autonomous-dev:ci console$/
      refute argv =~ "AUTONOMOUS_SECRET_KEY_BASE"
    end

    test "release: network none, secret key base of 64 hex, no viewer, no checkout mount" do
      ctx = setup_env()
      assert {out, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert out =~ "ok start release"
      argv = start_argv(ctx)
      assert argv =~ "--network none"
      assert argv =~ "--user 1000:1000"
      assert argv =~ "--init"
      assert argv =~ "--shm-size 1g"
      refute argv =~ "AUTONOMOUS_DISPLAY"
      assert argv =~ ~r/-e AUTONOMOUS_SECRET_KEY_BASE=[0-9a-f]{64}(\s|$)/
      refute argv =~ ":/workspace"
      assert argv =~ ~r/autonomous-release:ci release$/
    end

    test "a failing docker run reports FAIL start and exits 1" do
      ctx = setup_env(run_exit: 125)
      assert {out, 1} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert out =~ "FAIL start release (1000:1000): "
    end
  end

  describe "release-any (feature 050)" do
    test "runs the release image as the default 1003:1004 identity, network none" do
      ctx = setup_env()
      assert {out, 0} = run(ctx, ["start", "release-any", "autonomous-release:ci"])
      assert out =~ "ok start release-any (1003:1004)"
      argv = start_argv(ctx)
      assert argv =~ "--network none"
      assert argv =~ "--user 1003:1004"
      assert argv =~ "-e AUTONOMOUS_SERVICE=release"
      assert argv =~ ~r/autonomous-release:ci release$/
      refute argv =~ "--privileged"
      refute argv =~ "AUTONOMOUS_DISPLAY"
    end

    test "AUTONOMOUS_CHECK_ANY_IDENTITY overrides the identity" do
      ctx = setup_env()

      assert {out, 0} =
               run(ctx, ["start", "release-any", "autonomous-release:ci"], [
                 {"AUTONOMOUS_CHECK_ANY_IDENTITY", "2001:2002"}
               ])

      assert out =~ "ok start release-any (2001:2002)"
      assert start_argv(ctx) =~ "--user 2001:2002"
    end

    for id <- ["0:0", "0:5", "5:0", "1000:1000", "abc:1", "1003"] do
      test "identity #{id} fails at start" do
        ctx = setup_env()

        assert {out, 1} =
                 run(ctx, ["start", "release-any", "autonomous-release:ci"], [
                   {"AUTONOMOUS_CHECK_ANY_IDENTITY", unquote(id)}
                 ])

        assert out =~ "FAIL start release-any (#{unquote(id)})"
        assert start_argv(ctx) == nil
      end
    end

    test "identity and worktree subcommands exist for every kind and carry the label" do
      for kind <- ~w(dev release release-any) do
        ctx = setup_env()
        assert {_, 0} = run(ctx, ["start", kind, "autonomous-#{kind}:ci"])
        label = if kind == "release-any", do: "(1003:1004)", else: "(1000:1000)"

        assert {out, 0} = run(ctx, ["identity", kind])
        assert out =~ "ok identity #{kind} #{label}: id -un"
        assert {out, 1} = run(setup_failing_exec(ctx), ["identity", kind])
        assert out =~ "FAIL identity #{kind} #{label}: "
      end
    end

    test "release-any argv carries the account shim only after a shim file is found" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["start", "release-any", "autonomous-release:ci"])
      assert {_, 0} = run(ctx, ["identity", "release-any"])
      assert Enum.any?(argvs(ctx), &String.contains?(&1, "exec -e LD_PRELOAD=libnss_wrapper.so"))
      assert Enum.any?(argvs(ctx), &String.contains?(&1, "test -f /tmp/autonomous-nss/passwd"))
    end

    test "worktree fails when git reports an ownership problem or the branch is missing" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["start", "release-any", "autonomous-release:ci"])
      # the stub docker does not run git, so no branch ref exists on the host
      assert {out, 1} = run(ctx, ["worktree", "release-any"])
      assert out =~ "FAIL worktree release-any (1003:1004): branch ci/check was not created"
    end
  end

  describe "forbidden items" do
    test "never appear in any docker argv" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["start", "dev", "autonomous-dev:ci"])
      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])

      assert {_, 0} = run(ctx, ["start", "release-any", "autonomous-release:ci"])

      for step <- ~w(entrypoint browsers display viewer identity),
          kind <- ~w(dev release release-any) do
        assert {_, 0} = run(ctx, [step, kind])
      end

      # the stub runs no git, so the host-side ownership check fails; only the argv matters
      for kind <- ~w(dev release release-any), do: run(ctx, ["worktree", kind])

      for kind <- ~w(dev release release-any), do: assert({_, 0} = run(ctx, ["stop", kind]))

      argv = Enum.join(argvs(ctx), "\n")

      for bad <- ~w(--privileged docker.sock .claude .ssh) do
        refute argv =~ bad, "argv contains #{bad}"
      end

      refute argv =~ ~r/\.config\/gh|\/gh:|\sgh\s/

      for name <-
            ~w(ANTHROPIC_ CLAUDE_CODE_OAUTH_TOKEN GH_TOKEN GITHUB_TOKEN SSH_AUTH_SOCK) do
        refute argv =~ name, "argv forwards #{name}"
      end

      for argv_line <- argvs(ctx), String.starts_with?(argv_line, "run -d") do
        assert [_] = Regex.scan(~r/--network\s+\S+/, argv_line)
        assert argv_line =~ "--network none"
      end
    end
  end

  describe "steps" do
    test "entrypoint, display and viewer print one ok line each" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {"ok entrypoint release (1000:1000)" <> _, 0} = run(ctx, ["entrypoint", "release"])
      assert {"ok display release (1000:1000)" <> _, 0} = run(ctx, ["display", "release"])
      assert {"ok viewer release (1000:1000)" <> _, 0} = run(ctx, ["viewer", "release"])
    end

    test "browsers reports one line per browser" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {out, 0} = run(ctx, ["browsers", "release"])
      lines = String.split(out, "\n", trim: true)
      assert lines == ["ok browsers chromium", "ok browsers firefox", "ok browsers webkit"]
    end

    test "a failing browser makes the step fail with FAIL <step>: <cause>" do
      ctx =
        setup_env(
          exec_rc: 1,
          browser_out:
            "ok browsers chromium\nFAIL browsers firefox: launch failed\nok browsers webkit"
        )

      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {out, 1} = run(ctx, ["browsers", "release"])
      assert out =~ "FAIL browsers firefox: launch failed"
    end

    test "display and viewer failures print FAIL <step>: <cause>" do
      ctx = setup_env(exec_rc: 1)
      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {out, 1} = run(ctx, ["display", "release"])
      assert out =~ ~r/^FAIL display release \(1000:1000\): /m
      assert {out, 1} = run(ctx, ["viewer", "release"])
      assert out =~ ~r/^FAIL viewer release \(1000:1000\): /m
    end

    test "entrypoint fails at once when the container exited, with the exit code" do
      ctx = setup_env(status: "exited 3", exec_rc: 1)
      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {out, 1} = run(ctx, ["entrypoint", "release"])
      assert out =~ "FAIL entrypoint release (1000:1000): container exited (exited 3)"
      assert out =~ "log line"
    end

    test "a step before start fails clearly" do
      ctx = setup_env()
      assert {out, 1} = run(ctx, ["display", "release"])
      assert out =~ "FAIL display release (1000:1000): no container recorded"
    end
  end

  describe "prepare and stop" do
    test "prepare dev runs the image identity command and reports ok" do
      ctx = setup_env()
      assert {out, 0} = run(ctx, ["prepare", "dev", "autonomous-dev:ci"])
      assert out =~ "ok prepare dev"
      assert Enum.any?(argvs(ctx), &(&1 =~ ~r/^run --rm .* autonomous-dev:ci identity$/))
    end

    test "stop always exits 0 and removes the container" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {out, 0} = run(ctx, ["stop", "release"])
      assert out =~ "ok stop release"
      assert Enum.any?(argvs(ctx), &(&1 == "rm -f autonomous-ci-release"))
    end

    test "stop without a running container still exits 0" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["stop", "dev"])
    end
  end

  describe "fixture kind (feature 056)" do
    @fixture_dir Path.expand("../fixtures/ci_target", __DIR__)

    defp image_py(ctx, opts) do
      rc = Keyword.get(opts, :rc, 0)
      argv = Path.join(ctx.base, "image_py_argv.log")
      path = Path.join(ctx.base, "target_image_stub.py")

      File.write!(path, """
      import sys
      open(#{inspect(argv)}, "a").write(" ".join(sys.argv[1:]) + "\\n")
      sys.stderr.write("step 3/9 capability: web\\n")
      if #{rc} == 0:
          print("autonomous-target-ci:abcd1234abcd1234")
      sys.exit(#{rc})
      """)

      {path, argv}
    end

    defp build_fixture(ctx, opts \\ []) do
      {py, argv} = image_py(ctx, opts)

      {run(ctx, ["build", "fixture", @fixture_dir, "autonomous-release:ci"], [
         {"AUTONOMOUS_CHECK_TARGET_IMAGE_PY", py},
         {"GITHUB_RUN_ID", "77"},
         {"GITHUB_RUN_ATTEMPT", "2"}
       ]), argv}
    end

    defp state_file(ctx, name),
      do: Path.join([ctx.base, "tmp", "autonomous-runtime-check", "fixture", name])

    defp start_fixture(ctx) do
      assert {{_, 0}, _} = build_fixture(ctx)
      assert {out, 0} = run(ctx, ["start", "fixture"])
      assert out =~ "ok start fixture (1003:1004)"
    end

    test "build ok prints the tag, records image and segment, passes ensure arguments" do
      ctx = setup_env()
      assert {{out, 0}, argv} = build_fixture(ctx)
      assert out =~ "ok build fixture (1003:1004): image autonomous-target-ci:abcd1234abcd1234"
      assert out =~ "step 3/9 capability: web"
      assert File.read!(state_file(ctx, "image")) == "autonomous-target-ci:abcd1234abcd1234\n"
      assert File.read!(state_file(ctx, "segment")) == "ci-fixture-77-2\n"
      line = File.read!(argv)

      assert line =~
               "ensure --repo #{@fixture_dir} --segment ci-fixture-77-2 --base autonomous-release:ci"

      assert line =~ "--state-root #{state_file(ctx, "state")}"
    end

    test "build failure prints FAIL, exit 1, no image recorded" do
      ctx = setup_env()
      assert {{out, 1}, _} = build_fixture(ctx, rc: 84)
      assert out =~ "FAIL build fixture (1003:1004): target image build failed (exit 84)"
      assert out =~ "capability: web"
      refute File.exists?(state_file(ctx, "image"))
      assert File.exists?(state_file(ctx, "segment"))
    end

    test "build usage errors exit 2" do
      ctx = setup_env()
      assert {_, 2} = run(ctx, ["build", "fixture"])
      assert {_, 2} = run(ctx, ["build", "fixture", @fixture_dir])
      assert {_, 2} = run(ctx, ["build", "release", @fixture_dir, "base:ci"])
      empty = Path.join(ctx.base, "empty")
      File.mkdir_p!(empty)
      assert {_, 2} = run(ctx, ["build", "fixture", empty, "base:ci"])
    end

    test "start without a recorded image fails, with an image argument is usage" do
      ctx = setup_env()
      assert {out, 1} = run(ctx, ["start", "fixture"])
      assert out =~ "FAIL start fixture (1003:1004): no fixture image recorded"
      assert {_, 2} = run(ctx, ["start", "fixture", "autonomous-release:ci"])
    end

    test "start uses the recorded tag, release command, network none, identity 1003:1004" do
      ctx = setup_env()
      start_fixture(ctx)
      argv = start_argv(ctx)
      assert argv =~ "--network none"
      assert argv =~ "--user 1003:1004"
      assert argv =~ "-e AUTONOMOUS_SERVICE=release"
      assert argv =~ "-e AUTONOMOUS_DISPLAY_VIEWER=1"
      assert argv =~ "-e AUTONOMOUS_IMAGE=autonomous-target-ci:abcd1234abcd1234"
      assert argv =~ ~r/autonomous-target-ci:abcd1234abcd1234 release$/
      assert argv =~ "--name autonomous-ci-fixture"
    end

    test "entrypoint, browsers, display and viewer accept the fixture kind" do
      ctx = setup_env()
      start_fixture(ctx)
      assert {"ok entrypoint fixture (1003:1004)" <> _, 0} = run(ctx, ["entrypoint", "fixture"])
      assert {"ok browsers chromium" <> _, 0} = run(ctx, ["browsers", "fixture"])
      assert {"ok display fixture (1003:1004)" <> _, 0} = run(ctx, ["display", "fixture"])
      assert {"ok viewer fixture (1003:1004)" <> _, 0} = run(ctx, ["viewer", "fixture"])
    end

    test "AUTONOMOUS_CHECK_ANY_IDENTITY overrides; root, 1000:1000 and non-numeric fail" do
      ctx = setup_env()
      assert {{_, 0}, _} = build_fixture(ctx)

      assert {out, 0} =
               run(ctx, ["start", "fixture"], [{"AUTONOMOUS_CHECK_ANY_IDENTITY", "2001:2002"}])

      assert out =~ "ok start fixture (2001:2002)"

      for id <- ["0:0", "5:0", "1000:1000", "abc:1"] do
        assert {out, 1} = run(ctx, ["start", "fixture"], [{"AUTONOMOUS_CHECK_ANY_IDENTITY", id}])
        assert out =~ "FAIL start fixture"
      end
    end

    test "manager ok names the resolved path" do
      ctx = setup_env()
      start_fixture(ctx)
      assert {out, 0} = run(ctx, ["manager", "fixture", "fixture-tool"])

      assert out =~
               "ok manager fixture (1003:1004): fixture-tool resolved to /opt/toolchain/fixture/bin/fixture-tool"
    end

    test "manager FAIL: not on PATH, not executable, non-zero exit" do
      for {opts, cause} <- [
            {[manager_rc: 10, manager_out: "MISSING"], "fixture-tool not on the session PATH"},
            {[manager_rc: 11, manager_out: "NOTEXEC /x/fixture-tool"],
             "fixture-tool is not executable by 1003:1004"},
            {[manager_rc: 12, manager_out: "EXIT 7 /x/fixture-tool"], "fixture-tool exited 7"}
          ] do
        ctx = setup_env(opts)
        start_fixture(ctx)
        assert {out, 1} = run(ctx, ["manager", "fixture", "fixture-tool"])
        assert out =~ "FAIL manager fixture (1003:1004): #{cause}"
      end
    end

    test "package ok and FAIL when not installed" do
      ctx = setup_env()
      start_fixture(ctx)
      assert {out, 0} = run(ctx, ["package", "fixture", "jq"])
      assert out =~ "ok package fixture (1003:1004): jq is installed"

      ctx = setup_env(dpkg_rc: 1, dpkg_out: "")
      start_fixture(ctx)
      assert {out, 1} = run(ctx, ["package", "fixture", "jq"])
      assert out =~ "FAIL package fixture (1003:1004): jq is not installed"
    end

    test "docker prints one ok line per component" do
      ctx = setup_env()
      start_fixture(ctx)
      assert {out, 0} = run(ctx, ["docker", "fixture"])
      assert out =~ "ok docker fixture (1003:1004): docker Docker version 27.3.1"
      assert out =~ "ok docker fixture (1003:1004): compose Docker Compose version v2.29.7"
      assert out =~ "ok docker fixture (1003:1004): buildx github.com/docker/buildx v0.17.1"
    end

    test "docker FAIL names the failing component" do
      ctx = setup_env(docker_failing: "buildx")
      start_fixture(ctx)
      assert {out, 1} = run(ctx, ["docker", "fixture"])
      assert out =~ "FAIL docker fixture (1003:1004): buildx: "
      assert out =~ "ok docker fixture (1003:1004): docker "
    end

    test "manager, package and docker usage errors exit 2" do
      ctx = setup_env()
      assert {_, 2} = run(ctx, ["manager", "release", "fixture-tool"])
      assert {_, 2} = run(ctx, ["manager", "fixture"])
      assert {_, 2} = run(ctx, ["manager", "fixture", "a b"])
      assert {_, 2} = run(ctx, ["manager", "fixture", "x;rm"])
      assert {_, 2} = run(ctx, ["package", "dev", "jq"])
      assert {_, 2} = run(ctx, ["package", "fixture"])
      assert {_, 2} = run(ctx, ["package", "fixture", "jq", "extra"])
      assert {_, 2} = run(ctx, ["docker", "release"])
      assert {_, 2} = run(ctx, ["docker", "fixture", "extra"])
    end

    test "stop with no state exits 0" do
      ctx = setup_env()
      assert {out, 0} = run(ctx, ["stop", "fixture"])
      assert out =~ "ok stop fixture"
    end

    test "stop removes the container, the segment's images and the state" do
      ctx = setup_env()
      start_fixture(ctx)
      assert {_, 0} = run(ctx, ["stop", "fixture"])
      assert Enum.any?(argvs(ctx), &(&1 == "rm -f autonomous-ci-fixture"))
      refute File.exists?(state_file(ctx, "image"))
    end

    test "no fixture run uses forbidden docker arguments" do
      ctx = setup_env()
      start_fixture(ctx)

      for sub <- [
            ["manager", "fixture", "fixture-tool"],
            ["package", "fixture", "jq"],
            ["docker", "fixture"]
          ],
          do: run(ctx, sub)

      run(ctx, ["stop", "fixture"])
      log = argvs(ctx)
      refute Enum.any?(log, &(&1 =~ ~r/^(push|tag|login)\b/))
      refute Enum.any?(log, &(&1 =~ "--privileged"))

      refute Enum.any?(
               log,
               &(&1 =~
                   ~r/docker\.sock|\.claude|\.ssh|GH_TOKEN|GITHUB_TOKEN|SSH_AUTH_SOCK|ANTHROPIC_|CLAUDE_CODE_OAUTH_TOKEN/)
             )

      assert start_argv(ctx) =~ "--network none"
      refute Enum.any?(log, &(&1 =~ "--network" and not (&1 =~ "--network none")))
    end

    test "build argv carries no registry reference" do
      ctx = setup_env()
      assert {{_, 0}, argv} = build_fixture(ctx)
      refute File.read!(argv) =~ ~r/ghcr\.io|--push|registry/
    end
  end

  describe "minimal (feature 057)" do
    defp minimal_lines(out), do: String.split(out, "\n", trim: true)

    test "release: all groups ok, eight lines in contract order, exit 0" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {out, 0} = run(ctx, ["minimal", "release"])
      lines = minimal_lines(out)
      assert length(lines) == 8

      for {line, group} <- Enum.zip(lines, @minimal_groups) do
        assert line =~ "ok minimal release (1000:1000): #{group} "
      end
    end

    test "a found container client fails that group, the others still print" do
      ctx =
        setup_env(
          minimal_out:
            String.replace(
              @minimal_ok,
              "container-client ok none",
              "container-client FAIL found: /usr/bin/docker"
            )
        )

      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {out, 1} = run(ctx, ["minimal", "release"])

      assert out =~
               "FAIL minimal release (1000:1000): container-client found: /usr/bin/docker"

      assert length(minimal_lines(out)) == 8
      assert out =~ "ok minimal release (1000:1000): present "
    end

    test "a capability variable in the image config fails the env group" do
      ctx = setup_env(status: "running 0\nPLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright")
      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {out, 1} = run(ctx, ["minimal", "release"])
      assert out =~ "FAIL minimal release (1000:1000): env set: PLAYWRIGHT_BROWSERS_PATH"
    end

    test "a missing group result and missing base tools fail" do
      ctx = setup_env(minimal_out: "present FAIL missing: gh")
      assert {_, 0} = run(ctx, ["start", "release", "autonomous-release:ci"])
      assert {out, 1} = run(ctx, ["minimal", "release"])
      assert out =~ "FAIL minimal release (1000:1000): present missing: gh"
      assert out =~ "FAIL minimal release (1000:1000): browsers no result from the probe"
    end

    test "release-any carries the 1003:1004 label" do
      ctx = setup_env()
      assert {_, 0} = run(ctx, ["start", "release-any", "autonomous-release:ci"])
      assert {out, 0} = run(ctx, ["minimal", "release-any"])
      assert out =~ "ok minimal release-any (1003:1004): browsers none"
    end

    test "other kinds and a missing kind are usage errors" do
      ctx = setup_env()
      assert {_, 2} = run(ctx, ["minimal", "dev"])
      assert {_, 2} = run(ctx, ["minimal", "fixture"])
      assert {_, 2} = run(ctx, ["minimal"])
      assert {_, 2} = run(ctx, ["minimal", "release", "extra"])
    end

    test "no container recorded fails clearly" do
      ctx = setup_env()
      assert {out, 1} = run(ctx, ["minimal", "release"])
      assert out =~ "FAIL minimal release (1000:1000): no container recorded"
    end
  end

  test "an unknown subcommand is a usage error" do
    ctx = setup_env()
    assert {_, 2} = run(ctx, ["bogus"])
  end
end
