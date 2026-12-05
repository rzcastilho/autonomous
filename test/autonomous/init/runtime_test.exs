defmodule Autonomous.Init.RuntimeTest do
  use ExUnit.Case, async: true

  # `init` runs without the `:autonomous` application, so the suite (which starts it) cannot see
  # a missing dependency application. A `--no-start` subprocess reproduces the container run.
  @moduletag :tmp_dir

  test "boot/0 starts the session stack with no application started" do
    script = """
    {:ok, pid} = Autonomous.Init.Runtime.boot()
    true = is_pid(pid)
    # The recorder broadcasts on this bus; it must answer.
    :ok = Phoenix.PubSub.subscribe(Autonomous.PubSub, "init-runtime-test")
    :ok = Phoenix.PubSub.broadcast(Autonomous.PubSub, "init-runtime-test", :ping)
    receive do
      :ping -> IO.puts("BOOT_OK")
    after
      2_000 -> System.halt(3)
    end
    """

    {out, status} =
      System.cmd("mix", ["run", "--no-start", "-e", script],
        env: [{"MIX_ENV", "test"}],
        stderr_to_stdout: true
      )

    assert status == 0, out
    assert out =~ "BOOT_OK"
  end
end
