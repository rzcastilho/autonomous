defmodule Autonomous.ContainerTargetPathStepTest do
  @moduledoc """
  Runs the real `container-entrypoint.sh target-path` step (feature 053, T049/T050,
  contracts/session-path.md § Entrypoint): the target image's manager directories come out
  of `PATH` before any helper runs.
  """
  use ExUnit.Case, async: true

  @entrypoint Path.expand("../../scripts/container-entrypoint.sh", __DIR__)

  setup do
    base = Path.join(System.tmp_dir!(), "target_path_step_#{System.unique_integer([:positive])}")
    shims = Path.join(base, "shims")
    File.mkdir_p!(shims)

    for tool <- ~w(sh id env cat printf getent) do
      case System.find_executable(tool) do
        nil -> :ok
        path -> File.ln_s(path, Path.join(shims, tool))
      end
    end

    on_exit(fn -> File.rm_rf!(base) end)
    {:ok, shims: shims}
  end

  defp strip(ctx, path_prefix, target_path) do
    env =
      [{"PATH", path_prefix <> ctx.shims}] ++
        if(target_path == :unset, do: [], else: [{"AUTONOMOUS_TARGET_PATH", target_path}])

    {out, 0} =
      System.cmd("/bin/sh", ["-c", ~s(exec /bin/sh "$0" target-path), @entrypoint],
        env: env,
        stderr_to_stdout: true
      )

    out
  end

  test "target dirs are removed, later steps see the base PATH", ctx do
    assert strip(ctx, "/t/a:/t/b:", "/t/a:/t/b") == "PATH=#{ctx.shims}\n"
  end

  test "only the first match of each dir goes; the order of the rest is kept", ctx do
    assert strip(ctx, "/t/a:/usr/x:/t/a:/t/b:", "/t/a:/t/b") ==
             "PATH=/usr/x:/t/a:#{ctx.shims}\n"
  end

  test "a target dir that is not in PATH changes nothing", ctx do
    assert strip(ctx, "/usr/x:", "/t/never") == "PATH=/usr/x:#{ctx.shims}\n"
  end

  test "empty AUTONOMOUS_TARGET_PATH leaves PATH unchanged", ctx do
    assert strip(ctx, "/t/a:", "") == "PATH=/t/a:#{ctx.shims}\n"
  end

  test "unset AUTONOMOUS_TARGET_PATH leaves PATH unchanged", ctx do
    assert strip(ctx, "/t/a:", :unset) == "PATH=/t/a:#{ctx.shims}\n"
  end
end
