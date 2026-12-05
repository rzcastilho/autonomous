defmodule Autonomous.ContainerBuildOptionsTest do
  @moduledoc "Runs the real `scripts/autonomous build` against a stub `docker` (feature 037, build-options.md)."
  use ExUnit.Case, async: true

  @wrapper Path.expand("../../scripts/autonomous", __DIR__)

  setup do
    base = Path.join(System.tmp_dir!(), "build_opts_#{System.unique_integer([:positive])}")
    bin = Path.join(base, "bin")
    home = Path.join(base, "home")
    log = Path.join(base, "docker.log")
    File.mkdir_p!(bin)
    File.mkdir_p!(home)

    stub = Path.join(bin, "docker")

    File.write!(stub, """
    #!/bin/sh
    if [ "$1 $2 $3" = "compose version --short" ]; then echo 2.30.0; exit 0; fi
    echo "args=$*" >> "#{log}"
    exit 0
    """)

    File.chmod!(stub, 0o755)
    on_exit(fn -> File.rm_rf!(base) end)
    {:ok, bin: bin, home: home, log: log}
  end

  defp run(ctx, args, extra_env \\ []) do
    env =
      [
        {"PATH", ctx.bin <> ":" <> System.get_env("PATH")},
        {"HOME", ctx.home}
      ] ++ extra_env

    System.cmd("sh", [@wrapper | args], env: env, stderr_to_stdout: true)
  end

  defp calls(ctx), do: if(File.exists?(ctx.log), do: File.read!(ctx.log), else: "")

  @flag_keys [
    {"--web", "image.capabilities.web"},
    {"--desktop", "image.capabilities.desktop"},
    {"--android", "image.capabilities.android"},
    {"--docker", "image.capabilities.docker"},
    {"--apt", "image.apt"}
  ]

  defp retired_line(flags, keys) do
    "autonomous: retired option(s) #{Enum.join(flags, ", ")}: declare #{Enum.join(keys, ", ")} " <>
      "in .autonomous.toml instead; nothing was started"
  end

  describe "build options are retired (feature 064)" do
    test "each flag is refused on build, shell, console and release, with and without --published",
         ctx do
      for cmd <- ~w(build shell console release),
          {flag, key} <- @flag_keys do
        args =
          if flag == "--apt", do: [flag, "pkg-config"], else: [flag]

        base = if cmd == "build", do: [cmd], else: [cmd, "--target", "/tmp/x"]

        runs =
          if cmd == "release",
            do: [base ++ args, base ++ ["--published", "edge"] ++ args],
            else: [base ++ args]

        for argv <- runs do
          assert {out, 2} = run(ctx, argv)
          assert out =~ retired_line([flag], [key]), "#{inspect(argv)}: #{out}"
          assert calls(ctx) == ""
        end
      end
    end

    test "--apt=value, repeated --apt and a trailing --apt are refused by name", ctx do
      for argv <- [
            ["build", "--apt=pkg-config"],
            ["build", "--apt", "a", "--apt", "b"],
            ["build", "--apt"],
            ["build", "--apt", "pkg-config ; rm -rf /"]
          ] do
        assert {out, 2} = run(ctx, argv)
        assert out =~ retired_line(["--apt"], ["image.apt"])
        refute out =~ "invalid package name"
        assert calls(ctx) == ""
      end
    end

    test "several flags name every key once, in argv order", ctx do
      assert {out, 2} = run(ctx, ["build", "--web", "--apt", "libpq-dev", "--web", "--docker"])

      assert out =~
               retired_line(
                 ["--web", "--apt", "--docker"],
                 ["image.capabilities.web", "image.apt", "image.capabilities.docker"]
               )

      assert calls(ctx) == ""
    end

    test "--published with a retired flag is exit 2, not 79", ctx do
      assert {out, 2} =
               run(ctx, ["release", "--target", "/tmp/x", "--published", "edge", "--android"])

      assert out =~ retired_line(["--android"], ["image.capabilities.android"])
      assert calls(ctx) == ""
    end

    test "an unknown option after a retired flag gets the retired message, before it the usage error",
         ctx do
      assert {out, 2} = run(ctx, ["build", "--web", "--bogus"])
      assert out =~ retired_line(["--web"], ["image.capabilities.web"])
      refute out =~ "unknown option"

      assert {out, 2} = run(ctx, ["build", "--bogus", "--web"])
      assert out =~ "unknown option '--bogus'"
      refute out =~ "retired option"
      assert calls(ctx) == ""
    end

    test "other commands keep the unknown-option error", ctx do
      for argv <- [
            ["stop", "--web"],
            ["stop", "--apt", "x"],
            ["port", "--docker"],
            ["remote", "--android"]
          ] do
        assert {out, 2} = run(ctx, argv)
        assert out =~ "unknown option"
        refute out =~ "retired option"
        assert calls(ctx) == ""
      end
    end

    test "PLAYWRIGHT_VERSION is refused by build, naming the file key", ctx do
      assert {out, 2} = run(ctx, ["build"], [{"PLAYWRIGHT_VERSION", "1.49.1"}])

      assert out =~
               "autonomous: PLAYWRIGHT_VERSION is retired: declare image.capabilities.web = " <>
                 ~s|{ playwright = "X.Y.Z" } in .autonomous.toml instead; nothing was built|

      assert calls(ctx) == ""
    end

    test "the flag refusal is reported before the Playwright one", ctx do
      assert {out, 2} = run(ctx, ["build", "--web"], [{"PLAYWRIGHT_VERSION", "1.49.1"}])
      assert out =~ "retired option(s) --web"
      refute out =~ "PLAYWRIGHT_VERSION"
    end

    test "an empty or unset PLAYWRIGHT_VERSION is not refused", ctx do
      assert {_, 0} = run(ctx, ["build"], [{"PLAYWRIGHT_VERSION", ""}])
      assert {_, 0} = run(ctx, ["build"])
    end

    test "build runs only the dev (and release) services, without retired build inputs", ctx do
      assert {_, 0} = run(ctx, ["build"])
      log = calls(ctx)
      assert log =~ "compose -p autonomous-bootstrap -f compose.yaml build dev"
      refute log =~ "engine"
      refute log =~ "WITH_"

      File.rm!(ctx.log)
      assert {_, 0} = run(ctx, ["build", "--release"])
      assert calls(ctx) =~ "build dev release"
    end

    test "usage lists none of the retired options", ctx do
      assert {out, 2} = run(ctx, ["help"])

      for {flag, _} <- @flag_keys, do: refute(out =~ ~r/^\s+#{flag}\b/m)
      assert out =~ "image.capabilities.desktop"
    end
  end

  describe "--agent-root is retired (feature 063)" do
    @message "autonomous: --agent-root is retired: declare system packages in .autonomous.toml (image.apt) or install steps (image.setup), then restart"

    test "every command refuses it with exit 2, the file-key message and no docker call", ctx do
      for args <- [
            ["build", "--agent-root"],
            ["build", "--release", "--agent-root"],
            ["shell", "--target", "/tmp/x", "--agent-root"],
            ["console", "--target", "/tmp/x", "--agent-root"],
            ["release", "--target", "/tmp/x", "--agent-root"],
            ["release", "--target", "/tmp/x", "--published", "edge", "--agent-root"],
            ["init", "--target", "/tmp/x", "--agent-root"],
            ["stop", "--agent-root"]
          ] do
        assert {out, 2} = run(ctx, args)
        assert out =~ @message
        refute out =~ "unknown option"
        assert calls(ctx) == ""
      end
    end

    test "an earlier invalid option keeps its own error", ctx do
      assert {out, 2} = run(ctx, ["stop", "--bogus", "--agent-root"])
      assert out =~ "unknown option '--bogus'"
      refute out =~ "retired option"
    end

    test "the usage no longer lists it", ctx do
      assert {out, 2} = run(ctx, ["help"])
      refute out =~ "--agent-root"
    end

    test "Dockerfile and compose.yaml carry no agent-root build input (SC-004)" do
      for file <- ~w(Dockerfile compose.yaml) do
        text = File.read!(Path.expand("../../" <> file, __DIR__))

        for needle <- ~w(WITH_AGENT_ROOT sudoers.d 99autonomous-no-remove) do
          refute text =~ needle, "#{file} still mentions #{needle}"
        end
      end
    end
  end
end
