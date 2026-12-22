defmodule Autonomous.TargetImagePyTest do
  @moduledoc """
  Feature 053: `scripts/target_image.py` (hash, tag, Dockerfile, step lines).

  Hermetic: temp git repos (`Autonomous.TargetFileCase`) and a stub `docker`
  (`Autonomous.StubDocker`). The script runs isolated (`python3 -I`).
  """
  use Autonomous.TargetFileCase, async: true

  alias Autonomous.StubDocker

  @script Path.expand("../../scripts/target_image.py", __DIR__)
  @segment "t-1a2b"

  @full """
  version = 1

  [image]
  apt = ["libpq-dev", "pkg-config"]
  setup = ["corepack enable"]

  [[image.manager]]
  name = "mise"
  install = ["curl -fsSL https://mise.run | sh"]
  run = ["mise install"]
  files = ["mise.toml"]
  path = ["/opt/mise/shims", "/opt/mise/bin"]
  env = { MISE_DATA_DIR = "/opt/mise" }
  """

  @registries """

  [[registry]]
  name = "internal-npm"
  ecosystem = "npm"
  url = "https://npm.example.internal/"

  [[registry]]
  name = "maven-central"
  ecosystem = "maven"
  url = "https://maven.example.internal/"
  """
  @registry_env [
    {"AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM", "npm-secret-1234"},
    {"AUTONOMOUS_REGISTRY_TOKEN_MAVEN_CENTRAL", "maven-secret-5678"}
  ]

  # Feature 073: two managers, each with `env` and `path`, then `setup`. Every command is a
  # distinct literal so a test can locate its instruction.
  @two_managers """
  version = 1

  [image]
  setup = ["echo setup"]

  [[image.manager]]
  name = "a"
  install = ["echo a-install"]
  files = ["a.toml"]
  run = ["echo a-run"]
  path = ["/opt/a/bin"]
  env = { A_HOME = "/opt/a" }

  [[image.manager]]
  name = "b"
  install = ["echo b-install"]
  run = ["echo b-run"]
  path = ["/opt/b/bin"]
  env = { B_HOME = "/opt/b" }
  """

  # The `ENV` lines the generator emitted for `@two_managers` before feature 073 (captured
  # from generator version 1).
  @pre_073_env_sequence [
    ~s(ENV A_HOME="/opt/a"),
    ~s(ENV PATH="/opt/a/bin:${PATH}"),
    ~s(ENV B_HOME="/opt/b"),
    ~s(ENV PATH="/opt/b/bin:${PATH}"),
    ~s(ENV AUTONOMOUS_TARGET_PATH="/opt/a/bin:/opt/b/bin" CLAUDE_CLI_PATH="/usr/bin/claude")
  ]

  # ---- helpers ------------------------------------------------------------------

  defp state_dir(%{base: base}), do: Path.join(base, "docker_state")

  defp full_repo(repo) do
    File.write!(Path.join(repo, "mise.toml"), "[tools]\nnode = \"22\"\n")
    write_target_file(repo, @full)
    repo
  end

  defp seed_two_manager!(repo) do
    File.write!(Path.join(repo, "a.toml"), "a\n")
    write_target_file(repo, @two_managers)
    commit_paths!(repo, [".autonomous.toml", "a.toml"])
    repo
  end

  # One entry per instruction (continuation lines dropped), in file order.
  defp instruction_lines(dockerfile) do
    dockerfile
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, " "))
  end

  defp env_lines(dockerfile),
    do: dockerfile |> instruction_lines() |> Enum.filter(&String.starts_with?(&1, "ENV "))

  # Index of the first instruction line containing `fragment`.
  defp line_index(dockerfile, fragment) do
    index = dockerfile |> instruction_lines() |> Enum.find_index(&String.contains?(&1, fragment))
    assert index, "no instruction contains #{inspect(fragment)}"
    index
  end

  defp assert_instruction_order(dockerfile, fragments) do
    positions = Enum.map(fragments, &line_index(dockerfile, &1))
    assert positions == Enum.sort(positions), inspect(Enum.zip(fragments, positions))
  end

  defp plan(repo, segment \\ @segment, base_id \\ "sha256:basebase", script \\ @script) do
    code = """
    import importlib.util, json, sys
    spec = importlib.util.spec_from_file_location("ti", sys.argv[1])
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    p = m.Plan(sys.argv[2], sys.argv[3], sys.argv[4], m.load_target_file(sys.argv[2]))
    print(json.dumps({"tag": p.tag, "hash": p.hash, "repository": p.repository,
                      "labels": p.labels, "inputs": p.inputs, "categories": p.categories}))
    """

    {out, 0} =
      System.cmd("python3", ["-I", "-c", code, script, repo, segment, base_id],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}]
      )

    Jason.decode!(out)
  end

  # Runs `ensure` against the stub; stdout and stderr are captured separately.
  defp ensure(%{base: base, repo: repo} = ctx, opts \\ []) do
    docker =
      if Keyword.get(opts, :keep_stub),
        do: %{bin: Path.join(base, "bin"), log: Path.join(base, "docker.log")},
        else: StubDocker.install(base, opts)

    err = Path.join(base, "ensure.err")
    state = Path.join(base, "state")

    {out, status} =
      System.cmd(
        "sh",
        [
          "-c",
          ~s(exec "$@" 2>"$ERR_FILE"),
          "sh",
          "python3",
          "-I",
          Keyword.get(opts, :script, @script),
          "ensure",
          "--repo",
          repo,
          "--segment",
          Keyword.get(opts, :segment, @segment),
          "--base",
          "autonomous-dev:local",
          "--state-root",
          state
        ] ++ declared_args(opts),
        env:
          [
            {"PATH", docker.bin <> ":" <> System.get_env("PATH")},
            {"ERR_FILE", err},
            {"PYTHONDONTWRITEBYTECODE", "1"}
          ] ++ Keyword.get(opts, :env, [])
      )

    %{
      status: status,
      stdout: out,
      stderr: File.read!(err),
      docker: docker,
      log:
        Path.join([state, "target-images", Keyword.get(opts, :segment, @segment), "build.log"]),
      dockerfile: File.read(Path.join(state_dir(ctx), "last_dockerfile")),
      steps: read_steps(ctx)
    }
  end

  defp declared_args(opts) do
    case Keyword.get(opts, :declared_out) do
      nil -> []
      path -> ["--declared-out", path]
    end
  end

  defp read_steps(ctx) do
    case File.read(Path.join(state_dir(ctx), "last_steps")) do
      {:ok, json} -> Jason.decode!(json)
      _ -> nil
    end
  end

  # The first token of each instruction line (continuation lines dropped).
  defp instructions(dockerfile) do
    dockerfile
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, " "))
    |> Enum.map(&(&1 |> String.split(" ", parts: 2) |> hd()))
  end

  defp canonical(value), do: Jason.encode!(value)

  defp sha(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  # ---- hash, tag, labels (T006) ---------------------------------------------------

  describe "tag and inputs" do
    test "tag is autonomous-target-<segment>:<first 16 hex of the input hash>", %{repo: repo} do
      seed!(repo)
      p = plan(repo)

      expected =
        canonical(%{
          "generator" => 2,
          "base" => "sha256:basebase",
          "image" => %{},
          "files" => []
        })

      assert p["hash"] == sha(expected)
      assert p["tag"] == "autonomous-target-t-1a2b:" <> String.slice(p["hash"], 0, 16)
      assert p["tag"] =~ ~r/^autonomous-target-t-1a2b:[0-9a-f]{16}$/
    end

    test "inputs carry the base ID, the [image] table and manager file digests", %{repo: repo} do
      full_repo(repo)
      p = plan(repo)
      digest = sha("[tools]\nnode = \"22\"\n")

      assert p["inputs"]["base"] == "sha256:basebase"
      assert p["inputs"]["files"] == [["mise", "mise.toml", digest]]
      assert p["inputs"]["image"]["apt"] == ["libpq-dev", "pkg-config"]
    end

    test "the segment is sanitized for the repository name, kept exact in the label", %{
      repo: repo
    } do
      seed!(repo)
      p = plan(repo, "My_Repo/Weird:1")

      assert p["repository"] == "autonomous-target-my_repo-weird-1"
      assert p["labels"]["dev.autonomous.segment"] == "My_Repo/Weird:1"
      assert String.starts_with?(p["tag"], "autonomous-target-my_repo-weird-1:")
    end

    test "four category digests are labelled", %{repo: repo} do
      full_repo(repo)
      p = plan(repo)
      labels = p["labels"]
      digest = sha("[tools]\nnode = \"22\"\n")
      image = p["inputs"]["image"]

      assert labels["dev.autonomous.kind"] == "target-image"
      assert labels["dev.autonomous.target.base"] == "sha256:basebase"
      assert labels["dev.autonomous.target.packages"] == sha(canonical(image["apt"]))
      assert labels["dev.autonomous.target.setup"] == sha(canonical(image["setup"]))

      assert labels["dev.autonomous.target.managers"] ==
               sha(
                 canonical(%{
                   "manager" => image["manager"],
                   "files" => [["mise", "mise.toml", digest]]
                 })
               )
    end

    test "a different base ID gives a different tag", %{repo: repo} do
      seed!(repo)
      refute plan(repo)["tag"] == plan(repo, @segment, "sha256:other")["tag"]
    end

    # Feature 061 (US1-AS3): `init` builds the image from its worktree; a later start builds from
    # the operator's checkout once the file is merged. Same bytes on the same base image must be
    # the same tag, so the start reuses what `init` built.
    test "a worktree and a checkout with the same bytes on the same base share a tag", %{
      base: base,
      repo: repo
    } do
      full_repo(repo)
      commit_paths!(repo, [".autonomous.toml", "mise.toml"])
      worktree = Path.join(base, "wt-init")
      git!(repo, ["worktree", "add", "-q", "-b", "autonomous-init", worktree])

      from_checkout = plan(repo)
      from_worktree = plan(worktree)

      assert from_worktree["tag"] == from_checkout["tag"]
      assert from_worktree["hash"] == from_checkout["hash"]

      refute plan(worktree, @segment, "sha256:other")["tag"] == from_checkout["tag"]
    end
  end

  # ---- Dockerfile (T008) ----------------------------------------------------------

  describe "generated Dockerfile" do
    test "full file follows the normative order", %{repo: repo} = ctx do
      full_repo(repo)
      r = ensure(ctx)
      assert r.status == 0
      {:ok, df} = r.dockerfile

      order = [
        "FROM autonomous-dev:local",
        "USER root",
        "LABEL dev.autonomous.kind=",
        "RUN mkdir -p /opt/autonomous/home /opt/autonomous/target",
        "RUN apt-get update && apt-get install -y --no-install-recommends libpq-dev pkg-config",
        ~s(ENV MISE_DATA_DIR="/opt/mise"),
        ~s(ENV PATH="/opt/mise/shims:/opt/mise/bin:${PATH}"),
        ~s(curl -fsSL https://mise.run | sh),
        "COPY [\"files/mise.toml\", \"/opt/autonomous/target/mise.toml\"]",
        "WORKDIR /opt/autonomous/target",
        "mise install",
        "corepack enable",
        ~s(ENV AUTONOMOUS_TARGET_PATH="/opt/mise/shims:/opt/mise/bin" CLAUDE_CLI_PATH="/usr/bin/claude"),
        "chmod -R a+rX /opt/autonomous",
        "permissions miss",
        "setpriv --reuid=65534 --regid=65534 --clear-groups env HOME=/tmp /usr/bin/claude --version",
        "USER autonomous"
      ]

      positions =
        for marker <- order do
          {pos, _} = :binary.match(df, marker)
          pos
        end

      assert positions == Enum.sort(positions)
      assert String.ends_with?(df, "WORKDIR /app\n")
    end

    # Feature 073
    test "a manager's ENV lines sit between the previous manager's last run and its own first install",
         %{repo: repo} = ctx do
      seed_two_manager!(repo)
      {:ok, df} = ensure(ctx).dockerfile

      assert_instruction_order(df, [
        ~s(ENV A_HOME="/opt/a"),
        ~s(ENV PATH="/opt/a/bin:),
        "echo a-install",
        "COPY [\"files/a.toml\"",
        "echo a-run",
        ~s(ENV B_HOME="/opt/b"),
        ~s(ENV PATH="/opt/b/bin:),
        "echo b-install",
        "echo b-run"
      ])
    end

    test "a manager with only env or only path still applies it before its first instruction",
         %{repo: repo} = ctx do
      File.write!(Path.join(repo, "a.toml"), "a\n")
      File.write!(Path.join(repo, "b.toml"), "b\n")

      write_target_file(repo, """
      version = 1
      [[image.manager]]
      name = "only-env"
      files = ["a.toml"]
      env = { ONLY_ENV = "1" }
      [[image.manager]]
      name = "only-path"
      files = ["b.toml"]
      path = ["/opt/only/bin"]
      """)

      {:ok, df} = ensure(ctx).dockerfile

      assert_instruction_order(df, [
        ~s(ENV ONLY_ENV="1"),
        "COPY [\"files/a.toml\"",
        "WORKDIR /opt/autonomous/target",
        ~s(ENV PATH="/opt/only/bin:),
        "COPY [\"files/b.toml\""
      ])
    end

    test "a manager with neither env nor path emits no ENV and keeps its step sequence",
         %{repo: repo} = ctx do
      File.write!(Path.join(repo, "a.toml"), "a\n")

      write_target_file(repo, """
      version = 1
      [[image.manager]]
      name = "plain"
      install = ["echo plain-install"]
      files = ["a.toml"]
      run = ["echo plain-run"]
      """)

      {:ok, df} = ensure(ctx).dockerfile

      assert env_lines(df) == [
               ~s(ENV AUTONOMOUS_TARGET_PATH="" CLAUDE_CLI_PATH="/usr/bin/claude")
             ]

      first = line_index(df, "echo plain-install")
      last = line_index(df, "echo plain-run")

      assert df |> instructions() |> Enum.slice(first..last) ==
               ["RUN", "COPY", "WORKDIR", "RUN"]
    end

    test "a self-installing manager's env is set before the install that reads it",
         %{repo: repo} = ctx do
      write_target_file(repo, """
      version = 1
      [[image.manager]]
      name = "mise"
      install = ["curl -fsSL https://mise.run | sh"]
      run = ["mise install"]
      path = ["/opt/mise/bin", "/opt/mise/shims"]
      env = { MISE_INSTALL_PATH = "/opt/mise/bin/mise", MISE_DATA_DIR = "/opt/mise" }
      """)

      {:ok, df} = ensure(ctx).dockerfile

      for settings <- ["MISE_INSTALL_PATH=", ~s(ENV PATH="/opt/mise/bin:/opt/mise/shims:${PATH}")],
          command <- ["mise.run", "mise install"] do
        assert_instruction_order(df, [settings, command])
      end
    end

    test "final ENV sequence equals the pre-073 sequence", %{repo: repo} = ctx do
      seed_two_manager!(repo)
      {:ok, df} = ensure(ctx).dockerfile

      assert env_lines(df) == @pre_073_env_sequence
    end

    test "final PATH order is B's directories, then A's, then the base's",
         %{repo: repo} = ctx do
      seed_two_manager!(repo)
      {:ok, df} = ensure(ctx).dockerfile

      path =
        Enum.reduce(env_lines(df), "BASE", fn
          "ENV PATH=" <> value, acc ->
            value |> String.trim("\"") |> String.replace("${PATH}", acc)

          _other, acc ->
            acc
        end)

      assert path == "/opt/b/bin:/opt/a/bin:BASE"
      assert df =~ ~s(ENV AUTONOMOUS_TARGET_PATH="/opt/a/bin:/opt/b/bin")
    end

    test "setup sees manager env and path", %{repo: repo} = ctx do
      seed_two_manager!(repo)
      {:ok, df} = ensure(ctx).dockerfile

      for line <- Enum.drop(@pre_073_env_sequence, -1) do
        assert_instruction_order(df, [line, "echo setup"])
      end
    end

    test "commands are exec-form JSON with the build HOME; quoting survives",
         %{repo: repo} = ctx do
      cmd = ~S(echo "it's $HOME \ done")

      write_target_file(repo, """
      version = 1
      [image]
      setup = [#{Jason.encode!(cmd)}]
      """)

      r = ensure(ctx)
      {:ok, df} = r.dockerfile

      [run] = Regex.run(~r/^RUN (\[.*setup.*|\[.*it's.*)$/m, df, capture: :all_but_first)

      assert Jason.decode!(run) ==
               ["/usr/bin/env", "HOME=/opt/autonomous/home", "/bin/sh", "-ec", cmd]
    end

    test "a version-only file yields the prepare, label, env and closing steps only",
         %{
           repo: repo
         } = ctx do
      seed!(repo)
      r = ensure(ctx)
      {:ok, df} = r.dockerfile

      assert instructions(df) ==
               ["FROM", "USER", "LABEL", "RUN", "ENV", "RUN", "RUN", "USER", "WORKDIR"]

      assert df =~ ~s(ENV AUTONOMOUS_TARGET_PATH="" CLAUDE_CLI_PATH="/usr/bin/claude")
      refute df =~ "apt-get"
    end

    test "AUTONOMOUS_TARGET_PATH lists every manager path in file order", %{repo: repo} = ctx do
      write_target_file(repo, """
      version = 1
      [[image.manager]]
      name = "a"
      install = ["true"]
      run = ["true"]
      path = ["/opt/a/bin"]
      [[image.manager]]
      name = "b"
      install = ["true"]
      run = ["true"]
      path = ["/opt/b/bin", "/opt/b/sbin"]
      """)

      {:ok, df} = ensure(ctx).dockerfile
      assert df =~ ~s(AUTONOMOUS_TARGET_PATH="/opt/a/bin:/opt/b/bin:/opt/b/sbin")
    end

    test "the base user and workdir are restored; an empty user means root",
         %{repo: repo} = ctx do
      seed!(repo)
      {:ok, df} = ensure(ctx, base_config: "1000:1000|/srv").dockerfile
      assert df =~ "USER 1000:1000\nWORKDIR /srv\n"

      {:ok, df} = ensure(ctx, base_config: "|").dockerfile
      assert df =~ "USER root\nWORKDIR /\n"
    end

    test "a base that cannot be inspected exits 1", %{repo: repo} = ctx do
      seed!(repo)
      r = ensure(ctx, missing_images: ["autonomous-dev:local"])
      assert r.status == 1
      assert r.stderr =~ "autonomous: could not inspect base image autonomous-dev:local"
      assert r.stdout == ""
    end
  end

  # ---- step table and lines (T009) -----------------------------------------------

  describe "step table" do
    test "BuildKit ordinals map to the labels of FR-021", %{repo: repo} = ctx do
      full_repo(repo)
      r = ensure(ctx)

      labelled =
        for %{"buildkit" => k, "label" => l} <- r.steps, l != nil, do: {k, l}

      assert labelled == [
               {3, "packages: libpq-dev pkg-config"},
               {4, "mise: curl -fsSL https://mise.run | sh"},
               {7, "mise: mise install"},
               {8, "setup: corepack enable"},
               {9, "permissions"},
               {10, "permissions check"},
               {11, "agent CLI check"}
             ]

      # Feature 073: a manager's ENV lines move ahead of its install but are not steps.
      {:ok, df} = r.dockerfile
      lines = instruction_lines(df)

      for %{"legacy" => k} <- r.steps do
        refute String.starts_with?(Enum.at(lines, k - 1), "ENV ")
      end
    end
  end

  describe "step lines" do
    @buildkit """
    #1 [internal] load build definition from Dockerfile
    #4 [1/10] FROM docker.io/library/autonomous-dev:local@sha256:aa
    #4 [1/10] FROM docker.io/library/autonomous-dev:local@sha256:aa
    #5 [2/10] RUN mkdir -p /opt/autonomous/home /opt/autonomous/target
    #6 [3/10] RUN apt-get update && apt-get install -y libpq-dev pkg-config
    #6 0.5 Get:1 secret-looking line
    #6 [3/10] RUN apt-get update && apt-get install -y libpq-dev pkg-config
    #7 [4/10] RUN ["/usr/bin/env", "curl"]
    #8 [5/10] COPY ["files/mise.toml", "/opt/autonomous/target/mise.toml"]
    #9 [6/10] WORKDIR /opt/autonomous/target
    #10 [7/10] RUN mise install
    #11 [8/10] RUN corepack enable
    #12 [9/12] RUN mkdir -p /opt/autonomous && chmod -R a+rX /opt/autonomous
    #13 [10/12] RUN check
    #14 [11/12] RUN setpriv
    #15 [12/12] WORKDIR /app
    """

    test "one line per printed step; COPY, WORKDIR and the rest are silent",
         %{repo: repo} = ctx do
      full_repo(repo)
      r = ensure(ctx, build: {0, @buildkit})
      assert r.status == 0

      lines = String.split(r.stderr, "\n", trim: true)

      assert lines == [
               "autonomous: image    #{tag(r)} building (first image of this segment)",
               "autonomous: step     packages: libpq-dev pkg-config",
               "autonomous: step     mise: curl -fsSL https://mise.run | sh",
               "autonomous: step     mise: mise install",
               "autonomous: step     setup: corepack enable",
               "autonomous: step     permissions",
               "autonomous: step     permissions check",
               "autonomous: step     agent CLI check",
               "autonomous: image    #{tag(r)} built"
             ]

      assert r.stdout == tag(r) <> "\n"
    end

    test "raw output goes to build.log only", %{repo: repo} = ctx do
      full_repo(repo)
      r = ensure(ctx, build: {0, @buildkit})
      assert File.read!(r.log) == @buildkit
      refute r.stderr =~ "secret-looking"
    end

    test "legacy builder `Step k/n :` lines map the same way", %{repo: repo} = ctx do
      seed!(repo)

      legacy = """
      Step 1/8 : FROM autonomous-dev:local
      Step 2/8 : USER root
      Step 3/8 : LABEL a="b"
      Step 4/8 : RUN mkdir -p /opt/autonomous/home /opt/autonomous/target
      Step 5/9 : ENV AUTONOMOUS_TARGET_PATH=""
      Step 6/9 : RUN mkdir -p /opt/autonomous && chmod -R a+rX /opt/autonomous
      Step 7/9 : RUN setpriv
      """

      r = ensure(ctx, build: {0, legacy})
      assert r.stderr =~ "autonomous: step     permissions\n"
      assert r.stderr =~ "autonomous: step     agent CLI check"
      assert length(String.split(r.stderr, "step     ")) == 3
    end

    # Feature 073: the legacy builder counts ENV, so ordinals after a moved line shift.
    test "legacy ordinals shifted by the moved ENV lines still resolve to the manager steps",
         %{repo: repo} = ctx do
      full_repo(repo)

      # Only the two ordinals the manager `RUN` steps have once both ENV lines precede them.
      legacy = """
      Step 8/18 : RUN ["/usr/bin/env", "curl"]
      Step 11/18 : RUN ["/usr/bin/env", "mise"]
      """

      r = ensure(ctx, build: {0, legacy})
      assert r.status == 0

      assert for("autonomous: step     " <> label <- String.split(r.stderr, "\n"), do: label) == [
               "mise: curl -fsSL https://mise.run | sh",
               "mise: mise install"
             ]
    end

    test "the build runs as docker build --progress=plain with only declared files",
         %{
           repo: repo
         } = ctx do
      full_repo(repo)
      File.write!(Path.join(repo, "README.md"), "not declared")
      r = ensure(ctx)

      [build] = for "build " <> rest <- StubDocker.argvs(r.docker), do: rest

      assert build =~
               ~r/^--progress=plain -t autonomous-target-t-1a2b:[0-9a-f]{16} -f \S+\/Dockerfile \S+$/

      calls = StubDocker.calls(r.docker)
      assert calls =~ "ctx Dockerfile"
      assert calls =~ "ctx files/mise.toml"
      refute calls =~ "README.md"
    end
  end

  # ---- feature 054: --declared-out (T007) -------------------------------------------

  describe "--declared-out" do
    defp declared_path(%{base: base}), do: Path.join([base, "declared", "sub", "declared.json"])

    defp assert_declared(r, path, repo) do
      assert r.status == 0
      json = Jason.decode!(File.read!(path))
      assert json["tag"] == String.trim(r.stdout)
      assert json["tag"] == plan(repo)["tag"]
      assert json["version"] == 1
      assert json["apt"] == ["libpq-dev", "pkg-config"]
      assert json["setup_count"] == 1

      assert json["managers"] == [
               %{
                 "name" => "mise",
                 "files" => ["mise.toml"],
                 "path" => ["/opt/mise/shims", "/opt/mise/bin"],
                 "env" => [["MISE_DATA_DIR", "/opt/mise"]]
               }
             ]

      raw = File.read!(path)
      refute raw =~ "corepack"
      refute raw =~ "mise.run"
      refute raw =~ "mise install"
      refute Map.has_key?(json, "setup")
      assert {:ok, %File.Stat{mode: mode}} = File.stat(path)
      assert Bitwise.band(mode, 0o777) == 0o600
      assert {:ok, %File.Stat{mode: dir_mode}} = File.stat(Path.dirname(path))
      assert Bitwise.band(dir_mode, 0o777) == 0o700
      json
    end

    test "reuse path writes the file before the tag is printed", %{repo: repo} = ctx do
      full_repo(repo)
      t = plan(repo)["tag"]
      path = declared_path(ctx)
      r = ensure(ctx, target_images: [t], declared_out: path)
      assert_declared(r, path, repo)
    end

    test "build path writes the file", %{repo: repo} = ctx do
      full_repo(repo)
      path = declared_path(ctx)
      r = ensure(ctx, declared_out: path)
      assert_declared(r, path, repo)
    end

    test "a file declaring only version = 1 gets every key with empty values",
         %{repo: repo} = ctx do
      write_target_file(repo, "version = 1\n")
      path = declared_path(ctx)
      r = ensure(ctx, declared_out: path)
      assert r.status == 0

      assert Jason.decode!(File.read!(path)) == %{
               "version" => 1,
               "tag" => String.trim(r.stdout),
               "apt" => [],
               "managers" => [],
               "setup_count" => 0,
               "capabilities" => %{
                 "web" => nil,
                 "desktop" => false,
                 "android" => false,
                 "docker" => false
               }
             }
    end

    # Feature 073: moving a manager's ENV lines changes the image only.
    test "validation and the declared managers are unchanged for two managers",
         %{repo: repo} = ctx do
      seed_two_manager!(repo)
      assert run_target_file(repo) == {0, ""}

      path = declared_path(ctx)
      assert ensure(ctx, declared_out: path).status == 0

      assert Jason.decode!(File.read!(path))["managers"] == [
               %{
                 "name" => "a",
                 "files" => ["a.toml"],
                 "path" => ["/opt/a/bin"],
                 "env" => [["A_HOME", "/opt/a"]]
               },
               %{
                 "name" => "b",
                 "files" => [],
                 "path" => ["/opt/b/bin"],
                 "env" => [["B_HOME", "/opt/b"]]
               }
             ]
    end

    test "a failed build writes nothing and removes a stale file", %{repo: repo} = ctx do
      full_repo(repo)
      path = declared_path(ctx)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "stale")
      r = ensure(ctx, declared_out: path, build: {1, "#9 ERROR: process x\n"})
      assert r.status == 84
      refute File.exists?(path)
    end

    test "without the option no file is written and stdout is unchanged",
         %{repo: repo, base: base} = ctx do
      full_repo(repo)
      r = ensure(ctx)
      assert r.status == 0
      assert r.stdout == plan(repo)["tag"] <> "\n"
      assert Path.wildcard(Path.join(base, "**/declared.json")) == []
    end
  end

  # ---- US2: normalization, reuse, what changed, lock (T021-T023) ------------------

  describe "normalization (SC-004)" do
    test "comment, whitespace and key-order edits keep the tag", %{repo: repo} do
      File.write!(Path.join(repo, "mise.toml"), "x = 1\n")

      write_target_file(repo, """
      version = 1
      [image]
      apt = ["a"]
      [[image.manager]]
      name = "m"
      install = ["true"]
      run = ["true"]
      files = ["mise.toml"]
      """)

      before = plan(repo)["tag"]

      write_target_file(repo, """
      # a comment
      version   = 1

      [image]
      apt = [ "a" ]   # trailing

      [[image.manager]]
      files   = ["mise.toml"]
      run = ["true"]
      install = ["true"]
      name = "m"
      """)

      assert plan(repo)["tag"] == before
    end

    test "a manager file change, [image] change, base change and reorders change the tag",
         %{repo: repo} do
      File.write!(Path.join(repo, "mise.toml"), "x = 1\n")

      toml = fn apt, order ->
        managers =
          for n <- order do
            ~s([[image.manager]]\nname = "#{n}"\ninstall = ["true"]\nrun = ["true"]\nfiles = ["mise.toml"]\n)
          end

        "version = 1\n[image]\napt = #{apt}\n" <> Enum.join(managers, "\n")
      end

      write_target_file(repo, toml.(~s(["a", "b"]), ["m", "n"]))
      base = plan(repo)["tag"]

      File.write!(Path.join(repo, "mise.toml"), "x = 2\n")
      refute plan(repo)["tag"] == base
      File.write!(Path.join(repo, "mise.toml"), "x = 1\n")
      assert plan(repo)["tag"] == base

      write_target_file(repo, toml.(~s(["a", "c"]), ["m", "n"]))
      refute plan(repo)["tag"] == base

      write_target_file(repo, toml.(~s(["a", "b"]), ["n", "m"]))
      refute plan(repo)["tag"] == base

      write_target_file(repo, toml.(~s(["a", "b"]), ["m", "n"]))
      assert plan(repo)["tag"] == base
      refute plan(repo, @segment, "sha256:other")["tag"] == base
    end

    test "tables outside [image] do not change the tag", %{repo: repo} do
      write_target_file(repo, "version = 1\n")
      before = plan(repo)["tag"]
      write_target_file(repo, "version = 1\n[run]\nsomething = [\"x\"]\n")
      assert plan(repo)["tag"] == before
    end
  end

  describe "reuse and what changed" do
    test "an existing tag is reused: no build, tag on stdout", %{repo: repo} = ctx do
      full_repo(repo)
      t = plan(repo)["tag"]
      r = ensure(ctx, target_images: [t])

      assert r.status == 0
      assert r.stdout == t <> "\n"
      assert r.stderr == "autonomous: image    #{t} reused\n"
      assert Enum.filter(StubDocker.argvs(r.docker), &String.starts_with?(&1, "build ")) == []
    end

    defp labels_json(plan, overrides) do
      plan["labels"]
      |> Map.merge(overrides)
      |> Jason.encode!()
    end

    test "lists the categories that differ from the newest other image", %{repo: repo} = ctx do
      full_repo(repo)
      p = plan(repo)
      old = "autonomous-target-t-1a2b:0000000000000000"
      older = "autonomous-target-t-1a2b:1111111111111111"

      meta = %{
        old =>
          "2026-01-02T00:00:00Z|" <>
            labels_json(p, %{
              "dev.autonomous.target.packages" => "x",
              "dev.autonomous.target.managers" => "y"
            }),
        older =>
          "2026-01-01T00:00:00Z|" <> labels_json(p, %{"dev.autonomous.target.setup" => "z"})
      }

      r =
        ensure(ctx,
          target_images: [old, older],
          target_ls: [older, old],
          target_meta: meta
        )

      assert r.stderr =~
               "image    #{p["tag"]} building (changed: packages, manager files)\n"
    end

    test "a new generator version alone reads as image recipe", %{repo: repo} = ctx do
      full_repo(repo)
      p = plan(repo)
      old = "autonomous-target-t-1a2b:0000000000000000"

      r =
        ensure(ctx,
          target_images: [old],
          target_ls: [old],
          target_meta: %{old => "2026-01-02T00:00:00Z|" <> labels_json(p, %{})}
        )

      assert r.stderr =~ "building (changed: image recipe)\n"
    end

    # Feature 073: generator 2 makes every image built by generator 1 stale, once.
    test "an image built by generator 1 is not reused after 073", %{repo: repo} = ctx do
      full_repo(repo)
      p = plan(repo)
      # The generator-1 hash of the same file (`canonical/1` sorts keys, as the script does).
      old_hash = sha(canonical(%{p["inputs"] | "generator" => 1}))

      old = p["repository"] <> ":" <> String.slice(old_hash, 0, 16)
      refute old == p["tag"]

      first =
        ensure(ctx,
          target_images: [old],
          target_ls: [old],
          target_meta: %{old => "2026-01-02T00:00:00Z|" <> labels_json(p, %{})}
        )

      assert first.status == 0
      assert first.stderr =~ "building (changed: image recipe)\n"
      assert Enum.any?(StubDocker.argvs(first.docker), &String.starts_with?(&1, "build "))

      # The stub keeps no state between calls, so the new tag is seeded explicitly.
      File.rm!(Path.join(ctx.base, "docker.log"))
      second = ensure(ctx, target_images: [old, p["tag"]])

      assert second.stderr =~ "#{p["tag"]} reused\n"

      assert Enum.filter(StubDocker.argvs(second.docker), &String.starts_with?(&1, "build ")) ==
               []
    end

    test "a changed base is named", %{repo: repo} = ctx do
      full_repo(repo)
      p = plan(repo)
      old = "autonomous-target-t-1a2b:0000000000000000"

      r =
        ensure(ctx,
          target_images: [old],
          target_ls: [old],
          target_meta: %{
            old =>
              "2026-01-02T00:00:00Z|" <>
                labels_json(p, %{"dev.autonomous.target.base" => "sha256:old"})
          }
        )

      assert r.stderr =~ "building (changed: base)\n"
    end

    test "no previous image reads first image of this segment", %{repo: repo} = ctx do
      full_repo(repo)
      r = ensure(ctx)
      assert r.stderr =~ "building (first image of this segment)\n"
    end
  end

  describe "build lock" do
    test "a held lock prints the wait line, then the build proceeds",
         %{repo: repo, base: base} = ctx do
      seed!(repo)
      lock = Path.join([base, "state", "target-images", @segment, "build.lock"])
      ready = Path.join(base, "lock.ready")
      File.mkdir_p!(Path.dirname(lock))

      holder =
        Task.async(fn ->
          System.cmd("python3", [
            "-I",
            "-c",
            """
            import fcntl, sys, time
            f = open(sys.argv[1], "a")
            fcntl.flock(f, fcntl.LOCK_EX)
            open(sys.argv[2], "w").close()
            time.sleep(1.5)
            """,
            lock,
            ready
          ])
        end)

      wait_for(ready)
      r = ensure(ctx)
      Task.await(holder)

      assert r.status == 0

      assert String.starts_with?(
               r.stderr,
               "autonomous: waiting for another start of this target to build its image\n"
             )
    end

    test "a second ensure after the first build reuses", %{repo: repo} = ctx do
      seed!(repo)
      first = ensure(ctx)
      assert first.stderr =~ "building"
      second = ensure(ctx, keep_stub: true)
      assert second.stderr =~ "reused"
      assert second.stdout == first.stdout
      assert Enum.count(StubDocker.argvs(second.docker), &String.starts_with?(&1, "build ")) == 1
    end

    test "segments use separate lock files", %{repo: repo} = ctx do
      seed!(repo)
      ensure(ctx, segment: "seg-a")
      ensure(ctx, segment: "seg-b", keep_stub: true)
      root = Path.join([ctx.base, "state", "target-images"])
      assert File.exists?(Path.join([root, "seg-a", "build.lock"]))
      assert File.exists?(Path.join([root, "seg-b", "build.lock"]))
    end
  end

  defp wait_for(path, tries \\ 100) do
    cond do
      File.exists?(path) -> :ok
      tries == 0 -> flunk("timed out waiting for #{path}")
      true -> Process.sleep(50) && wait_for(path, tries - 1)
    end
  end

  # ---- US3: failure block (T029) --------------------------------------------------

  describe "failed build" do
    defp setup_toml(repo, setup) do
      write_target_file(repo, """
      version = 1
      [image]
      setup = #{Jason.encode!(setup)}
      """)
    end

    test "names the failing setup step, tails the log, exits 84", %{repo: repo} = ctx do
      setup_toml(repo, ["make bootstrap"])

      out = """
      #4 [1/8] FROM docker.io/library/autonomous-dev:local@sha256:aa
      #4 DONE 0.0s
      #6 [2/6] RUN mkdir -p /opt/autonomous/home /opt/autonomous/target
      #6 DONE 0.2s
      #7 [3/6] RUN ["/usr/bin/env", "make"]
      #7 0.3 make: *** boom
      #7 ERROR: process "make bootstrap" did not complete successfully: exit code: 2
      """

      r = ensure(ctx, build: {1, out})
      assert r.status == 84
      assert r.stdout == ""
      assert r.stderr =~ "autonomous: image build failed at step: setup: make bootstrap\n"
      assert r.stderr =~ "autonomous: last 40 lines of build output:\n"
      assert r.stderr =~ "#7 0.3 make: *** boom\n"
      assert r.stderr =~ "autonomous: full build log: #{r.log}\n"

      assert String.ends_with?(
               r.stderr,
               "autonomous: nothing was started; fix .autonomous.toml and retry\n"
             )

      refute Enum.any?(StubDocker.argvs(r.docker), &String.starts_with?(&1, "image rm"))
    end

    test "BuildKit pads ordinals below ten; the failing step is still named",
         %{repo: repo} = ctx do
      setup_toml(repo, ["false"])

      out = """
      #4 [ 1/10] FROM docker.io/library/autonomous-dev:local@sha256:aa
      #4 DONE 0.0s
      #6 [ 2/10] RUN mkdir -p /opt/autonomous/home /opt/autonomous/target
      #6 DONE 0.2s
      #7 [ 3/10] RUN ["/usr/bin/env", "HOME=/opt/autonomous/home", "/bin/sh", "-ec", "false"]
      #7 ERROR: process did not complete successfully: exit code: 1
      """

      r = ensure(ctx, build: {1, out})
      assert r.status == 84
      assert r.stderr =~ "autonomous: image build failed at step: setup: false\n"
    end

    test "packages and manager commands are named", %{repo: repo} = ctx do
      write_target_file(repo, """
      version = 1
      [image]
      apt = ["libpq-dev"]
      [[image.manager]]
      name = "mise"
      install = ["curl x"]
      run = ["mise install"]
      """)

      # [1] FROM, [2] mkdir, [3] packages, [4] install, [5] WORKDIR, [6] run
      pkg = ensure(ctx, build: {1, "#9 [3/9] RUN apt-get\n#9 ERROR: process x\n"})
      assert pkg.stderr =~ "failed at step: packages: libpq-dev\n"

      inst = ensure(ctx, build: {1, "#9 [4/9] RUN x\n#9 ERROR: process x\n"})
      assert inst.stderr =~ "failed at step: mise: curl x\n"

      run = ensure(ctx, build: {1, "#9 [6/9] RUN x\n#9 ERROR: process x\n"})
      assert run.stderr =~ "failed at step: mise: mise install\n"
    end

    test "without an ERROR vertex the last started unfinished step is named",
         %{repo: repo} = ctx do
      setup_toml(repo, ["make bootstrap"])

      out = """
      #6 [2/6] RUN mkdir
      #6 DONE 0.2s
      #7 [3/6] RUN ["/usr/bin/env", "make"]
      #7 0.3 killed
      """

      assert ensure(ctx, build: {1, out}).stderr =~ "failed at step: setup: make bootstrap\n"
    end

    test "legacy builder failures use the last started step", %{repo: repo} = ctx do
      setup_toml(repo, ["make bootstrap"])

      out = """
      Step 4/9 : RUN mkdir
      Step 5/9 : RUN make
      The command returned a non-zero code: 2
      """

      assert ensure(ctx, build: {1, out}).stderr =~ "failed at step: setup: make bootstrap\n"
    end

    test "an unmappable failure reads build", %{repo: repo} = ctx do
      seed!(repo)
      r = ensure(ctx, build: {1, "something exploded\n"})
      assert r.status == 84
      assert r.stderr =~ "failed at step: build\n"
    end

    test "only the last 40 lines are shown", %{repo: repo} = ctx do
      seed!(repo)
      out = Enum.map_join(1..60, "", &"line #{&1}\n")
      r = ensure(ctx, build: {1, out})

      assert r.stderr =~ "line 60\n"
      assert r.stderr =~ "line 21\n"
      refute r.stderr =~ "line 20\n"
      assert File.read!(r.log) == out
    end

    test "a following ensure builds again", %{repo: repo} = ctx do
      seed!(repo)
      assert ensure(ctx, build: {1, "boom\n"}).status == 84
      r = ensure(ctx)
      assert r.status == 0
      assert r.stderr =~ "building"
    end
  end

  # ---- US4: permissions (T033) ----------------------------------------------------

  describe "permissions steps" do
    test "permissions is always present, the check only with path entries", %{repo: repo} = ctx do
      seed!(repo)
      {:ok, df} = ensure(ctx).dockerfile
      assert df =~ "RUN mkdir -p /opt/autonomous && chmod -R a+rX /opt/autonomous\n"
      refute df =~ "permissions miss"

      full_repo(repo)
      {:ok, df} = ensure(ctx).dockerfile
      assert df =~ "permissions miss"
    end

    test "the check runs as 65534 over each path entry", %{repo: repo} = ctx do
      full_repo(repo)
      {:ok, df} = ensure(ctx).dockerfile

      [json] = Regex.run(~r/^RUN (\[.*permissions miss.*)$/m, df, capture: :all_but_first)
      script = json |> Jason.decode!() |> List.last()

      setpriv = "setpriv --reuid=65534 --regid=65534 --clear-groups"
      assert script =~ "#{setpriv} test -x /opt/mise/shims"
      assert script =~ "#{setpriv} test -x /opt/mise/bin"
      assert script =~ ~s(for f in /opt/mise/shims/*; do)
      assert script =~ ~s(#{setpriv} test -x "$f")
    end

    test "path entries with shell metacharacters are quoted", %{repo: repo} = ctx do
      write_target_file(repo, """
      version = 1
      [[image.manager]]
      name = "m"
      install = ["true"]
      run = ["true"]
      path = ["/opt/a b/bin;x"]
      """)

      {:ok, df} = ensure(ctx).dockerfile
      [json] = Regex.run(~r/^RUN (\[.*permissions miss.*)$/m, df, capture: :all_but_first)
      assert json |> Jason.decode!() |> List.last() =~ "test -x '/opt/a b/bin;x'"
    end

    test "a permission miss names the entry and file", %{repo: repo} = ctx do
      full_repo(repo)

      out = """
      #11 [10/11] RUN check
      #11 0.2 permissions miss /opt/mise/bin: /opt/mise/bin/mise
      #11 ERROR: process x did not complete successfully: exit code: 1
      """

      r = ensure(ctx, build: {1, out})
      assert r.status == 84

      assert r.stderr =~
               "failed at step: permissions: /opt/mise/bin: /opt/mise/bin/mise\n"
    end

    test "the check script passes for a world-executable tree and fails for a private file",
         %{base: base} do
      # Runs the generated check as the current user, with `setpriv` replaced by a pass-through
      # that denies one file, to prove the failure line format and exit code.
      code = """
      import importlib.util, subprocess, sys
      spec = importlib.util.spec_from_file_location("ti", sys.argv[1])
      m = importlib.util.module_from_spec(spec)
      spec.loader.exec_module(m)
      script = m.permissions_check([sys.argv[2]]).replace(m.SETPRIV, "stub")
      r = subprocess.run(["/bin/sh", "-ec", script], capture_output=True, text=True,
                         env={"PATH": sys.argv[3] + ":/usr/bin:/bin"})
      print(r.returncode)
      print(r.stderr.strip())
      """

      dir = Path.join(base, "tool")
      bin = Path.join(base, "stubbin")
      File.mkdir_p!(dir)
      File.mkdir_p!(bin)
      File.write!(Path.join(dir, "ok"), "#!/bin/sh\n")
      File.write!(Path.join(dir, "bad"), "#!/bin/sh\n")
      File.write!(Path.join(dir, "data"), "x")
      File.chmod!(Path.join(dir, "ok"), 0o755)
      File.chmod!(Path.join(dir, "bad"), 0o755)

      stub = Path.join(bin, "stub")

      File.write!(stub, """
      #!/bin/sh
      # stub test -x <path>: deny files named bad
      shift
      case "$2" in */bad) exit 1 ;; esac
      exec test "$@"
      """)

      File.chmod!(stub, 0o755)

      {out, 0} = System.cmd("python3", ["-I", "-c", code, @script, dir, bin])
      [rc, err] = String.split(out, "\n", parts: 2, trim: true)
      assert rc == "1"
      assert String.trim(err) == "permissions miss #{dir}: #{dir}/bad"

      File.chmod!(Path.join(dir, "bad"), 0o644)
      {out, 0} = System.cmd("python3", ["-I", "-c", code, @script, dir, bin])
      assert String.starts_with?(out, "0\n")
    end
  end

  describe "build isolation (FR-008, FR-009)" do
    test "the build argv carries no secret, ssh, build arg, extra context, mount or network",
         %{repo: repo} = ctx do
      full_repo(repo)
      r = ensure(ctx)

      [argv] = Enum.filter(StubDocker.argvs(r.docker), &String.starts_with?(&1, "build "))

      assert argv =~
               ~r/^build --progress=plain -t autonomous-target-t-1a2b:[0-9a-f]{16} -f \S+\/Dockerfile \S+$/

      for flag <- ~w(--secret --ssh --build-arg --build-context --network --volume --mount -v) do
        # Whole tokens only: the random temp context path (`…-image-vdh9…`) can contain
        # a flag as a substring.
        refute argv =~ ~r/(^|\s)#{Regex.escape(flag)}(=|\s|$)/
      end
    end

    test "with registries the only addition is one --secret id=<name>,env=<VAR> each (feature 060)",
         %{repo: repo} = ctx do
      full_repo(repo)
      write_target_file(repo, @full <> @registries)
      r = ensure(ctx, env: @registry_env)

      [argv] = Enum.filter(StubDocker.argvs(r.docker), &String.starts_with?(&1, "build "))

      assert argv =~
               ~r/^build --progress=plain --secret id=internal-npm,env=AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM --secret id=maven-central,env=AUTONOMOUS_REGISTRY_TOKEN_MAVEN_CENTRAL -t autonomous-target-t-1a2b:[0-9a-f]{16} -f \S+\/Dockerfile \S+$/

      for flag <- ~w(--ssh --build-arg --build-context --network --volume --mount -v) do
        # Whole tokens only: the random temp context path (`…-image-vdh9…`) can contain
        # a flag as a substring.
        refute argv =~ ~r/(^|\s)#{Regex.escape(flag)}(=|\s|$)/
      end

      refute argv =~ "npm-secret-1234"
      refute StubDocker.calls(r.docker) =~ "npm-secret-1234"
    end

    test "the Dockerfile has no syntax directive, ARG or mount", %{repo: repo} = ctx do
      full_repo(repo)
      {:ok, df} = ensure(ctx).dockerfile

      refute df =~ "# syntax="
      refute df =~ ~r/^ARG /m
      refute df =~ "--mount"
    end

    test "the context holds the Dockerfile, the step table and declared files only",
         %{repo: repo} = ctx do
      full_repo(repo)
      File.write!(Path.join(repo, "README.md"), "hello")
      File.mkdir_p!(Path.join(repo, "secrets"))
      File.write!(Path.join(repo, "secrets/key"), "k")

      r = ensure(ctx)

      listed = for "ctx " <> f <- String.split(StubDocker.calls(r.docker), "\n"), do: f
      assert Enum.sort(listed) == ["Dockerfile", "files/mise.toml", "steps.json"]
    end

    test "manager files keep their repository-relative path", %{repo: repo} = ctx do
      File.mkdir_p!(Path.join(repo, "tools/node"))
      File.write!(Path.join(repo, "tools/node/.nvmrc"), "22\n")

      write_target_file(repo, """
      version = 1
      [[image.manager]]
      name = "nvm"
      install = ["true"]
      run = ["true"]
      files = ["tools/node/.nvmrc"]
      """)

      r = ensure(ctx)
      assert StubDocker.calls(r.docker) =~ "ctx files/tools/node/.nvmrc\n"
      {:ok, df} = r.dockerfile

      assert df =~
               ~s(COPY ["files/tools/node/.nvmrc", "/opt/autonomous/target/tools/node/.nvmrc"])
    end

    defp leftovers(dir),
      do: dir |> File.ls!() |> Enum.filter(&String.starts_with?(&1, "autonomous-target-image-"))

    test "the context directory is removed after success and after failure",
         %{repo: repo, base: base} = ctx do
      full_repo(repo)
      tmp = Path.join(base, "tmp")
      File.mkdir_p!(tmp)

      assert ensure(ctx, env: [{"TMPDIR", tmp}]).status == 0
      assert leftovers(tmp) == []

      assert ensure(ctx, build: {1, "#5 ERROR: x\n"}, env: [{"TMPDIR", tmp}]).status == 84
      assert leftovers(tmp) == []
    end

    test "the context directory is removed when the build is terminated",
         %{repo: repo, base: base} do
      full_repo(repo)
      tmp = Path.join(base, "tmp")
      bin = Path.join(base, "slowbin")
      File.mkdir_p!(tmp)
      File.mkdir_p!(bin)
      started = Path.join(base, "started")

      File.write!(Path.join(bin, "docker"), """
      #!/bin/sh
      case "$1 $2" in
        "image inspect")
          case "$*" in
            *"{{.Id}}"*) echo sha256:basebase ;;
            *"Config.User"*) echo "autonomous|/app" ;;
            *) exit 1 ;;
          esac
          exit 0 ;;
        "image ls") exit 0 ;;
      esac
      if [ "$1" = build ]; then touch "#{started}"; exec sleep 30; fi
      exit 0
      """)

      File.chmod!(Path.join(bin, "docker"), 0o755)

      port =
        Port.open({:spawn_executable, System.find_executable("python3")}, [
          :exit_status,
          :stderr_to_stdout,
          args: [
            "-I",
            @script,
            "ensure",
            "--repo",
            repo,
            "--segment",
            @segment,
            "--base",
            "autonomous-dev:local",
            "--state-root",
            Path.join(base, "state")
          ],
          env: [
            {~c"PATH", String.to_charlist(bin <> ":" <> System.get_env("PATH"))},
            {~c"TMPDIR", String.to_charlist(tmp)}
          ]
        ])

      {:os_pid, os_pid} = Port.info(port, :os_pid)
      wait_for(started)
      assert leftovers(tmp) != []

      {_, 0} = System.cmd("kill", ["-TERM", Integer.to_string(os_pid)])

      assert_receive {^port, {:exit_status, status}}, 10_000
      assert status != 0
      assert leftovers(tmp) == []
    end
  end

  describe "cleanup of older images (FR-016, FR-018)" do
    @old1 "autonomous-target-t-1a2b:1111111111111111"
    @old2 "autonomous-target-t-1a2b:2222222222222222"

    defp meta(refs), do: Map.new(refs, &{&1, "2026-01-01T00:00:00Z|{}"})

    defp rm_calls(r),
      do: Enum.filter(StubDocker.argvs(r.docker), &String.starts_with?(&1, "image rm"))

    test "removes the other unused images of the segment after a successful build",
         %{repo: repo} = ctx do
      full_repo(repo)

      r =
        ensure(ctx,
          target_images: [@old1, @old2],
          target_ls: [@old1, @old2],
          target_meta: meta([@old1, @old2])
        )

      assert r.status == 0
      assert rm_calls(r) == ["image rm #{@old1}", "image rm #{@old2}"]
      assert r.stderr =~ "autonomous: image    removed #{@old1}\n"
      assert r.stderr =~ "autonomous: image    removed #{@old2}\n"
    end

    test "never uses -f and never removes the new image", %{repo: repo} = ctx do
      full_repo(repo)
      t = plan(repo)["tag"]

      r =
        ensure(ctx, target_images: [@old1], target_ls: [@old1, t], target_meta: meta([@old1, t]))

      assert rm_calls(r) == ["image rm #{@old1}"]
      refute Enum.any?(StubDocker.argvs(r.docker), &(&1 =~ ~r/image rm .*-f|image rm -f/))
    end

    test "keeps an image a container uses", %{repo: repo} = ctx do
      full_repo(repo)

      r =
        ensure(ctx,
          target_images: [@old1, @old2],
          target_ls: [@old1, @old2],
          target_meta: meta([@old1, @old2]),
          in_use: [@old1]
        )

      assert rm_calls(r) == ["image rm #{@old2}"]
      refute r.stderr =~ "removed #{@old1}"
    end

    test "selects by the segment's labels only", %{repo: repo} = ctx do
      full_repo(repo)
      r = ensure(ctx, target_images: [@old1], target_ls: [@old1], target_meta: meta([@old1]))

      lists =
        Enum.filter(StubDocker.argvs(r.docker), &String.starts_with?(&1, "image ls --filter"))

      assert lists != []

      for ls <- lists do
        assert ls =~ "label=dev.autonomous.kind=target-image"
        assert ls =~ "label=dev.autonomous.segment=#{@segment}"
      end
    end

    test "a removal failure warns and keeps exit 0", %{repo: repo} = ctx do
      full_repo(repo)

      r =
        ensure(ctx,
          target_images: [@old1],
          target_ls: [@old1],
          target_meta: meta([@old1]),
          image_rm_exit: 1
        )

      assert r.status == 0
      assert r.stdout == tag(r) <> "\n"

      assert r.stderr =~
               "autonomous: warning: could not remove #{@old1}; it stays until stop --purge\n"
    end

    test "a failed build and a reuse remove nothing", %{repo: repo} = ctx do
      full_repo(repo)
      t = plan(repo)["tag"]

      failed =
        ensure(ctx,
          target_images: [@old1],
          target_ls: [@old1],
          target_meta: meta([@old1]),
          build: {1, "#3 ERROR\n"}
        )

      assert failed.status == 84
      assert rm_calls(failed) == []

      reused =
        ensure(ctx,
          target_images: [@old1, t],
          target_ls: [@old1, t],
          target_meta: meta([@old1, t])
        )

      assert reused.status == 0
      assert rm_calls(reused) == []
    end
  end

  defp tag(%{stdout: out}) when out != "", do: String.trim(out)

  defp tag(%{stderr: err}) do
    [_, tag] = Regex.run(~r/image    (\S+) building/, err)
    tag
  end

  # ---- capabilities (feature 055) -------------------------------------------------

  @golden Path.expand("../fixtures/capabilities/golden_tag.json", __DIR__)

  # A temp copy of the scripts the Python needs, so a recipe can be edited without touching
  # the tree. Returns the copy's `target_image.py` path.
  defp scripts_copy(base) do
    src = Path.expand("../../scripts", __DIR__)
    dest = Path.join(base, "scripts_copy")
    File.mkdir_p!(dest)

    for f <- ~w(target_image.py target_file.py capabilities.py volumes.py),
        do: File.cp!(Path.join(src, f), Path.join(dest, f))

    File.cp_r!(Path.join(src, "capabilities"), Path.join(dest, "capabilities"))
    Path.join(dest, "target_image.py")
  end

  defp caps_file(body), do: "version = 1\n[image.capabilities]\n" <> body

  defp run_instruction(dockerfile, fragment) do
    dockerfile
    |> String.split("\n", trim: true)
    |> Enum.find(&(String.starts_with?(&1, "RUN [") and String.contains?(&1, fragment)))
  end

  describe "capabilities: identity (FR-010, FR-013, SC-004, SC-005)" do
    test "no table, an empty table and an all-false table give the pre-055 tag", %{repo: repo} do
      golden = @golden |> File.read!() |> Jason.decode!()
      base_toml = golden["target_file"]

      write_target_file(repo, base_toml)
      assert plan(repo, golden["segment"], golden["base_id"])["tag"] == golden["tag"]

      for table <- [
            "[image.capabilities]\n",
            "[image.capabilities]\nweb = false\ndesktop = false\nandroid = false\ndocker = false\n"
          ] do
        write_target_file(repo, base_toml <> "\n" <> table)
        p = plan(repo, golden["segment"], golden["base_id"])
        assert p["tag"] == golden["tag"], table
        refute Map.has_key?(p["inputs"], "capabilities")
        refute Map.has_key?(p["inputs"]["image"], "capabilities")
      end
    end

    test "a capability in use changes the tag and enters the inputs with its recipe digest",
         %{repo: repo} do
      write_target_file(repo, "version = 1\n")
      none = plan(repo)

      write_target_file(repo, caps_file(~s(web = { playwright = "1.49.1" }\n)))
      web = plan(repo)
      refute web["tag"] == none["tag"]

      recipe = File.read!(Path.expand("../../scripts/capabilities/web.sh", __DIR__))

      digest =
        sha(
          canonical(%{
            "script" => sha(recipe),
            "env" => [
              ["PLAYWRIGHT_BROWSERS_PATH", "/opt/ms-playwright"],
              ["PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD", "1"],
              ["NODE_PATH", "/usr/lib/node_modules"]
            ]
          })
        )

      assert web["inputs"]["capabilities"] == [["web", %{"playwright" => "1.49.1"}, digest]]
      assert web["inputs"]["generator"] == 2

      write_target_file(repo, caps_file(~s(web = { playwright = "1.49.2" }\n)))
      refute plan(repo)["tag"] == web["tag"]
    end

    test "the capabilities label is always present: the digest of [] when none is on",
         %{repo: repo} do
      write_target_file(repo, "version = 1\n")
      none = plan(repo)
      assert none["labels"]["dev.autonomous.target.capabilities"] == sha("[]")
      assert none["categories"]["capabilities"] == sha("[]")

      write_target_file(repo, caps_file(~s(web = { playwright = "1.49.1" }\n)))
      web = plan(repo)

      assert web["labels"]["dev.autonomous.target.capabilities"] ==
               sha(canonical(web["inputs"]["capabilities"]))
    end

    test "a recipe edit rebuilds only a target that uses the recipe", %{base: base, repo: repo} do
      script = scripts_copy(base)
      recipe = Path.join(Path.dirname(script), "capabilities/web.sh")

      write_target_file(repo, caps_file(~s(web = { playwright = "1.49.1" }\n)))
      before = plan(repo)["tag"]
      assert plan(repo, @segment, "sha256:basebase", script)["tag"] == before

      File.write!(recipe, File.read!(recipe) <> "# edited\n")
      refute plan(repo, @segment, "sha256:basebase", script)["tag"] == before

      # `web` off: the recipe is never read, so even a missing file changes nothing.
      write_target_file(repo, "version = 1\n")
      unused = plan(repo)["tag"]
      File.rm!(recipe)
      assert plan(repo, @segment, "sha256:basebase", script)["tag"] == unused
    end

    test "[run], [[volume]] and [[registry]] tables do not change the tag (FR-013)", %{repo: repo} do
      extra = """

      [run]
      something = ["x"]

      [run.harness]
      default = "claude"
      implement = "claude"

      [[volume]]
      name = "v"

      [[registry]]
      name = "internal-npm"
      ecosystem = "npm"
      url = "https://npm.example.internal/"
      """

      for body <- ["version = 1\n", caps_file(~s(web = { playwright = "1.49.1" }\n))] do
        write_target_file(repo, body)
        before = plan(repo)["tag"]
        File.write!(Path.join(repo, ".autonomous.toml"), body <> extra)
        assert plan(repo)["tag"] == before
      end
    end
  end

  describe "capabilities: a recipe change rebuilds the image (FR-010, SC-005)" do
    @old_image "autonomous-target-t-1a2b:0000000000000000"

    defp previous_image(ctx, plan, overrides, drop \\ []) do
      labels = plan["labels"] |> Map.merge(overrides) |> Map.drop(drop) |> Jason.encode!()

      [
        target_images: [@old_image],
        target_ls: [@old_image],
        target_meta: %{@old_image => "2026-01-02T00:00:00Z|" <> labels}
      ]
      |> then(&{ctx, &1})
    end

    test "an edited recipe in use changes the tag and the start line says capabilities",
         %{base: base, repo: repo} = ctx do
      script = scripts_copy(base)
      recipe = Path.join(Path.dirname(script), "capabilities/web.sh")
      write_target_file(repo, caps_file(~s(web = { playwright = "1.49.1" }\n)))
      before = plan(repo, @segment, "sha256:basebase", script)

      File.write!(recipe, File.read!(recipe) <> "# edited\n")
      after_edit = plan(repo, @segment, "sha256:basebase", script)
      refute after_edit["tag"] == before["tag"]

      {ctx, opts} = previous_image(ctx, before, %{})
      r = ensure(ctx, [{:script, script} | opts])

      assert r.status == 0
      assert r.stderr =~ "image    #{after_edit["tag"]} building (changed: capabilities)\n"
    end

    test "an edit to a recipe that is not in use reuses the image",
         %{base: base, repo: repo} = ctx do
      script = scripts_copy(base)
      write_target_file(repo, caps_file(~s(web = { playwright = "1.49.1" }\n)))
      tag = plan(repo, @segment, "sha256:basebase", script)["tag"]

      android = Path.join(Path.dirname(script), "capabilities/android.sh")
      File.write!(android, File.read!(android) <> "# edited\n")
      assert plan(repo, @segment, "sha256:basebase", script)["tag"] == tag

      r = ensure(ctx, script: script, target_images: [tag])
      assert r.status == 0
      assert r.stderr == "autonomous: image    #{tag} reused\n"
    end

    test "two starts with the same file and recipes: the second is reused",
         %{base: base, repo: repo} = ctx do
      script = scripts_copy(base)
      write_target_file(repo, caps_file(~s(web = { playwright = "1.49.1" }\n)))
      tag = plan(repo, @segment, "sha256:basebase", script)["tag"]
      assert tag == plan(repo, @segment, "sha256:basebase", script)["tag"]

      r = ensure(ctx, script: script, target_images: [tag])
      assert r.stderr == "autonomous: image    #{tag} reused\n"
    end

    test "an image without the capabilities label compares as none in use",
         %{base: base, repo: repo} = ctx do
      script = scripts_copy(base)
      write_target_file(repo, "version = 1\n")
      p = plan(repo, @segment, "sha256:basebase", script)

      {ctx, opts} =
        previous_image(ctx, p, %{"dev.autonomous.target.setup" => "z"}, [
          "dev.autonomous.target.capabilities"
        ])

      r = ensure(ctx, [{:script, script} | opts])
      assert r.stderr =~ "building (changed: setup)\n"
      refute r.stderr =~ "capabilities"
    end

    test "changed categories are listed base, capabilities, packages, manager files, setup",
         %{repo: repo} = ctx do
      full_repo(repo)
      p = plan(repo)

      {ctx, opts} =
        previous_image(ctx, p, %{
          "dev.autonomous.target.base" => "a",
          "dev.autonomous.target.capabilities" => "b",
          "dev.autonomous.target.packages" => "c",
          "dev.autonomous.target.managers" => "d",
          "dev.autonomous.target.setup" => "e"
        })

      r = ensure(ctx, opts)

      assert r.stderr =~
               "building (changed: base, capabilities, packages, manager files, setup)\n"
    end
  end

  describe "capabilities: declared environment JSON (FR-022)" do
    test "always emits capabilities: web string or null and three booleans",
         %{repo: repo} = ctx do
      path = declared_path(ctx)

      write_target_file(repo, "version = 1\n")
      r = ensure(ctx, declared_out: path)
      assert r.status == 0
      json = Jason.decode!(File.read!(path))
      assert json["version"] == 1

      assert json["capabilities"] == %{
               "web" => nil,
               "desktop" => false,
               "android" => false,
               "docker" => false
             }

      write_target_file(
        repo,
        caps_file(~s(web = { playwright = "1.49.1" }\ndocker = true\n))
      )

      r = ensure(ctx, declared_out: path)
      assert r.status == 0
      raw = File.read!(path)
      json = Jason.decode!(raw)

      assert json["capabilities"] == %{
               "web" => "1.49.1",
               "desktop" => false,
               "android" => false,
               "docker" => true
             }

      assert json["version"] == 1
      refute raw =~ "npm"
      refute raw =~ "DOCKER_VERSION"
      refute raw =~ "PLAYWRIGHT_VERSION"
    end
  end

  describe "capabilities: a failed recipe build (FR-012)" do
    test "names the capability step and its version, tails the log, exits 84, removes nothing",
         %{repo: repo} = ctx do
      write_target_file(repo, caps_file(~s(web = { playwright = "9.9.9" }\n)))

      # [1] FROM, [2] mkdir, [3] the web recipe
      out = """
      #4 [1/5] FROM docker.io/library/autonomous-dev:local@sha256:aa
      #4 DONE 0.0s
      #6 [2/5] RUN mkdir -p /opt/autonomous/home /opt/autonomous/target
      #6 DONE 0.2s
      #7 [3/5] RUN ["/usr/bin/env", "HOME=/opt/autonomous/home", "PLAYWRIGHT_VERSION=9.9.9", "/bin/sh", "-ec", "..."]
      #7 0.3 npm error 404 Not Found - playwright@9.9.9
      #7 ERROR: process did not complete successfully: exit code: 1
      """

      r = ensure(ctx, build: {1, out})
      assert r.status == 84
      assert r.stdout == ""
      assert r.stderr =~ "autonomous: step     capability: web (playwright 9.9.9)\n"

      assert r.stderr =~
               "autonomous: image build failed at step: capability: web (playwright 9.9.9)\n"

      assert r.stderr =~ "autonomous: last 40 lines of build output:\n"
      assert r.stderr =~ "#7 0.3 npm error 404 Not Found - playwright@9.9.9\n"
      assert r.stderr =~ "autonomous: full build log: #{r.log}\n"

      assert String.ends_with?(
               r.stderr,
               "autonomous: nothing was started; fix .autonomous.toml and retry\n"
             )

      refute Enum.any?(StubDocker.argvs(r.docker), &String.starts_with?(&1, "image rm"))
    end
  end

  describe "capabilities: generated Dockerfile (FR-009)" do
    test "web emits its ENV and RUN right after mkdir and before packages",
         %{repo: repo} = ctx do
      write_target_file(
        repo,
        caps_file(~s(web = { playwright = "1.49.1" }\n)) <> "[image]\napt = [\"libpq-dev\"]\n"
      )

      r = ensure(ctx)
      assert r.status == 0, r.stderr
      {:ok, df} = r.dockerfile

      assert df =~
               ~s(ENV PLAYWRIGHT_BROWSERS_PATH="/opt/ms-playwright" PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD="1" NODE_PATH="/usr/lib/node_modules"\n)

      assert "RUN " <> json = run_instruction(df, "PLAYWRIGHT_VERSION=1.49.1")
      script = File.read!(Path.expand("../../scripts/capabilities/web.sh", __DIR__))

      assert Jason.decode!(json) == [
               "/usr/bin/env",
               "HOME=/opt/autonomous/home",
               "PLAYWRIGHT_VERSION=1.49.1",
               "/bin/sh",
               "-ec",
               script
             ]

      lines = String.split(df, "\n", trim: true)
      web_at = Enum.find_index(lines, &String.contains?(&1, "PLAYWRIGHT_VERSION=1.49.1"))
      env_at = Enum.find_index(lines, &String.starts_with?(&1, "ENV PLAYWRIGHT_BROWSERS_PATH"))
      pkg_at = Enum.find_index(lines, &String.contains?(&1, "apt-get update && apt-get install"))

      mkdir_at =
        Enum.find_index(lines, &String.starts_with?(&1, "RUN mkdir -p /opt/autonomous/home"))

      assert mkdir_at < env_at and env_at < web_at and web_at < pkg_at
    end

    test "step label names the Playwright version", %{repo: repo} = ctx do
      write_target_file(repo, caps_file(~s(web = { playwright = "1.49.1" }\n)))
      r = ensure(ctx)
      assert r.status == 0, r.stderr
      assert Enum.any?(r.steps, &(&1["label"] == "capability: web (playwright 1.49.1)"))
    end

    test "no capability on: no recipe ENV or RUN", %{repo: repo} = ctx do
      write_target_file(repo, "version = 1\n[image.capabilities]\nweb = false\n")
      r = ensure(ctx)
      assert r.status == 0, r.stderr
      {:ok, df} = r.dockerfile
      refute df =~ "PLAYWRIGHT"
      refute df =~ "capability:"
    end

    test "recipes come in the fixed order web, desktop, android, docker",
         %{base: base, repo: repo} = ctx do
      script = scripts_copy(base)
      dir = Path.join(Path.dirname(script), "capabilities")
      # Later slices own these scripts; stand-ins let the order be checked now.
      for n <- ~w(desktop android docker),
          do: File.write!(Path.join(dir, n <> ".sh"), "echo #{n}\n")

      write_target_file(
        repo,
        caps_file(
          ~s(docker = true\nandroid = true\ndesktop = true\nweb = { playwright = "1.49.1" }\n)
        )
      )

      r = ensure(ctx, script: script)
      assert r.status == 0, r.stderr
      {:ok, df} = r.dockerfile

      labels =
        for step <- r.steps,
            step["label"],
            String.starts_with?(step["label"], "capability:"),
            do: step["label"]

      assert labels == [
               "capability: web (playwright 1.49.1)",
               "capability: desktop",
               "capability: android",
               "capability: docker"
             ]

      assert df =~
               ~s(ENV ANDROID_HOME="/opt/android" ANDROID_SDK_ROOT="/opt/android" ANDROID_AVD_HOME="/opt/android/avd"\n)

      assert df =~
               ~s(ENV PATH="${PATH}:/opt/android/cmdline-tools/latest/bin:/opt/android/platform-tools:/opt/android/emulator"\n)
    end
  end

  describe "capabilities: engine subcommand (US2, T018)" do
    # `target_image.py engine` against the stub; stdout and stderr captured separately.
    defp engine(%{base: base} = _ctx, opts \\ []) do
      docker = StubDocker.install(base, opts)
      err = Path.join(base, "engine.err")
      state = Path.join(base, "state")

      {out, status} =
        System.cmd(
          "sh",
          [
            "-c",
            ~s(exec "$@" 2>"$ERR_FILE"),
            "sh",
            "python3",
            "-I",
            Keyword.get(opts, :script, @script),
            "engine"
          ] ++
            Keyword.get(opts, :args, [
              "--root",
              "/orch/root",
              "--segment",
              @segment,
              "--state-root",
              state,
              "--uid",
              "1000",
              "--gid",
              "1001"
            ]),
          env: [
            {"PATH", docker.bin <> ":" <> System.get_env("PATH")},
            {"ERR_FILE", err},
            {"PYTHONDONTWRITEBYTECODE", "1"}
          ]
        )

      %{
        status: status,
        stdout: out,
        stderr: File.read!(err),
        docker: docker,
        state: state,
        calls: File.read(docker.log) |> elem(1) |> to_string()
      }
    end

    test "builds with the fixed argv, logs, prints building and built, stdout empty",
         ctx do
      r = engine(ctx, missing_images: ["autonomous-engine:local"])
      assert r.status == 0, r.stderr
      assert r.stdout == ""
      assert r.stderr =~ "autonomous: image    autonomous-engine:local building\n"
      assert r.stderr =~ "autonomous: image    autonomous-engine:local built\n"

      assert r.calls =~
               "args=build --progress=plain --target engine --build-arg UID=1000 --build-arg GID=1001 " <>
                 "-t autonomous-engine:local -f /orch/root/Dockerfile /orch/root\n"

      assert File.exists?(Path.join([r.state, "target-images", @segment, "build.lock"]))
      assert File.exists?(Path.join([r.state, "target-images", @segment, "build.log"]))
    end

    test "an image already present is reused without a build", ctx do
      r = engine(ctx)
      assert r.status == 0, r.stderr
      assert r.stdout == ""
      assert r.stderr =~ "autonomous: image    autonomous-engine:local reused\n"
      refute r.calls =~ "args=build "
    end

    test "a failed build prints the failure block for step engine image and exits 84", ctx do
      r =
        engine(ctx, missing_images: ["autonomous-engine:local"], engine_build: {1, "boom line"})

      assert r.status == 84
      assert r.stdout == ""
      assert r.stderr =~ "autonomous: image build failed at step: engine image\n"
      assert r.stderr =~ "boom line"
      assert r.stderr =~ "autonomous: nothing was started; fix .autonomous.toml and retry\n"
      refute r.calls =~ "image rm"
    end

    test "a usage problem exits 2", ctx do
      r = engine(ctx, args: ["--root", "/x"])
      assert r.status == 2
      assert r.stdout == ""
    end
  end

  describe "capabilities: desktop and android recipes (US3, US4)" do
    test "desktop = true emits one capability: desktop RUN and no ENV",
         %{base: base, repo: repo} = ctx do
      write_target_file(repo, caps_file("desktop = true\n"))
      r = ensure(ctx, script: scripts_copy(base))
      assert r.status == 0, r.stderr
      {:ok, df} = r.dockerfile
      assert Enum.any?(r.steps, &(&1["label"] == "capability: desktop"))
      assert run_instruction(df, "xvfb")
      assert run_instruction(df, "websockify")
      refute df =~ ~r/^ENV (ANDROID|PLAYWRIGHT|NODE_PATH|PATH=)/m
      refute df =~ "PLAYWRIGHT"
    end

    test "android = true emits the ANDROID ENV lines, the PATH suffix and a labelled RUN",
         %{repo: repo} = ctx do
      write_target_file(repo, caps_file("android = true\n"))
      r = ensure(ctx)
      assert r.status == 0, r.stderr
      {:ok, df} = r.dockerfile

      assert df =~
               ~s(ENV ANDROID_HOME="/opt/android" ANDROID_SDK_ROOT="/opt/android" ANDROID_AVD_HOME="/opt/android/avd"\n)

      assert df =~
               ~s(ENV PATH="${PATH}:/opt/android/cmdline-tools/latest/bin:/opt/android/platform-tools:/opt/android/emulator"\n)

      assert Enum.any?(r.steps, &(&1["label"] == "capability: android"))
      assert run_instruction(df, "sdkmanager")
    end

    test "a manager env naming ANDROID_HOME is refused while android is on, accepted while off",
         %{repo: repo} do
      manager = """
      [[image.manager]]
      name = "m"
      install = ["true"]
      run = ["true"]
      env = { ANDROID_HOME = "/x" }
      """

      write_target_file(repo, "version = 1\n[image.capabilities]\nandroid = true\n" <> manager)
      {2, out} = run_target_file(repo)
      assert out =~ "ANDROID_HOME is set by image.capabilities.android"

      write_target_file(repo, "version = 1\n[image.capabilities]\nandroid = false\n" <> manager)
      {0, _} = run_target_file(repo)
    end

    test "docker = true emits a capability: docker RUN with the pinned versions",
         %{repo: repo} = ctx do
      write_target_file(repo, caps_file("docker = true\n"))
      r = ensure(ctx)
      assert r.status == 0, r.stderr
      {:ok, df} = r.dockerfile
      assert Enum.any?(r.steps, &(&1["label"] == "capability: docker"))
      assert run_instruction(df, "docker-compose")
    end
  end

  # ---- feature 060: private registries --------------------------------------------

  describe "registries: Dockerfile (feature 060)" do
    defp run_lines(df),
      do: df |> String.split("\n") |> Enum.filter(&String.starts_with?(&1, "RUN "))

    test "mounts and prelude only on manager and setup steps, one mount per registry, file order",
         %{repo: repo} = ctx do
      full_repo(repo)
      write_target_file(repo, @full <> @registries)
      {:ok, df} = ensure(ctx, env: @registry_env).dockerfile

      mounted = Enum.filter(run_lines(df), &(&1 =~ "--mount="))
      # manager install, manager run, setup
      assert length(mounted) == 3

      for line <- mounted do
        assert line =~
                 "RUN --mount=type=secret,id=internal-npm,required=true --mount=type=secret,id=maven-central,required=true ["

        assert line =~
                 "AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM=\\\"$(cat /run/secrets/internal-npm)\\\""

        assert line =~ "export AUTONOMOUS_REGISTRY_TOKEN_MAVEN_CENTRAL"
      end

      labels = for l <- mounted, do: l |> String.split("\"-ec\",") |> List.last()
      assert Enum.any?(labels, &(&1 =~ "curl -fsSL https://mise.run | sh"))
      assert Enum.any?(labels, &(&1 =~ "mise install"))
      assert Enum.any?(labels, &(&1 =~ "corepack enable"))

      unmounted = run_lines(df) -- mounted
      assert unmounted != []

      for line <- unmounted do
        refute line =~ "/run/secrets"
        refute line =~ "AUTONOMOUS_REGISTRY_TOKEN"
      end

      refute df =~ "COPY" and df =~ ~r/COPY.*secret/
      refute df =~ ~r/^ARG /m
    end

    test "step labels and the step table are unchanged by registries", %{repo: repo} = ctx do
      full_repo(repo)
      plain = ensure(ctx)
      write_target_file(repo, @full <> @registries)
      with_reg = ensure(ctx, env: @registry_env)

      assert with_reg.steps == plain.steps
    end

    test "no registry: no secret mount, no prelude, no --secret", %{repo: repo} = ctx do
      full_repo(repo)
      r = ensure(ctx, env: @registry_env)
      {:ok, df} = r.dockerfile

      refute df =~ "--mount"
      refute df =~ "/run/secrets"
      refute df =~ "AUTONOMOUS_REGISTRY_TOKEN"
      refute Enum.any?(StubDocker.argvs(r.docker), &(&1 =~ "--secret"))
    end

    test "tag and labels are the same with and without the table and after a registry-only edit",
         %{repo: repo} do
      full_repo(repo)
      plain = plan(repo)
      write_target_file(repo, @full <> @registries)
      with_reg = plan(repo)

      write_target_file(
        repo,
        @full <> String.replace(@registries, "npm.example", "other.example")
      )

      edited = plan(repo)

      assert with_reg["tag"] == plain["tag"]
      assert with_reg["labels"] == plain["labels"]
      assert edited["tag"] == plain["tag"]
      assert edited["inputs"] == plain["inputs"]
    end
  end

  describe "registries: declared environment (feature 060)" do
    test "declared JSON carries name, ecosystem and url only when declared",
         %{repo: repo} = ctx do
      full_repo(repo)
      plain = declared_path(ctx)
      assert ensure(ctx, declared_out: plain).status == 0
      refute Map.has_key?(Jason.decode!(File.read!(plain)), "registries")

      write_target_file(repo, @full <> @registries <> "scope = \"@acme\"\n")
      path = Path.join(Path.dirname(plain), "with.json")
      r = ensure(ctx, declared_out: path, env: @registry_env)
      assert r.status == 0

      raw = File.read!(path)
      json = Jason.decode!(raw)

      assert json["registries"] == [
               %{
                 "name" => "internal-npm",
                 "ecosystem" => "npm",
                 "url" => "https://npm.example.internal/"
               },
               %{
                 "name" => "maven-central",
                 "ecosystem" => "maven",
                 "url" => "https://maven.example.internal/"
               }
             ]

      refute raw =~ "scope"
      refute raw =~ "@acme"
      refute raw =~ "AUTONOMOUS_REGISTRY_TOKEN"
      refute raw =~ "secret"
    end
  end

  describe "registries: output masking (feature 060)" do
    defp registry_repo(repo) do
      full_repo(repo)
      write_target_file(repo, @full <> @registries)
    end

    test "a build that echoes the tokens leaves only the masked form in the log and stderr",
         %{repo: repo} = ctx do
      registry_repo(repo)
      out = "#6 0.5 npm token npm-secret-1234 and maven-secret-5678 end\n"
      r = ensure(ctx, env: @registry_env, build: {0, out})

      assert r.status == 0
      log = File.read!(r.log)
      assert log =~ "[masked:AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM]"
      assert log =~ "[masked:AUTONOMOUS_REGISTRY_TOKEN_MAVEN_CENTRAL]"

      for text <- [log, r.stderr, r.stdout] do
        refute text =~ "npm-secret-1234"
        refute text =~ "maven-secret-5678"
      end
    end

    test "masking is longest value first", %{repo: repo} = ctx do
      registry_repo(repo)

      env = [
        {"AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM", "abcdefgh"},
        {"AUTONOMOUS_REGISTRY_TOKEN_MAVEN_CENTRAL", "abcdefghijkl"}
      ]

      r = ensure(ctx, env: env, build: {0, "#6 0.5 value abcdefghijkl and abcdefgh\n"})
      log = File.read!(r.log)

      assert log =~
               "value [masked:AUTONOMOUS_REGISTRY_TOKEN_MAVEN_CENTRAL] and [masked:AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM]"
    end

    test "a failing build's 40-line tail and the kept log are masked", %{repo: repo} = ctx do
      registry_repo(repo)

      out =
        "#6 [6/9] RUN mise install\n" <>
          Enum.map_join(1..45, "", fn n -> "#6 #{n}.0 line #{n} npm-secret-1234\n" end) <>
          "#6 ERROR: process did not complete successfully\n"

      r = ensure(ctx, env: @registry_env, build: {1, out})

      assert r.status == 84
      refute r.stderr =~ "npm-secret-1234"
      assert r.stderr =~ "[masked:AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM]"
      refute File.read!(r.log) =~ "npm-secret-1234"
    end
  end

  describe "registries: registry token check (feature 060)" do
    defp tar_bytes(base, name, files) do
      path = Path.join(base, "#{name}-#{System.unique_integer([:positive])}.tar")

      :ok =
        :erl_tar.create(
          String.to_charlist(path),
          for({n, b} <- files, do: {String.to_charlist(n), b})
        )

      File.read!(path)
    end

    defp image_tar(base, layer_files) do
      layer = tar_bytes(base, "layer", layer_files)

      tar_bytes(base, "image", [
        {"manifest.json", ~s([{"Layers":["abc/layer.tar"]}])},
        {"abc/layer.tar", layer}
      ])
    end

    defp removed?(r, tag), do: Enum.any?(StubDocker.argvs(r.docker), &(&1 == "image rm " <> tag))

    test "a clean image passes: tag printed, one save, no image rm",
         %{repo: repo, base: base} = ctx do
      registry_repo(repo)
      save = image_tar(base, [{"opt/autonomous/home/.npmrc", "registry=https://x/\n"}])
      r = ensure(ctx, env: @registry_env, save: {0, save})

      assert r.status == 0
      assert String.trim(r.stdout) == plan(repo)["tag"]
      assert Enum.count(StubDocker.argvs(r.docker), &(&1 == "save " <> plan(repo)["tag"])) == 1
      refute removed?(r, plan(repo)["tag"])
    end

    test "a token in a layer file: exit 84, image removed, value never printed",
         %{repo: repo, base: base} = ctx do
      registry_repo(repo)
      tag = plan(repo)["tag"]
      declared = declared_path(ctx)

      save =
        image_tar(base, [{"opt/autonomous/home/.npmrc", "//x/:_authToken=npm-secret-1234\n"}])

      r = ensure(ctx, env: @registry_env, save: {0, save}, declared_out: declared)

      assert r.status == 84
      assert removed?(r, tag)
      assert r.stderr =~ "image build failed at step: registry token check"

      assert r.stderr =~
               "AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM was written to the image: opt/autonomous/home/.npmrc"

      assert r.stderr =~ "reference the variable instead of writing its value"
      assert r.stderr =~ "nothing was started; fix .autonomous.toml and retry"
      assert r.stdout == ""
      refute File.exists?(declared)

      for text <- [r.stderr, r.stdout, File.read!(r.log), StubDocker.calls(r.docker)] do
        refute text =~ "npm-secret-1234"
      end
    end

    test "an image that cannot be read fails closed", %{repo: repo} = ctx do
      registry_repo(repo)
      r = ensure(ctx, env: @registry_env, save: {1, "garbage"})

      assert r.status == 84
      assert removed?(r, plan(repo)["tag"])
      assert r.stderr =~ "could not read the built image"
    end

    test "a reused image is not scanned", %{repo: repo} = ctx do
      registry_repo(repo)
      tag = plan(repo)["tag"]
      r = ensure(ctx, env: @registry_env, target_images: [tag])

      assert r.status == 0
      assert r.stderr =~ "reused"
      refute Enum.any?(StubDocker.argvs(r.docker), &String.starts_with?(&1, "save "))
    end

    test "no registry: no scan", %{repo: repo} = ctx do
      full_repo(repo)
      r = ensure(ctx, env: @registry_env)

      assert r.status == 0
      refute Enum.any?(StubDocker.argvs(r.docker), &String.starts_with?(&1, "save "))
    end

    test "the scanner finds a token split across chunk boundaries" do
      code = """
      import importlib.util, sys
      spec = importlib.util.spec_from_file_location("ti", sys.argv[1])
      m = importlib.util.module_from_spec(spec)
      spec.loader.exec_module(m)
      sc = m.TokenScanner([("V", "abcdefgh")])
      for chunk in (b"xxabc", b"defgh", b"yy"):
          sc.feed(chunk)
      print(sc.hits)
      clean = m.TokenScanner([("V", "abcdefgh")])
      for chunk in (b"xxabc", b"xdefgh"):
          clean.feed(chunk)
      print(clean.hits)
      """

      {out, 0} =
        System.cmd("python3", ["-I", "-c", code, @script],
          env: [{"PYTHONDONTWRITEBYTECODE", "1"}]
        )

      assert String.split(out, "\n", trim: true) == ["['V']", "[]"]
    end
  end
end
