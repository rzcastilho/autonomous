defmodule Autonomous.VolumesPyTest do
  @moduledoc """
  `scripts/volumes.py` as a library (rules, naming, plan) and `scripts/target_file.py
  volumes plan|show|select` over the `[[volume]]` table of `.autonomous.toml` (features
  041, 058).
  """
  use Autonomous.VolumesCase, async: true

  @parent "/var/lib/autonomous/volumes"

  defp entry(name, extra \\ %{}),
    do: Map.merge(%{"name" => name, "path" => "#{@parent}/#{name}"}, extra)

  defp problems(entries, ctx, extra \\ %{}), do: validate_entries(entries, ctx, extra)

  describe "library" do
    test "running the module as a script refuses and names the replacement" do
      assert {out, 2} = run_library_script()
      assert out =~ "autonomous: volumes.py is a library; use target_file.py volumes"
    end

    test "a valid set reports nothing", ctx do
      assert [] = problems([entry("a"), entry("b")], ctx)
    end
  end

  describe "validate keys and reasons" do
    test "duplicate name is reported on the later entry", ctx do
      assert [["volume[2].name", "a is declared more than once"]] =
               problems([entry("a"), entry("a", %{"path" => "#{@parent}/other"})], ctx)
    end

    test "name rules", ctx do
      for bad <- ["Cargo Target", "a/b", "Upper", "-lead", String.duplicate("a", 64)] do
        assert [["volume[1].name", "must be a lowercase slug of at most 63 characters"]] =
                 problems([%{"name" => bad, "path" => "#{@parent}/x"}], ctx)
      end

      assert [["volume[1].name", "is required"]] = problems([%{"path" => "#{@parent}/x"}], ctx)

      assert [["volume[1].name", "must be a string"]] =
               problems([%{"name" => 5, "path" => "#{@parent}/x"}], ctx)
    end

    test "relative, non-normalized and forbidden paths", ctx do
      assert [["volume[1].path", "cache is not absolute"]] =
               problems([entry("a", %{"path" => "cache"})], ctx)

      for bad <- ["#{@parent}/../x", "#{@parent}//x", "#{@parent}/x/", "#{@parent}/./x"] do
        assert [["volume[1].path", reason]] = problems([entry("a", %{"path" => bad})], ctx)
        assert reason =~ "is not normalized"
      end

      for bad <- ["#{@parent}/a:b", "#{@parent}/a,b", "#{@parent}/a\nb"] do
        assert [["volume[1].path", reason]] = problems([entry("a", %{"path" => bad})], ctx)
        assert reason =~ "forbidden character"
      end

      assert [["volume[1].path", "is required"]] = problems([%{"name" => "a"}], ctx)
    end

    test "protected paths: equal, inside and parent (worktree root is covered by the state root)",
         ctx do
      protected = [
        {ctx.repo, "target repository"},
        {ctx.state_root, "orchestrator state root"},
        {"/workspace", "orchestrator source"},
        {"/workspace/_build", "orchestrator build"},
        {"/workspace/deps", "orchestrator dependencies"},
        {"/app", "application install"},
        {"/home/autonomous/.claude", "agent configuration"},
        {"/home/autonomous/.claude.json", "agent configuration"},
        {"/home/autonomous/.claude.host.json", "agent configuration"}
      ]

      for {p, what} <- protected, bad <- [p, p <> "/inner"] do
        reasons = for [_, r] <- problems([entry("a", %{"path" => bad})], ctx), do: r
        assert "#{bad} is inside #{p} (#{what})" in reasons
      end

      worktrees = ctx.state_root <> "/worktrees/t-1a2b/inner"
      assert [["volume[1].path", reason]] = problems([entry("a", %{"path" => worktrees})], ctx)
      assert reason =~ "orchestrator state root"

      for parent <- ["/", "/home", "/home/autonomous"] do
        assert [["volume[1].path", reason] | _] =
                 problems([entry("a", %{"path" => parent})], ctx)

        assert reason =~ "#{parent} contains"
      end
    end

    test "equal or nested volume paths are reported on the later entry", ctx do
      assert [["volume[2].path", "#{@parent}/a/inner is nested in volume[1].path (#{@parent}/a)"]] =
               problems([entry("a"), entry("b", %{"path" => "#{@parent}/a/inner"})], ctx)

      assert [["volume[2].path", "#{@parent}/a is also volume[1].path"]] =
               problems([entry("a"), entry("b", %{"path" => "#{@parent}/a"})], ctx)

      assert [["volume[2].path", "#{@parent}/a contains volume[1].path (#{@parent}/a/inner)"]] =
               problems(
                 [
                   entry("a", %{"path" => "#{@parent}/a/inner"}),
                   entry("b", %{"path" => "#{@parent}/a"})
                 ],
                 ctx
               )
    end

    test "reserved variables, every class", ctx do
      for var <- [
            "AUTONOMOUS_X",
            "RELEASE_COOKIE",
            "PATH",
            "HOME",
            "SHELL",
            "USER",
            "PHX_SERVER",
            "GH_TOKEN",
            "GITHUB_TOKEN",
            "GH_CONFIG_DIR",
            "SSH_AUTH_SOCK",
            "CLAUDE_CONFIG_DIR",
            "MISE_YES"
          ] do
        assert [["volume[1].env." <> ^var, reason]] =
                 problems([entry("a", %{"env" => %{var => "x"}})], ctx)

        assert reason =~ "#{var} is reserved"
      end
    end

    test "MIX_ENV is declarable (feature 068)", ctx do
      assert [] = problems([entry("a", %{"env" => %{"MIX_ENV" => "test"}})], ctx)
    end

    test "invalid variable names and values", ctx do
      assert [["volume[1].env.1BAD", "is not a valid variable name"]] =
               problems([entry("a", %{"env" => %{"1BAD" => "x"}})], ctx)

      assert [["volume[1].env", "must be a table of strings"]] =
               problems([entry("a", %{"env" => %{"GOOD" => 5}})], ctx)

      assert [["volume[1].env", "must be a table of strings"]] =
               problems([entry("a", %{"env" => "x"})], ctx)

      assert [["volume[1].env.GOOD", "value must not contain NUL, CR or LF"]] =
               problems([entry("a", %{"env" => %{"GOOD" => "a\nb"}})], ctx)
    end

    test "a variable set by two volumes is reported on the later one", ctx do
      assert [["volume[2].env.CARGO_HOME", "CARGO_HOME is already set by volume[1]"]] =
               problems(
                 [
                   entry("a", %{"env" => %{"CARGO_HOME" => "x"}}),
                   entry("b", %{"env" => %{"CARGO_HOME" => "y"}})
                 ],
                 ctx
               )
    end

    test "path_dirs must be absolute and inside the entry's own path", ctx do
      assert [["volume[1].path_dirs[1]", "bin is not absolute"]] =
               problems([entry("a", %{"path_dirs" => ["bin"]})], ctx)

      assert [["volume[1].path_dirs[1]", reason]] =
               problems([entry("a", %{"path_dirs" => ["#{@parent}/b/bin"]})], ctx)

      assert reason == "#{@parent}/b/bin is outside the entry's own path #{@parent}/a"

      assert [["volume[1].path_dirs", "must be a list of strings"]] =
               problems([entry("a", %{"path_dirs" => "bin"})], ctx)

      assert [] = problems([entry("a", %{"path_dirs" => ["#{@parent}/a/bin"]})], ctx)
    end

    test "unknown keys and tables", ctx do
      assert [["volume[1].size", "unknown key"]] = problems([entry("a", %{"size" => 5})], ctx)

      assert [["volume[1].extra", "unknown table"]] =
               problems([entry("a", %{"extra" => %{"x" => 1}})], ctx)
    end

    test "every violation is reported together, in entry order", ctx do
      keys =
        [
          %{"name" => "Bad", "path" => "rel"},
          entry("b", %{"env" => %{"PATH" => "x"}})
        ]
        |> problems(ctx)
        |> Enum.map(&hd/1)

      assert keys == ["volume[1].name", "volume[1].path", "volume[2].env.PATH"]
    end

    test "image-set variables may be overridden", ctx do
      for var <- ["MISE_DATA_DIR", "MIX_HOME", "HEX_HOME", "PLAYWRIGHT_BROWSERS_PATH"] do
        assert [] = problems([entry("a", %{"env" => %{var => "#{@parent}/a"}})], ctx)
      end
    end

    test "start-sequence variables are reserved or explicitly allowed (drift guard)", _ctx do
      root = Path.expand("../..", __DIR__)
      entrypoint = File.read!(Path.join(root, "scripts/container-entrypoint.sh"))
      compose = File.read!(Path.join(root, "compose.yaml"))

      exported =
        Regex.scan(~r/^\s*export\s+([A-Z][A-Z0-9_]*)\b/m, entrypoint, capture: :all_but_first)

      # `environment:` blocks only (build args are not container variables).
      env_keys =
        compose
        |> String.split("\n")
        |> Enum.reduce({nil, []}, fn line, {indent, acc} ->
          lead = byte_size(line) - byte_size(String.trim_leading(line))

          cond do
            String.trim(line) == "environment: &instance-env" or
                String.trim(line) == "environment:" ->
              {lead, acc}

            indent != nil and String.trim(line) != "" and lead <= indent ->
              {nil, acc}

            indent != nil ->
              case Regex.run(~r/^\s+([A-Z][A-Z0-9_]*):/, line, capture: :all_but_first) do
                [key] -> {indent, [key | acc]}
                _ -> {indent, acc}
              end

            true ->
              {nil, acc}
          end
        end)
        |> elem(1)

      names = (List.flatten(exported) ++ env_keys) |> Enum.uniq()
      assert names != []

      {out, 0} =
        System.cmd(
          "python3",
          [
            "-I",
            "-c",
            """
            import importlib.util, json, sys
            spec = importlib.util.spec_from_file_location("volumes", sys.argv[1])
            m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
            print(json.dumps([n for n in json.loads(sys.argv[2]) if not (
                n.startswith(m.RESERVED_PREFIXES) or n in m.RESERVED_VARIABLES
                or n in m.ALLOWED_IMAGE_OVERRIDES)]))
            """,
            Path.join(root, "scripts/volumes.py"),
            Jason.encode!(names)
          ]
        )

      missing = Jason.decode!(out)

      assert missing == [],
             "start-sequence variables missing from volumes.py RESERVED_* / ALLOWED_IMAGE_OVERRIDES: #{inspect(missing)}"
    end
  end

  describe "cross-table context (research R7)" do
    test "setters: a variable set by a manager is reported on the volume", ctx do
      assert [["volume[1].env.GOCACHE", "GOCACHE is already set by image.manager[2]"]] =
               problems([entry("a", %{"env" => %{"GOCACHE" => "x"}})], ctx, %{
                 "setters" => %{"GOCACHE" => "image.manager[2]"}
               })
    end

    test "manager_paths: inside, equal and containing a volume path", ctx do
      mp = fn path -> %{"manager_paths" => [["image.manager[1].path[1]", path]]} end

      assert [["volume[1].path", reason]] =
               problems([entry("a")], ctx, mp.("#{@parent}/a/shims"))

      assert reason == "#{@parent}/a would hide image.manager[1].path[1] (#{@parent}/a/shims)"

      assert [["volume[1].path", reason]] = problems([entry("a")], ctx, mp.("#{@parent}/a"))
      assert reason =~ "would hide"

      assert [["volume[1].path", reason]] = problems([entry("a")], ctx, mp.(@parent))
      assert reason == "#{@parent}/a is inside image.manager[1].path[1] (#{@parent})"

      assert [] = problems([entry("a")], ctx, mp.("/opt/toolchain"))
    end

    test "manager paths that fail path_problem are ignored", ctx do
      assert [] = problems([entry("a")], ctx, %{"manager_paths" => [["k", "relative"]]})
    end

    test "absent context fields change nothing", ctx do
      assert [] = problems([entry("a", %{"env" => %{"GOCACHE" => "x"}})], ctx)
    end
  end

  describe "capability variables (feature 055, FR-008)" do
    defp env_entry(var), do: entry("a", %{"env" => %{var => "#{@parent}/a"}})

    test "a volume env naming a variable a capability sets is refused", ctx do
      assert [["volume[1].env.ANDROID_HOME", "ANDROID_HOME is set by image.capabilities.android"]] =
               problems([env_entry("ANDROID_HOME")], ctx, %{
                 "capability_vars" => %{"ANDROID_HOME" => "android"}
               })
    end

    test "the same entry is accepted when the capability is off", ctx do
      assert [] = problems([env_entry("ANDROID_HOME")], ctx, %{"capability_vars" => %{}})
      assert [] = problems([env_entry("ANDROID_HOME")], ctx)
    end

    test "PLAYWRIGHT_BROWSERS_PATH relocation stays allowed while web is off", ctx do
      assert [] = problems([env_entry("PLAYWRIGHT_BROWSERS_PATH")], ctx)

      assert [[_, "PLAYWRIGHT_BROWSERS_PATH is set by image.capabilities.web"]] =
               problems([env_entry("PLAYWRIGHT_BROWSERS_PATH")], ctx, %{
                 "capability_vars" => %{"PLAYWRIGHT_BROWSERS_PATH" => "web"}
               })
    end

    test "other variables are unaffected", ctx do
      assert [] =
               problems([env_entry("CARGO_HOME")], ctx, %{
                 "capability_vars" => %{"NODE_PATH" => "web"}
               })
    end
  end

  # --- volumes plan | show | select over `.autonomous.toml` (feature 058) -------------

  defp ctx_json(ctx, extra \\ %{}) do
    ctx
    |> Map.take([:segment, :uid, :gid, :image_env])
    |> Map.merge(extra)
    |> Jason.encode!()
  end

  defp volume_toml(name, extra \\ "") do
    "[[volume]]\nname = \"#{name}\"\npath = \"#{@parent}/#{name}\"\n" <> extra
  end

  defp plan!(ctx, text, extra \\ %{}) do
    write_target(ctx, text)

    {out, status} =
      run_volumes(["plan", "--repo", ctx.repo, "--context", ctx_json(ctx, extra)], ctx)

    {status, out}
  end

  defp decode_plan(out),
    do: out |> String.split("\n", trim: true) |> List.last() |> Jason.decode!()

  describe "volumes plan" do
    test "shapes volumes, docker names, env pairs and path dirs", ctx do
      {0, out} =
        plan!(ctx, """
        [[volume]]
        name = "rust-toolchains"
        path = "#{@parent}/rust-toolchains"
        path_dirs = ["#{@parent}/rust-toolchains/cargo/bin"]
        [volume.env]
        RUSTUP_HOME = "#{@parent}/rust-toolchains/rustup"
        CARGO_HOME = "#{@parent}/rust-toolchains/cargo"

        [[volume]]
        name = "cargo-target"
        path = "#{@parent}/cargo-target"
        env = { CARGO_TARGET_DIR = "#{@parent}/cargo-target" }
        """)

      plan = decode_plan(out)
      assert [first, second] = plan["volumes"]
      assert first["docker_name"] == "autonomous-t-1a2b_vol-rust-toolchains"

      assert first["env"] == [
               ["RUSTUP_HOME", "#{@parent}/rust-toolchains/rustup"],
               ["CARGO_HOME", "#{@parent}/rust-toolchains/cargo"]
             ]

      assert first["path_dirs"] == ["#{@parent}/rust-toolchains/cargo/bin"]
      assert second["env"] == [["CARGO_TARGET_DIR", "#{@parent}/cargo-target"]]
      assert second["path_dirs"] == []
      assert plan["notices"] == []
    end

    test "--records prints the tab-separated records and notices", ctx do
      write_target(ctx, volume_toml("mise-data", ~s(env = { MISE_DATA_DIR = "#{@parent}/m" }\n)))

      assert {out, 0} =
               run_volumes(
                 [
                   "plan",
                   "--repo",
                   ctx.repo,
                   "--context",
                   ctx_json(ctx, %{image_env: ["MISE_DATA_DIR=/opt/mise"]}),
                   "--records"
                 ],
                 ctx
               )

      assert out ==
               "volume\tmise-data\tautonomous-t-1a2b_vol-mise-data\t#{@parent}/mise-data\t1 variable\t0 path dirs\n" <>
                 "notice\tvolume mise-data: MISE_DATA_DIR overrides image value /opt/mise with #{@parent}/m\n"
    end

    test "overlay mounts every agent shape with external named volumes", ctx do
      {0, out} =
        plan!(
          ctx,
          volume_toml(
            "cargo-target",
            ~s(env = { CARGO_TARGET_DIR = "#{@parent}/cargo-target" }\n)
          )
        )

      overlay = decode_plan(out)["overlay"]
      assert Map.keys(overlay["services"]) |> Enum.sort() == ["console", "dev", "release"]

      for {_svc, spec} <- overlay["services"] do
        assert spec["volumes"] == [
                 %{
                   "type" => "volume",
                   "source" => "vol-cargo-target",
                   "target" => "#{@parent}/cargo-target"
                 }
               ]
      end

      assert overlay["volumes"] == %{
               "vol-cargo-target" => %{
                 "external" => true,
                 "name" => "autonomous-t-1a2b_vol-cargo-target"
               }
             }
    end

    test "PATH is set only with path dirs and is prefixed to the image PATH", ctx do
      extra = %{image_env: ["PATH=/usr/bin:/bin", "LANG=C.UTF-8"]}

      {0, out} = plan!(ctx, volume_toml("a"), extra)
      env = decode_plan(out)["overlay"]["services"]["dev"]["environment"]
      refute Map.has_key?(env, "PATH")
      refute Map.has_key?(env, "AUTONOMOUS_VOLUME_PATH")

      {0, out} =
        plan!(
          ctx,
          volume_toml("a", ~s(path_dirs = ["#{@parent}/a/bin", "#{@parent}/a/sbin"]\n)),
          extra
        )

      env = decode_plan(out)["overlay"]["services"]["dev"]["environment"]
      assert env["PATH"] == "#{@parent}/a/bin:#{@parent}/a/sbin:/usr/bin:/bin"
      assert env["AUTONOMOUS_VOLUME_PATH"] == "#{@parent}/a/bin:#{@parent}/a/sbin"
    end

    test "AUTONOMOUS_VOLUMES is the version 1 applied set naming the target file", ctx do
      {0, out} =
        plan!(ctx, volume_toml("a", ~s(env = { X = "1" }\npath_dirs = ["#{@parent}/a/bin"]\n)))

      raw =
        decode_plan(out)["overlay"]["services"]["console"]["environment"]["AUTONOMOUS_VOLUMES"]

      refute raw =~ " "

      assert Jason.decode!(raw) == %{
               "version" => 1,
               "declaration" => target_file_path(ctx),
               "volumes" => [
                 %{
                   "name" => "a",
                   "path" => "#{@parent}/a",
                   "env" => [["X", "1"]],
                   "path_dirs" => ["#{@parent}/a/bin"]
                 }
               ]
             }
    end

    test "there is no entry-count limit (1, 5, 20)", ctx do
      for n <- [1, 5, 20] do
        {0, out} = plan!(ctx, Enum.map_join(1..n, "\n", &volume_toml("v#{&1}")))
        assert length(decode_plan(out)["volumes"]) == n
      end
    end

    test "--write-overlay writes the overlay atomically with mode 0600", ctx do
      write_target(ctx, volume_toml("a"))
      target = Path.join([ctx.base, "state", "volumes", ctx.segment, "applied.compose.json"])

      assert {_, 0} =
               run_volumes(
                 [
                   "plan",
                   "--repo",
                   ctx.repo,
                   "--context",
                   ctx_json(ctx),
                   "--write-overlay",
                   target
                 ],
                 ctx
               )

      assert %{"services" => %{"dev" => _}} = target |> File.read!() |> Jason.decode!()
      assert File.stat!(target).mode |> Bitwise.band(0o777) == 0o600
      assert Path.wildcard(target <> ".tmp.*") == []
    end

    test "no entries, no file: no output, no overlay", ctx do
      assert {"", 0} =
               run_volumes(
                 ["plan", "--repo", ctx.repo, "--context", ctx_json(ctx), "--records"],
                 ctx
               )

      assert {0, ""} = plan!(ctx, "[image]\napt = [\"make\"]\n")
    end

    test "a violation exits 2 with the target-file block and nothing is written", ctx do
      write_target(ctx, volume_toml("Bad"))
      target = Path.join(ctx.base, "overlay.json")

      assert {out, 2} =
               run_volumes(
                 [
                   "plan",
                   "--repo",
                   ctx.repo,
                   "--context",
                   ctx_json(ctx),
                   "--write-overlay",
                   target
                 ],
                 ctx
               )

      assert out =~ "#{target_file_path(ctx)}: 1 problem"
      assert out =~ "volume[1].name: must be a lowercase slug"
      assert out =~ "nothing was started; fix .autonomous.toml and retry"
      refute File.exists?(target)
    end

    test "other tables and a bad version do not block the volume commands", ctx do
      File.write!(
        target_file_path(ctx),
        "version = 7\n[image]\nbogus = 1\n\n" <> volume_toml("a")
      )

      assert {out, 0} =
               run_volumes(
                 ["plan", "--repo", ctx.repo, "--context", ctx_json(ctx), "--records"],
                 ctx
               )

      assert out =~ "volume\ta\t"
    end

    test "a file that is not TOML is reported as in check", ctx do
      File.write!(target_file_path(ctx), "[[volume]\nname = ")

      assert {out, 2} = run_volumes(["plan", "--repo", ctx.repo, "--context", ctx_json(ctx)], ctx)
      assert out =~ "not valid TOML"
      assert out =~ "nothing was started; fix .autonomous.toml and retry"
    end

    test "volume that is not an array of tables", ctx do
      File.write!(target_file_path(ctx), "version = 1\nvolume = \"x\"\n")
      assert {out, 2} = run_volumes(["plan", "--repo", ctx.repo, "--context", ctx_json(ctx)], ctx)
      assert out =~ "volume: must be an array of tables"
    end
  end

  describe "volumes show" do
    defp show(ctx, text, present) do
      if text, do: write_target(ctx, text)

      run_volumes(
        [
          "show",
          "--repo",
          ctx.repo,
          "--context",
          ctx_json(ctx),
          "--present",
          Jason.encode!(present)
        ],
        ctx
      )
    end

    test "lists entries as present, absent and kept-not-declared", ctx do
      text =
        volume_toml("cargo-target", ~s(env = { CARGO_TARGET_DIR = "#{@parent}/cargo-target" }\n)) <>
          "\n" <> volume_toml("other")

      assert {out, 0} =
               show(ctx, text, [
                 "autonomous-t-1a2b_vol-cargo-target",
                 "autonomous-t-1a2b_vol-old-cache"
               ])

      assert out =~ "declaration #{target_file_path(ctx)}"
      assert out =~ "volume cargo-target  #{@parent}/cargo-target  present"
      assert out =~ "CARGO_TARGET_DIR=#{@parent}/cargo-target"
      assert out =~ "volume other  #{@parent}/other  absent"

      assert out =~
               "volume old-cache  kept, not declared — remove with: docker volume rm autonomous-t-1a2b_vol-old-cache"

      assert out =~ "declaration valid (2 volumes)"
    end

    test "an absent file declares nothing and lists leftovers", ctx do
      assert {out, 0} = show(ctx, nil, ["autonomous-t-1a2b_vol-old"])
      assert out =~ "#{ctx.repo} has no .autonomous.toml; no declared volumes"
      assert out =~ "volume old  kept, not declared"
      refute out =~ "--init"
    end

    test "a file without entries says so", ctx do
      assert {out, 0} = show(ctx, "[image]\napt = [\"make\"]\n", ["autonomous-t-1a2b_vol-old"])
      assert out =~ "declaration #{target_file_path(ctx)}"
      assert out =~ "no declared volumes"
      assert out =~ "volume old  kept, not declared"
    end

    test "a violation prints the block and exits 2 without an --init hint", ctx do
      assert {out, 2} = show(ctx, volume_toml("Bad"), [])
      assert out =~ "volume[1].name: must be a lowercase slug"
      assert out =~ "nothing was started; fix .autonomous.toml and retry"
      refute out =~ "--init"
    end
  end

  describe "volumes select" do
    @two Enum.map_join(["a", "b"], "\n", fn n ->
           "[[volume]]\nname = \"#{n}\"\npath = \"#{@parent}/#{n}\"\n"
         end)

    defp select(ctx, text, names) do
      if text, do: write_target(ctx, text)
      args = Enum.flat_map(names, &["--volume", &1])
      run_volumes(["select", "--repo", ctx.repo | args], ctx)
    end

    test "no names selects every declared volume in order", ctx do
      assert {"a\nb\n", 0} = select(ctx, @two, [])
    end

    test "a named subset keeps declaration order", ctx do
      assert {"a\nb\n", 0} = select(ctx, @two, ["b", "a"])
      assert {"b\n", 0} = select(ctx, @two, ["b"])
    end

    test "an unknown name lists the declared names", ctx do
      assert {out, 2} = select(ctx, @two, ["x"])
      assert out =~ "volume x is not declared; declared: a, b"
    end

    test "the full volume rules apply, not names only", ctx do
      assert {out, 2} = select(ctx, "[[volume]]\nname = \"a\"\npath = \"/workspace/x\"\n", [])
      assert out =~ "volume[1].path: /workspace/x is inside /workspace"
    end

    test "malformed file blocks selection", ctx do
      File.write!(target_file_path(ctx), "[[volume]\n")
      assert {out, 2} = run_volumes(["select", "--repo", ctx.repo], ctx)
      assert out =~ "not valid TOML"
    end

    test "no file and no entries select nothing", ctx do
      assert {"", 0} = select(ctx, nil, [])
      assert {"", 0} = select(ctx, "[image]\napt = [\"make\"]\n", [])
    end
  end

  describe "naming compatibility with feature 041 (FR-012)" do
    test "volume name and labels are byte-identical to the 041 values", ctx do
      code = """
      import importlib.util, json, sys
      spec = importlib.util.spec_from_file_location("volumes", sys.argv[1])
      m = importlib.util.module_from_spec(spec)
      spec.loader.exec_module(m)
      print(json.dumps([m.volume_name("t-1a2b", "go-cache"), m.volume_labels("t-1a2b", "go-cache")]))
      """

      {out, 0} =
        System.cmd(
          "python3",
          ["-I", "-c", code, Path.expand("../../scripts/volumes.py", __DIR__)],
          stderr_to_stdout: true
        )

      assert Jason.decode!(out) == [
               "autonomous-t-1a2b_vol-go-cache",
               %{
                 "dev.autonomous.kind" => "user-volume",
                 "dev.autonomous.segment" => "t-1a2b",
                 "dev.autonomous.volume" => "go-cache"
               }
             ]

      write_target(ctx, ~s([[volume]]\nname = "go-cache"\npath = "#{@parent}/go-cache"\n))

      assert {out, 0} =
               run_volumes(
                 [
                   "plan",
                   "--repo",
                   ctx.repo,
                   "--context",
                   Jason.encode!(%{
                     segment: ctx.segment,
                     uid: ctx.uid,
                     gid: ctx.gid,
                     state_root: ctx.state_root,
                     image_env: %{}
                   }),
                   "--records"
                 ],
                 ctx
               )

      assert out =~ "volume\tgo-cache\tautonomous-t-1a2b_vol-go-cache\t"
    end
  end
end
