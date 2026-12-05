defmodule Autonomous.ContainerVolumesCliTest do
  @moduledoc """
  Runs the real `scripts/autonomous` against a stub `docker` (features 041, 058,
  wrapper-cli.md). Volumes are declared as `[[volume]]` entries of the target file.
  """
  use ExUnit.Case, async: true

  alias Autonomous.StubDocker

  @wrapper Path.expand("../../scripts/autonomous", __DIR__)
  @segment "t-1a2b"
  @parent "/var/lib/autonomous/volumes"
  @segment_vols_a "autonomous-#{@segment}_vol-a"
  @segment_vols_b "autonomous-#{@segment}_vol-b"

  defp setup_env(opts \\ []) do
    base = Path.join(System.tmp_dir!(), "vol_cli_#{System.unique_integer([:positive])}")
    home = Path.join(base, "home")
    xdg = Path.join(base, "xdg")
    repo = Path.join(base, "repo")
    File.mkdir_p!(home)
    File.mkdir_p!(xdg)
    File.mkdir_p!(repo)
    {_, 0} = System.cmd("git", ["init", "-q", repo])
    Autonomous.TargetFileCase.seed!(repo)
    on_exit(fn -> File.rm_rf!(base) end)

    docker = StubDocker.install(base, opts)
    %{base: base, home: home, xdg: xdg, repo: repo, docker: docker}
  end

  defp declaration(ctx), do: Path.join(ctx.repo, ".autonomous.toml")

  # Committed, so the start prints no drift warning and outputs stay comparable.
  defp write_declaration(ctx, text) do
    Autonomous.TargetFileCase.write_target_file(ctx.repo, "version = 1\n\n" <> text, commit: true)
  end

  defp overlay_path(ctx),
    do: Path.join([ctx.home, ".autonomous", "volumes", @segment, "applied.compose.json"])

  defp run(ctx, args) do
    env = [
      {"PATH", ctx.docker.bin <> ":" <> System.get_env("PATH")},
      {"HOME", ctx.home},
      {"XDG_CONFIG_HOME", ctx.xdg}
    ]

    System.cmd("sh", [@wrapper | args], env: env, stderr_to_stdout: true)
  end

  defp shell(ctx), do: run(ctx, ["shell", "--target", ctx.repo])

  @one_volume """
  [[volume]]
  name = "cargo-target"
  path = "#{@parent}/cargo-target"
  env = { CARGO_TARGET_DIR = "#{@parent}/cargo-target" }
  """

  describe "start with declared volumes" do
    setup do
      {:ok, setup_env(image_env: ~s(["PATH=/usr/bin","MISE_DATA_DIR=/opt/mise"]))}
    end

    test "creates labelled volumes, provisions once, appends the overlay", ctx do
      write_declaration(ctx, """
      #{@one_volume}
      [[volume]]
      name = "mise-data"
      path = "#{@parent}/mise-data"
      env = { MISE_DATA_DIR = "#{@parent}/mise-data" }
      """)

      assert {out, 0} = shell(ctx)
      calls = StubDocker.calls(ctx.docker)

      for name <- ["cargo-target", "mise-data"] do
        assert calls =~ "volume create"
        assert calls =~ "--label dev.autonomous.kind=user-volume"
        assert calls =~ "--label dev.autonomous.segment=#{@segment}"
        assert calls =~ "--label dev.autonomous.volume=#{name}"
        assert calls =~ "autonomous-#{@segment}_vol-#{name}"
      end

      assert length(Regex.scan(~r/args=run --rm --user 0:0 --entrypoint \/bin\/sh/, calls)) == 1
      assert calls =~ "-v autonomous-t-1a2b_vol-cargo-target:/v/cargo-target"
      assert calls =~ "-v autonomous-t-1a2b_vol-mise-data:/v/mise-data"

      assert File.exists?(overlay_path(ctx))
      assert calls =~ ~r/compose -p autonomous-t-1a2b .*applied\.compose\.json run --rm/

      assert out =~ "autonomous: volumes  #{ctx.repo}/.autonomous.toml"

      assert out =~
               "autonomous: volume cargo-target -> #{@parent}/cargo-target (1 variable, 0 path dirs)"

      assert out =~
               "autonomous: volume mise-data: MISE_DATA_DIR overrides image value /opt/mise with #{@parent}/mise-data"
    end

    test "volume lines come after the summary", ctx do
      write_declaration(ctx, @one_volume)
      assert {out, 0} = shell(ctx)
      {summary, _} = :binary.match(out, "autonomous: console")
      {volumes, _} = :binary.match(out, "autonomous: volumes")
      assert summary < volumes
    end
  end

  describe "volume created by a host declaration (feature 041, FR-012)" do
    test "an existing labelled volume is reused unchanged" do
      dn = "autonomous-#{@segment}_vol-go-cache"

      ctx =
        setup_env(volumes: [dn], labels: %{dn => "user-volume #{@segment} go-cache"})

      write_declaration(ctx, """
      [[volume]]
      name = "go-cache"
      path = "#{@parent}/go-cache"
      """)

      assert {_out, 0} = shell(ctx)
      calls = StubDocker.calls(ctx.docker)

      assert calls =~ "--label dev.autonomous.volume=go-cache #{dn}"
      assert calls =~ "-v #{dn}:/v/go-cache"
      assert length(Regex.scan(~r/args=run --rm --user 0:0 --entrypoint \/bin\/sh/, calls)) == 1
      assert File.exists?(overlay_path(ctx))
    end
  end

  describe "retired host declaration (feature 058, FR-009)" do
    @refusal_tail "nothing was started; fix .autonomous.toml and retry"

    defp host_file(ctx, segment \\ @segment),
      do: Path.join([ctx.xdg, "autonomous", "targets", segment, "volumes.toml"])

    defp put_host_file(ctx, text, segment \\ @segment) do
      path = host_file(ctx, segment)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, text)
      path
    end

    defp no_volume_state_calls(ctx) do
      calls = StubDocker.calls(ctx.docker)
      refute calls =~ ~r/args=volume /
      refute calls =~ ~r/args=build/
      refute calls =~ ~r/args=compose .* up /
      refute calls =~ ~r/args=network/
      refute File.exists?(overlay_path(ctx))
    end

    test "a host file without [[volume]] entries refuses the start" do
      ctx = setup_env()
      hv = put_host_file(ctx, "")
      assert {out, 2} = shell(ctx)

      assert out =~ "autonomous: #{hv}: host volume declarations are retired\n"

      assert out =~
               "autonomous:   move its [[volume]] entries into #{ctx.repo}/.autonomous.toml and delete #{hv}\n"

      assert out =~ "autonomous: #{@refusal_tail}"
      no_volume_state_calls(ctx)
    end

    test "a host file with [[volume]] entries in the target file refuses too" do
      ctx = setup_env()
      put_host_file(ctx, "")
      write_declaration(ctx, @one_volume)
      assert {out, 2} = shell(ctx)
      assert out =~ "host volume declarations are retired"
      no_volume_state_calls(ctx)
    end

    test "console start is refused the same way" do
      ctx = setup_env()
      put_host_file(ctx, "")
      assert {out, 2} = run(ctx, ["console", "--target", ctx.repo])
      assert out =~ "host volume declarations are retired"
      no_volume_state_calls(ctx)
    end

    test "a dangling symlink at the path refuses" do
      ctx = setup_env()
      hv = host_file(ctx)
      File.mkdir_p!(Path.dirname(hv))
      File.ln_s!(Path.join(ctx.base, "missing.toml"), hv)
      assert {out, 2} = shell(ctx)
      assert out =~ "#{hv}: host volume declarations are retired"
      no_volume_state_calls(ctx)
    end

    test "another segment's file is ignored" do
      ctx = setup_env()
      put_host_file(ctx, "", "other-9z9z")
      assert {out, 0} = shell(ctx)
      refute out =~ "retired"
    end

    test "an absent target file still exits 83 first" do
      ctx = setup_env()
      put_host_file(ctx, "")
      File.rm!(declaration(ctx))
      assert {out, 83} = shell(ctx)
      refute out =~ "retired"
    end

    test "volumes --init is refused by name before the target is resolved" do
      ctx = setup_env()

      msg =
        "autonomous: volumes --init is retired; declare [[volume]] entries in .autonomous.toml"

      assert {out, 2} = run(ctx, ["volumes", "--init", "--target", ctx.repo])
      assert out =~ msg
      assert {out, 2} = run(ctx, ["volumes", "--target", ctx.repo, "--init"])
      assert out =~ msg
      assert {out, 2} = run(ctx, ["volumes", "--init"])
      assert out =~ msg
      assert StubDocker.calls(ctx.docker) == ""
    end

    test "--init stays unknown on other commands" do
      ctx = setup_env()
      assert {out, 2} = run(ctx, ["reset-cache", "--init", "--target", ctx.repo])
      assert out =~ "unknown option '--init'"
    end

    test "volumes, reset-cache and stop say nothing about a host file (FR-009a)" do
      ctx = setup_env()
      put_host_file(ctx, "")
      write_declaration(ctx, @one_volume)

      for args <- [["volumes"], ["reset-cache"], ["stop"]] do
        {out, _} = run(ctx, args ++ ["--target", ctx.repo])
        refute out =~ "retired"
        refute out =~ "volumes.toml"
      end
    end

    test "the usage text no longer offers --init" do
      ctx = setup_env()
      {out, _} = run(ctx, ["--help"])
      refute out =~ "--init"
    end
  end

  # The first start builds the target image (feature 053), the second reuses it: only that
  # line differs, so it is taken out of the comparison.
  defp normalize(out) do
    out
    |> String.replace(~r/127\.0\.0\.1:\d+/, "PORT")
    |> String.replace(~r/autonomous: image .*\n/, "")
  end

  describe "start without volumes" do
    test "no [[volume]] entries: no extra docker calls, no overlay, no new output" do
      ctx = setup_env()
      assert {out, 0} = shell(ctx)
      calls = StubDocker.calls(ctx.docker)

      refute calls =~ "volume create"
      refute calls =~ "--user 0:0"
      refute calls =~ "image inspect -f {{json .Config.Env}}"
      refute calls =~ "applied.compose.json"
      refute out =~ "volume"
      refute File.exists?(overlay_path(ctx))
    end

    test "zero-entry file behaves identically" do
      ctx = setup_env()
      baseline = shell(ctx) |> elem(0) |> normalize()
      calls_baseline = StubDocker.calls(ctx.docker) |> String.replace(~r/\d{4,5}/, "N")
      File.rm!(ctx.docker.log)

      write_declaration(ctx, "# nothing declared\n")
      assert {out, 0} = shell(ctx)
      calls = StubDocker.calls(ctx.docker)

      refute calls =~ "volume create"
      refute calls =~ "applied.compose.json"
      assert normalize(out) == baseline
      assert String.replace(calls, ~r/\d{4,5}/, "N") =~ String.slice(calls_baseline, 0, 40)
      refute File.exists?(overlay_path(ctx))
    end
  end

  describe "refusing an invalid [[volume]] table" do
    test "violations exit 2 before anything exists" do
      ctx = setup_env()

      write_declaration(ctx, """
      [[volume]]
      name = "a"
      path = "/workspace/x"
      env = { PATH = "x" }
      """)

      assert {out, 2} = shell(ctx)
      assert out =~ "#{ctx.repo}/.autonomous.toml: 2 problems"
      assert out =~ "volume[1].path: /workspace/x is inside /workspace"
      assert out =~ "volume[1].env.PATH: PATH is reserved"
      assert out =~ "nothing was started; fix .autonomous.toml and retry"

      calls = StubDocker.calls(ctx.docker)
      refute calls =~ "volume create"
      refute calls =~ "args=run"
      refute calls =~ " up "
      refute calls =~ "--user 0:0"
      refute calls =~ "-p autonomous-#{@segment}"
      refute out =~ "autonomous: console"
    end

    test "console start is refused the same way" do
      ctx = setup_env()
      write_declaration(ctx, "[[volume]]\nname = \"Bad\"\npath = \"/x\"\n")
      assert {_, 2} = run(ctx, ["console", "--target", ctx.repo])
      refute StubDocker.calls(ctx.docker) =~ " up "
    end

    test "a malformed file names the file and the parser message" do
      ctx = setup_env()
      write_declaration(ctx, "[[volume]\nname = ")
      assert {out, 2} = shell(ctx)
      assert out =~ ".autonomous.toml: 1 problem"
      assert out =~ "not valid TOML"
      refute StubDocker.calls(ctx.docker) =~ "volume create"
    end
  end

  describe "reset-cache" do
    @dn "autonomous-#{@segment}_vol-"
    @labels "user-volume #{@segment} "
    @two_volumes """
    [[volume]]
    name = "a"
    path = "#{@parent}/a"

    [[volume]]
    name = "b"
    path = "#{@parent}/b"
    """

    defp reset(ctx, extra \\ []), do: run(ctx, ["reset-cache", "--target", ctx.repo | extra])

    defp present_env(extra \\ []) do
      setup_env(
        Keyword.merge(
          [
            volumes: [@dn <> "a", @dn <> "b"],
            labels: %{(@dn <> "a") => @labels <> "a", (@dn <> "b") => @labels <> "b"}
          ],
          extra
        )
      )
    end

    test "removes the named volume only" do
      ctx = present_env()
      write_declaration(ctx, @two_volumes)
      assert {out, 0} = reset(ctx, ["--volume", "a"])
      assert out =~ "autonomous: a removed"
      calls = StubDocker.calls(ctx.docker)
      assert calls =~ "volume rm #{@dn}a"
      refute calls =~ "volume rm #{@dn}b"
    end

    test "--volume=<name> form and removing all when none named" do
      ctx = present_env()
      write_declaration(ctx, @two_volumes)
      assert {out, 0} = reset(ctx, ["--volume=b"])
      assert out =~ "b removed"
      refute out =~ "a removed"

      assert {out, 0} = reset(ctx)
      assert out =~ "a removed"
      assert out =~ "b removed"
    end

    test "any container of the project, even exited, refuses with 75" do
      ctx = present_env(containers: ["autonomous-#{@segment}-console-1"])
      write_declaration(ctx, @two_volumes)
      assert {out, 75} = reset(ctx)
      assert out =~ "autonomous-#{@segment}-console-1"
      assert out =~ "stop it first: scripts/autonomous stop --target "
      refute StubDocker.calls(ctx.docker) =~ "volume rm"
    end

    test "an unknown name exits 2 listing the declared names, nothing removed" do
      ctx = present_env()
      write_declaration(ctx, @two_volumes)
      assert {out, 2} = reset(ctx, ["--volume", "nope"])
      assert out =~ "volume nope is not declared; declared: a, b"
      refute StubDocker.calls(ctx.docker) =~ "volume rm"
    end

    test "an absent volume is reported and exits 0 (idempotent)" do
      ctx = setup_env()
      write_declaration(ctx, @two_volumes)
      assert {out, 0} = reset(ctx)
      assert out =~ "autonomous: a not present"
      assert out =~ "autonomous: b not present"
      refute StubDocker.calls(ctx.docker) =~ "volume rm"
    end

    test "a volume without our labels is never removed" do
      ctx =
        setup_env(volumes: [@dn <> "a"], labels: %{(@dn <> "a") => "  "})

      write_declaration(ctx, @two_volumes)
      assert {out, 1} = reset(ctx, ["--volume", "a"])
      assert out =~ "#{@dn}a"
      assert out =~ "not removed"
      refute StubDocker.calls(ctx.docker) =~ "volume rm"
    end

    test "no target file, or no entries: no declared volumes" do
      ctx = setup_env()
      assert {out, 0} = reset(ctx)
      assert out =~ "no declared volumes"

      File.rm!(declaration(ctx))
      assert {out, 0} = reset(ctx)
      assert out =~ "no declared volumes"
    end

    test "only the [[volume]] table is read: other tables and version are ignored" do
      ctx = present_env()

      File.write!(
        declaration(ctx),
        "version = 9\n[image]\nbogus = 1\n\n" <> @two_volumes
      )

      assert {out, 0} = reset(ctx, ["--volume", "a"])
      assert out =~ "autonomous: a removed"
    end

    test "a volume violation refuses the selection, nothing removed" do
      ctx = present_env()
      write_declaration(ctx, "[[volume]]\nname = \"a\"\npath = \"/workspace/x\"\n")
      assert {out, 2} = reset(ctx)
      assert out =~ "volume[1].path: /workspace/x is inside /workspace"
      refute StubDocker.calls(ctx.docker) =~ "volume rm"
    end

    test "--volume is rejected on other commands" do
      ctx = setup_env()
      assert {out, 2} = run(ctx, ["stop", "--target", ctx.repo, "--volume", "a"])
      assert out =~ "unknown option '--volume'"
    end

    test "another segment's volumes are never matched" do
      ctx =
        setup_env(
          volumes: ["autonomous-other_vol-a"],
          labels: %{"autonomous-other_vol-a" => "user-volume other a"}
        )

      write_declaration(ctx, @two_volumes)
      assert {out, 0} = reset(ctx)
      assert out =~ "a not present"
      refute StubDocker.calls(ctx.docker) =~ "autonomous-other_vol-a"
    end
  end

  describe "stop --purge" do
    test "removes exactly the labelled user volumes of the segment and prints each" do
      ctx = setup_env(ls: [@segment_vols_a, @segment_vols_b])
      assert {out, 0} = run(ctx, ["stop", "--target", ctx.repo, "--purge"])
      calls = StubDocker.calls(ctx.docker)

      assert calls =~
               "volume ls -q --filter label=dev.autonomous.kind=user-volume --filter label=dev.autonomous.segment=#{@segment}"

      assert calls =~ "volume rm #{@segment_vols_a}"
      assert calls =~ "volume rm #{@segment_vols_b}"
      assert out =~ "autonomous: #{@segment_vols_a} removed"
      assert out =~ "autonomous: #{@segment_vols_b} removed"
    end

    test "does not read the target file, even an invalid one" do
      ctx = setup_env(ls: [@segment_vols_a])
      File.write!(declaration(ctx), "not toml [[")
      assert {out, 0} = run(ctx, ["stop", "--target", ctx.repo, "--purge"])
      assert out =~ "autonomous: #{@segment_vols_a} removed"
      refute out =~ "not valid TOML"
    end

    test "plain stop touches no user volume" do
      ctx = setup_env(ls: [@segment_vols_a])
      assert {_, 0} = run(ctx, ["stop", "--target", ctx.repo])
      calls = StubDocker.calls(ctx.docker)
      refute calls =~ "volume ls"
      refute calls =~ "volume rm"
    end
  end

  describe "volumes --target" do
    test "lists declared volumes from the target file with their state" do
      ctx = setup_env(ls: [@segment_vols_a, "autonomous-#{@segment}_vol-old"])
      write_declaration(ctx, "[[volume]]\nname = \"a\"\npath = \"#{@parent}/a\"\n")

      assert {out, 0} = run(ctx, ["volumes", "--target", ctx.repo])
      assert out =~ "autonomous: declaration #{ctx.repo}/.autonomous.toml"
      assert out =~ "autonomous: volume a  #{@parent}/a  present"
      assert out =~ "autonomous: volume old  kept, not declared"
      assert out =~ "declaration valid (1 volume)"
    end

    test "a file without entries says so" do
      ctx = setup_env()
      assert {out, 0} = run(ctx, ["volumes", "--target", ctx.repo])
      assert out =~ "autonomous: no declared volumes"
    end

    test "a violation exits 2 with the target-file block" do
      ctx = setup_env()
      write_declaration(ctx, "[[volume]]\nname = \"Bad\"\npath = \"/x\"\n")
      assert {out, 2} = run(ctx, ["volumes", "--target", ctx.repo])
      assert out =~ "volume[1].name: must be a lowercase slug"
      refute out =~ "--init"
    end
  end
end
