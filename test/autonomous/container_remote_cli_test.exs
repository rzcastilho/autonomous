defmodule Autonomous.ContainerRemoteCliTest do
  @moduledoc """
  Runs the real `scripts/autonomous` `remote` and `rpc` commands against a stub
  `docker`.

  `remote` is an interactive IEx shell attached to the release node with
  `--remsh`. When its input ends, `IEx.Server` calls `System.halt/1`, which runs
  on the release node and stops it (exit 0), together with any run in flight.
  `remote` therefore refuses to start without a terminal, and `rpc` evaluates a
  single expression with no shell attached.
  """
  use ExUnit.Case, async: true

  alias Autonomous.StubDocker

  @wrapper Path.expand("../../scripts/autonomous", __DIR__)

  defp setup_env(opts \\ []) do
    base = Path.join(System.tmp_dir!(), "remote_cli_#{System.unique_integer([:positive])}")
    home = Path.join(base, "home")
    repo = Path.join(base, "repo")
    File.mkdir_p!(home)
    File.mkdir_p!(repo)
    {_, 0} = System.cmd("git", ["init", "-q", repo])
    on_exit(fn -> File.rm_rf!(base) end)

    docker = StubDocker.install(base, opts)
    %{home: home, repo: repo, docker: docker}
  end

  # System.cmd gives the wrapper no terminal on stdin, like a pipe or a heredoc.
  defp run(ctx, args) do
    env = [
      {"PATH", ctx.docker.bin <> ":" <> System.get_env("PATH")},
      {"HOME", ctx.home},
      {"XDG_CONFIG_HOME", Path.join(ctx.home, ".config")}
    ]

    System.cmd("sh", [@wrapper | args], env: env, stderr_to_stdout: true)
  end

  defp argvs(ctx), do: StubDocker.argvs(ctx.docker)

  describe "remote without a terminal" do
    test "is refused with 2 before any docker call, pointing at rpc" do
      ctx = setup_env(release_running: true)

      assert {out, 2} = run(ctx, ["remote", "--target", ctx.repo])
      assert out =~ "remote needs an interactive terminal"
      assert out =~ "halts the release node"
      assert out =~ "scripts/autonomous rpc --target <repo> '<elixir expression>'"
      assert argvs(ctx) == []
    end
  end

  describe "rpc" do
    test "execs bin/autonomous rpc in the running release, without a tty, with the identity" do
      ctx = setup_env(release_running: true)
      expr = ~s|IO.inspect(Autonomous.status(), label: "status")|

      assert {_out, 0} = run(ctx, ["rpc", "--target", ctx.repo, expr])

      exec = Enum.find(argvs(ctx), &String.contains?(&1, " exec "))

      assert exec ==
               "compose -p autonomous-t-1a2b -f compose.yaml exec -T " <>
                 "-e AUTONOMOUS_INSTANCE_SEGMENT=t-1a2b " <>
                 "-e AUTONOMOUS_NODE_NAME=autonomous_t-1a2b " <>
                 "-e AUTONOMOUS_WORKTREE_ROOT=/home/autonomous/.autonomous/worktrees/t-1a2b " <>
                 "release /app/bin/autonomous rpc " <> expr

      refute Enum.any?(argvs(ctx), &(&1 =~ "/app/bin/autonomous remote"))
    end

    test "with no running release exits 1, naming the start command" do
      ctx = setup_env()
      assert {out, 1} = run(ctx, ["rpc", "--target", ctx.repo, "node()"])
      assert out =~ "no running release for"
      refute Enum.any?(argvs(ctx), &(&1 =~ " exec "))
    end

    test "without an expression is a usage error before any docker call" do
      ctx = setup_env(release_running: true)
      assert {out, 2} = run(ctx, ["rpc", "--target", ctx.repo])
      assert out =~ "usage: scripts/autonomous rpc --target <repo> '<elixir expression>'"
      assert argvs(ctx) == []
    end

    test "a second positional argument is a usage error" do
      ctx = setup_env(release_running: true)
      assert {out, 2} = run(ctx, ["rpc", "--target", ctx.repo, "1", "2"])
      assert out =~ "unexpected argument '2'"
      assert argvs(ctx) == []
    end
  end

  test "other commands still refuse a positional argument" do
    ctx = setup_env()
    assert {out, 2} = run(ctx, ["port", "--target", ctx.repo, "extra"])
    assert out =~ "unexpected argument 'extra'"
    assert argvs(ctx) == []
  end
end
