defmodule Autonomous.EngineIdentityCliTest do
  @moduledoc "Runs the real `scripts/engine-identity.sh` against stub tools (feature 050, contracts/image-identity.md)."
  use ExUnit.Case, async: true

  @script Path.expand("../../scripts/engine-identity.sh", __DIR__)
  @tools ~w(id deluser delgroup getent addgroup adduser mkdir chown su-exec)

  defp setup_env(opts \\ []) do
    base = Path.join(System.tmp_dir!(), "engine_identity_#{System.unique_integer([:positive])}")
    bin = Path.join(base, "bin")
    etc = Path.join(base, "etc")
    run = Path.join(base, "run")
    home = Path.join(base, "home")
    storage = Path.join(home, ".local/share/docker")
    log = Path.join(base, "calls.log")

    for d <- [bin, etc, run, storage], do: File.mkdir_p!(d)
    File.write!(log, "")
    on_exit(fn -> File.rm_rf!(base) end)

    for tool <- @tools do
      body =
        case tool do
          "id" -> ~s(echo "id $*" >> "$LOG"\necho 1000\n)
          "getent" -> ~s(echo "getent $*" >> "$LOG"\nexit 2\n)
          "mkdir" -> ~s(echo "mkdir $*" >> "$LOG"\nexec /bin/mkdir "$@"\n)
          t -> ~s(echo "#{t} $*" >> "$LOG"\n)
        end

      path = Path.join(bin, tool)
      File.write!(path, "#!/bin/sh\n" <> body)
      File.chmod!(path, 0o755)
    end

    if opts[:storage_files], do: File.write!(Path.join(storage, "keep"), "x")

    %{base: base, bin: bin, etc: etc, run: run, home: home, log: log}
  end

  defp run(ctx, uid, gid, args \\ ["dockerd", "--host=tcp://0.0.0.0:2375"]) do
    env = [
      {"PATH", ctx.bin <> ":/usr/bin:/bin"},
      {"LOG", ctx.log},
      {"ENGINE_IDENTITY_ETC", ctx.etc},
      {"ENGINE_IDENTITY_RUN", ctx.run},
      {"ENGINE_IDENTITY_HOME", ctx.home},
      {"AUTONOMOUS_ENGINE_UID", uid},
      {"AUTONOMOUS_ENGINE_GID", gid}
    ]

    System.cmd("sh", [@script | args], env: env, stderr_to_stdout: true)
  end

  defp calls(ctx), do: ctx.log |> File.read!() |> String.split("\n", trim: true)

  describe "refusals" do
    for {label, uid, gid, why} <- [
          {"unset uid", "", "1004", "not numeric"},
          {"unset gid", "1003", "", "not numeric"},
          {"non-numeric uid", "abc", "1004", "not numeric"},
          {"non-numeric gid", "1003", "1x", "not numeric"},
          {"uid 0", "0", "1004", "must not run as root"},
          {"gid 0", "1003", "0", "must not run as root"}
        ] do
      test "#{label} is refused before any change" do
        ctx = setup_env()
        {out, status} = run(ctx, unquote(uid), unquote(gid))

        assert status == 1
        assert out =~ "engine identity #{unquote(uid)}:#{unquote(gid)} refused: "
        assert out =~ unquote(why)
        assert calls(ctx) == []

        refute File.exists?(Path.join(ctx.etc, "subuid"))
      end
    end
  end

  describe "valid identity" do
    test "runs the contract steps in order and drops to rootless" do
      ctx = setup_env()
      {out, status} = run(ctx, "1003", "1004")
      assert status == 0, out

      lines = calls(ctx)
      idx = fn prefix -> Enum.find_index(lines, &String.starts_with?(&1, prefix)) end

      assert idx.("deluser rootless")
      assert idx.("addgroup -g 1004 rootless")
      assert idx.("adduser -D -h #{ctx.home} -u 1003 -G rootless rootless")
      assert idx.("deluser") < idx.("adduser")

      for f <- ~w(subuid subgid) do
        assert File.read!(Path.join(ctx.etc, f)) =~ "rootless:100000:65536"
      end

      run_dir = Path.join(ctx.run, "1003")
      assert "mkdir -p -m 0700 #{run_dir}" in lines
      assert "chown 1003:1004 #{run_dir}" in lines
      assert idx.("mkdir -p -m 0700") < idx.("chown 1003:1004 #{ctx.home} ")

      assert "chown 1003:1004 #{ctx.home} #{ctx.home}/.local #{ctx.home}/.local/share" in lines
      # empty storage root: chowned (not recursively)
      assert "chown 1003:1004 #{ctx.home}/.local/share/docker" in lines
      refute Enum.any?(lines, &String.contains?(&1, "chown -R"))

      assert List.last(lines) ==
               "su-exec rootless dockerd-entrypoint.sh dockerd --host=tcp://0.0.0.0:2375"
    end

    test "a non-empty storage root keeps its ownership" do
      ctx = setup_env(storage_files: true)
      {out, status} = run(ctx, "1003", "1004")
      assert status == 0, out

      refute Enum.any?(calls(ctx), &(&1 == "chown 1003:1004 #{ctx.home}/.local/share/docker"))
    end

    test "a failing step exits 1 naming the command and never reaches su-exec" do
      ctx = setup_env()

      File.write!(
        Path.join(ctx.bin, "adduser"),
        "#!/bin/sh\necho \"adduser $*\" >> \"$LOG\"\nexit 1\n"
      )

      {out, status} = run(ctx, "1003", "1004")

      assert status == 1
      assert out =~ "engine identity 1003:1004 failed: adduser"
      refute Enum.any?(calls(ctx), &String.starts_with?(&1, "su-exec"))
    end
  end
end
