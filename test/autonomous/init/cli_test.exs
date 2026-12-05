defmodule Autonomous.Init.CliTest do
  @moduledoc "Feature 062: `Init.Cli` dispatch for the `publish` attempt."
  use ExUnit.Case, async: false

  alias Autonomous.Init.Cli

  @moduletag :tmp_dir
  @moduletag :capture_log

  defp git!(repo, args) do
    {out, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    String.trim(out)
  end

  setup %{tmp_dir: root} do
    repo = Path.join(root, "target")
    remote = Path.join(root, "remote.git")
    state = Path.join(root, "state")
    File.mkdir_p!(repo)
    File.mkdir_p!(state)
    System.cmd("git", ["init", "-q", "--bare", "-b", "main", remote])
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@example.test"])
    git!(repo, ["config", "user.name", "Tester"])
    File.write!(Path.join(repo, "README.md"), "base\n")
    git!(repo, ["add", "."])
    git!(repo, ["commit", "-q", "-m", "base"])
    git!(repo, ["remote", "add", "origin", remote])
    git!(repo, ["push", "-q", "origin", "main"])
    git!(repo, ["checkout", "-q", "-b", "autonomous-init"])
    File.write!(Path.join(repo, ".autonomous.toml"), "version = 1\n")
    git!(repo, ["add", "."])
    git!(repo, ["commit", "-q", "-m", "init"])
    git!(repo, ["checkout", "-q", "main"])

    File.write!(
      Path.join(state, "prepare.json"),
      Jason.encode!(%{
        "repo" => repo,
        "remote" => "origin",
        "base" => "main",
        "branch" => "autonomous-init",
        "worktree" => Path.join(root, "wt")
      })
    )

    File.write!(Path.join(state, "pr-body.md"), "body\n")

    Application.put_env(:autonomous, :init_gh, fn _args, _opts ->
      {"https://github.com/o/r/pull/1\n", 0}
    end)

    on_exit(fn -> Application.delete_env(:autonomous, :init_gh) end)
    %{state: state}
  end

  test "attempt :publish dispatches to Init.Publish and starts no session runtime", ctx do
    assert 0 = Cli.run(%{attempt: :publish, state_dir: ctx.state})
    assert Process.whereis(Autonomous.Init.Runtime) == nil
    assert File.regular?(Path.join(ctx.state, "publish.json"))
  end

  test "a failed publish exits 91", ctx do
    File.rm!(Path.join(ctx.state, "pr-body.md"))
    assert 91 = Cli.run(%{attempt: :publish, state_dir: ctx.state})
  end

  describe "read_input/1 harness and model (066)" do
    setup do
      identity = Autonomous.Instance.current()
      dir = Path.join([Autonomous.Config.autonomous_root(), "init", identity.segment, "h-m"])
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)
      %{dir: dir}
    end

    defp env(dir, extra),
      do: Map.merge(%{"AUTONOMOUS_INIT_STATE" => dir, "AUTONOMOUS_INIT_ATTEMPT" => "1"}, extra)

    test "unset: nothing is passed down (the built-in harness and its init model)", %{dir: dir} do
      assert {:ok, %{harness: nil, model: nil}} = Cli.read_input(env(dir, %{}))
    end

    test "both set and accepted", %{dir: dir} do
      assert {:ok, %{harness: "stub", model: "fast"}} =
               Cli.read_input(
                 env(dir, %{
                   "AUTONOMOUS_INIT_HARNESS" => "stub",
                   "AUTONOMOUS_INIT_MODEL" => "fast"
                 })
               )
    end

    test "a model alone is checked against the built-in harness", %{dir: dir} do
      assert {:ok, %{harness: nil, model: "sonnet"}} =
               Cli.read_input(env(dir, %{"AUTONOMOUS_INIT_MODEL" => "sonnet"}))

      assert {:error, msg} = Cli.read_input(env(dir, %{"AUTONOMOUS_INIT_MODEL" => "fast"}))
      assert msg =~ "AUTONOMOUS_INIT_MODEL fast is not accepted by harness claude"
    end

    test "an unknown harness or a model the harness rejects is refused (exit 2)", %{dir: dir} do
      assert {:error, msg} = Cli.read_input(env(dir, %{"AUTONOMOUS_INIT_HARNESS" => "nope"}))
      assert msg =~ "AUTONOMOUS_INIT_HARNESS nope is not one of claude, stub"

      assert {:error, msg} =
               Cli.read_input(
                 env(dir, %{
                   "AUTONOMOUS_INIT_HARNESS" => "stub",
                   "AUTONOMOUS_INIT_MODEL" => "opus"
                 })
               )

      assert msg =~
               "is not accepted by harness stub (one of fast, deep or matching stub-[a-z0-9-]+)"
    end
  end

  describe "pre-session refusals (062)" do
    import ExUnit.CaptureIO

    setup %{tmp_dir: root} do
      remote = Path.join(root, "remote.git")
      # The attempt-1 run needs the identity of the target and the segment under the state root.
      identity = Autonomous.Instance.current()
      dir = Path.join([Autonomous.Config.autonomous_root(), "init", identity.segment, "s-r"])
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      prior = Application.fetch_env!(:autonomous, :publish_facts)

      Application.put_env(:autonomous, :publish_facts, %{
        agent: :none,
        token?: true,
        login: :present,
        remote_scheme: :other
      })

      on_exit(fn -> Application.put_env(:autonomous, :publish_facts, prior) end)
      %{remote: remote, dir: dir, identity: identity}
    end

    defp attempt1(ctx),
      do: %{
        attempt: 1,
        repo: ctx.identity.repo,
        segment: ctx.identity.segment,
        state_dir: ctx.dir,
        autonomous_root: Autonomous.Config.autonomous_root()
      }

    test "a credential refusal exits 90, one prefixed line per problem plus the closing line",
         ctx do
      Application.put_env(:autonomous, :publish_facts, %{
        agent: :none,
        token?: false,
        login: :absent,
        remote_scheme: :ssh
      })

      err = capture_io(:stderr, fn -> assert 90 = Cli.run(attempt1(ctx)) end)
      lines = String.split(err, "\n", trim: true)
      assert Enum.all?(lines, &String.starts_with?(&1, "autonomous: "))
      assert length(lines) == 3

      assert List.last(lines) =~
               "init needs both credentials to open its pull request; nothing was started"

      refute File.exists?(Path.join(ctx.dir, "prepare.json"))
    end

    test "an open pull request maps to 92" do
      assert Cli.__exit_code__({:init_pr_open, ["https://github.com/o/r/pull/7"]}) == 92
    end

    test "lookup failures map to 88, a remote branch leftover to 87" do
      assert Cli.__exit_code__({:init_lookup_failed, "origin", :pull_request, "x"}) == 88
      assert Cli.__exit_code__({:init_lookup_failed, "origin", :remote_branch, "x"}) == 88

      assert Cli.__exit_code__(
               {:init_leftover, :remote_branch,
                %{ref: "origin/autonomous-init", remote: "origin", repo: "/r", base: "main"}}
             ) == 87
    end
  end

  describe "read_input/1" do
    test "publish is a valid attempt; anything else is refused" do
      identity = Autonomous.Instance.current()
      dir = Path.join([Autonomous.Config.autonomous_root(), "init", identity.segment, "s-t"])
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      assert {:ok, %{attempt: :publish}} =
               Cli.read_input(%{
                 "AUTONOMOUS_INIT_STATE" => dir,
                 "AUTONOMOUS_INIT_ATTEMPT" => "publish"
               })

      assert {:ok, %{attempt: 2}} =
               Cli.read_input(%{"AUTONOMOUS_INIT_STATE" => dir, "AUTONOMOUS_INIT_ATTEMPT" => "2"})

      assert {:error, msg} =
               Cli.read_input(%{"AUTONOMOUS_INIT_STATE" => dir, "AUTONOMOUS_INIT_ATTEMPT" => "3"})

      assert msg =~ "AUTONOMOUS_INIT_ATTEMPT"
    end
  end
end
