defmodule Autonomous.ContainerInitSessionStepTest do
  @moduledoc """
  Runs the real `container-entrypoint.sh init-session` (feature 061) in the release shape against a
  stub release binary: the pre-VM steps run in order, no instance lock, owner record or cookie
  appears, and bad inputs exit 2 before any work.
  """
  use ExUnit.Case, async: true

  @entrypoint Path.expand("../../scripts/container-entrypoint.sh", __DIR__)

  setup do
    base = Path.join(System.tmp_dir!(), "init_session_step_#{System.unique_integer([:positive])}")
    home = Path.join(base, "home")
    repo = Path.join(base, "repo")
    root = Path.join(base, "root")
    state = Path.join(root, "init/t-1a2b/20261125T120000Z")
    bin = Path.join(base, "bin")
    for dir <- [home, repo, state, bin], do: File.mkdir_p!(dir)

    {py, 0} = System.cmd("python3", ["-c", "import sys; print(sys.executable)"])
    File.ln_s!(String.trim(py), Path.join(bin, "python3"))

    # The entrypoint's `acp_adapter` step (065) requires the adapter on PATH and a version.
    acp = Path.join(bin, "claude-agent-acp")
    File.write!(acp, "#!/bin/sh\necho 0.70.0\n")
    File.chmod!(acp, 0o755)

    # Stub release binary: `eval 'Autonomous.Instance.print_env()'` prints the identity;
    # `eval 'Autonomous.Init.Cli.main()'` records that it ran, with its inputs.
    log = Path.join(base, "release.log")
    release = Path.join(base, "autonomous-release")

    File.write!(release, """
    #!/bin/sh
    case "$2" in
      *print_env*)
        echo "AUTONOMOUS_INSTANCE_SEGMENT=t-1a2b"
        echo "AUTONOMOUS_NODE_NAME=autonomous_t-1a2b@autonomous"
        echo "AUTONOMOUS_INSTANCE_LOCK=#{root}/instances/t-1a2b/instance.lock"
        echo "AUTONOMOUS_COOKIE_PATH=#{root}/instances/t-1a2b/cookie"
        echo "AUTONOMOUS_WORKTREE_ROOT=#{root}/worktrees/t-1a2b"
        ;;
      *Init.Cli.main*)
        echo "$1 $2 state=$AUTONOMOUS_INIT_STATE attempt=$AUTONOMOUS_INIT_ATTEMPT" >> "#{log}"
        exit 0 ;;
    esac
    """)

    File.chmod!(release, 0o755)
    on_exit(fn -> File.rm_rf!(base) end)

    %{
      base: base,
      home: home,
      repo: repo,
      root: root,
      state: state,
      bin: bin,
      release: release,
      log: log
    }
  end

  defp run(ctx, shape \\ "init-session", overrides \\ %{}) do
    env =
      %{
        "HOME" => ctx.home,
        "PATH" => ctx.bin <> ":" <> System.get_env("PATH"),
        "AUTONOMOUS_RELEASE_BIN" => ctx.release,
        "AUTONOMOUS_REPO" => ctx.repo,
        "AUTONOMOUS_ROOT" => ctx.root,
        "AUTONOMOUS_INIT_STATE" => ctx.state,
        "AUTONOMOUS_INIT_ATTEMPT" => "1",
        "AUTONOMOUS_CLI_CONFIG_SEED" => Path.join(ctx.home, "no-seed.json")
      }
      |> Map.merge(overrides)
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)

    System.cmd("sh", [@entrypoint, shape], env: env, stderr_to_stdout: true)
  end

  test "release shape: runs the pre-VM steps in order, then evaluates Init.Cli.main/0", ctx do
    {out, code} = run(ctx)
    assert code == 0, out

    assert File.read!(ctx.log) =~ "eval Autonomous.Init.Cli.main() state=#{ctx.state} attempt=1"

    # publishing report first, then the workspace trust step
    assert {pub, _} = :binary.match(out, "publishing:")
    assert {trust, _} = :binary.match(out, "trusted ")
    assert pub < trust

    # trust step ran: the container-private CLI config exists
    assert File.exists?(Path.join(ctx.home, ".claude.json"))
  end

  test "takes no instance lock and writes no owner record or cookie", ctx do
    {out, 0} = run(ctx)
    assert out =~ ~r/./
    refute File.exists?(Path.join(ctx.root, "instances"))
    refute out =~ "serving"
    refute out =~ "virtual display"
  end

  test "attempt 2 is accepted", ctx do
    assert {_, 0} = run(ctx, "init-session", %{"AUTONOMOUS_INIT_ATTEMPT" => "2"})
    assert File.read!(ctx.log) =~ "attempt=2"
  end

  test "attempt publish is accepted (062)", ctx do
    assert {_, 0} = run(ctx, "init-session", %{"AUTONOMOUS_INIT_ATTEMPT" => "publish"})
    assert File.read!(ctx.log) =~ "attempt=publish"
  end

  test "other attempt values still exit 2 (062)", ctx do
    for bad <- ["Publish", "3", "", "publish "] do
      assert {out, 2} = run(ctx, "init-session", %{"AUTONOMOUS_INIT_ATTEMPT" => bad})
      assert out =~ "AUTONOMOUS_INIT_ATTEMPT"
    end
  end

  for {name, override} <- [
        {"missing state", %{"AUTONOMOUS_INIT_STATE" => nil}},
        {"relative state", %{"AUTONOMOUS_INIT_STATE" => "state"}},
        {"state that is not a directory", %{"AUTONOMOUS_INIT_STATE" => "/nonexistent/dir"}},
        {"missing attempt", %{"AUTONOMOUS_INIT_ATTEMPT" => nil}},
        {"attempt 3", %{"AUTONOMOUS_INIT_ATTEMPT" => "3"}}
      ] do
    test "#{name} exits 2 before any work", ctx do
      assert {out, 2} = run(ctx, "init-session", unquote(Macro.escape(override)))
      refute File.exists?(ctx.log)
      refute File.exists?(Path.join(ctx.home, ".claude.json"))
      assert out =~ "AUTONOMOUS_INIT_"
    end
  end
end
