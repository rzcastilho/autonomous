defmodule Autonomous.TargetFilePyTest do
  @moduledoc "scripts/target_file.py check (feature 052): valid, invalid and drift cases."
  use Autonomous.TargetFileCase, async: true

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
  path = ["/home/autonomous/.local/share/mise/shims"]
  env = { MISE_EXPERIMENTAL = "1" }
  """

  @manager "[[image.manager]]\nname = \"m\"\ninstall = [\"i\"]\nrun = [\"r\"]\n"
  @warning "autonomous: warning: .autonomous.toml differs from its committed version; using the working tree"

  defp check(repo, text, opts \\ []) do
    write_target_file(repo, text, commit: Keyword.get(opts, :commit, true))
    run_target_file(repo)
  end

  defp lines(out), do: out |> String.split("\n", trim: true)

  describe "valid files" do
    test "only version = 1", %{repo: repo} do
      assert {0, ""} = check(repo, "version = 1\n")
    end

    test "full file", %{repo: repo} do
      File.write!(Path.join(repo, "mise.toml"), "")
      commit_paths!(repo, ["mise.toml"])
      assert {0, ""} = check(repo, @full)
    end

    test "manager with name, install, run only", %{repo: repo} do
      assert {0, ""} = check(repo, "version = 1\n[image]\n" <> @manager)
    end

    test "env value $HOME is literal and accepted", %{repo: repo} do
      text = "version = 1\n[image]\n" <> @manager <> "env = { FOO = \"$HOME\" }\n"
      assert {0, ""} = check(repo, text)
    end
  end

  describe "violations" do
    test "three problems in one run, value never printed", %{repo: repo} do
      text = """
      version = 1
      capabilities = { a = 1 }
      token = "s3cretvalue"
      [image]
      [[image.manager]]
      name = "m"
      install = ["i"]
      run = ["r"]
      files = ["../x"]
      """

      assert {2, out} = check(repo, text)

      assert lines(out) == [
               "autonomous: #{repo}/.autonomous.toml: 3 problems",
               "autonomous:   capabilities: unknown table",
               "autonomous:   token: unknown key",
               "autonomous:   image.manager[1].files[1]: ../x is outside the repository",
               "autonomous: nothing was started; fix .autonomous.toml and retry"
             ]

      refute out =~ "s3cretvalue"
    end

    for {label, text} <- [
          {"version 2", "version = 2\n"},
          {"missing version", "[image]\n"},
          {"version string", "version = \"1\"\n"},
          {"version float", "version = 1.0\n"},
          {"version bool", "version = true\n"}
        ] do
      test "#{label}", %{repo: repo} do
        assert {2, out} = check(repo, unquote(text))
        assert out =~ "version: "
      end
    end

    for key <- ~w(capabilities) do
      test "#{key} is an unknown table", %{repo: repo} do
        assert {2, out} = check(repo, "version = 1\n[#{unquote(key)}]\nx = 1\n")
        assert out =~ "#{unquote(key)}: unknown table"
      end
    end

    for key <- ~w(token password secret token_env) do
      test "#{key} is unknown and its value is not echoed", %{repo: repo} do
        assert {2, out} = check(repo, "version = 1\n#{unquote(key)} = \"hunter2\"\n")
        assert out =~ "#{unquote(key)}: unknown key"
        refute out =~ "hunter2"
      end
    end

    test "duplicate and uppercase manager names", %{repo: repo} do
      text =
        "version = 1\n[image]\n" <>
          @manager <> @manager <> String.replace(@manager, "\"m\"", "\"Up\"")

      assert {2, out} = check(repo, text)
      assert out =~ "image.manager[2].name: m is declared more than once"
      assert out =~ "image.manager[3].name: must be a lowercase slug"
    end

    test "env reserved and shared variables", %{repo: repo} do
      text =
        "version = 1\n[image]\n" <>
          @manager <>
          "env = { PATH = \"x\", FOO = \"1\" }\n" <>
          String.replace(@manager, "\"m\"", "\"n\"") <> "env = { FOO = \"2\" }\n"

      assert {2, out} = check(repo, text)
      assert out =~ "image.manager[1].env.PATH: PATH is reserved"
      assert out =~ "image.manager[2].env.FOO: FOO is already set by image.manager[1]"
    end

    test "MIX_ENV is declarable in a manager and a volume; RELEASE_* and PHX_SERVER stay refused (068)",
         %{repo: repo} do
      ok_manager =
        "version = 1\n[image]\n" <> @manager <> "env = { MIX_ENV = \"test\" }\n"

      ok_volume =
        "version = 1\n[[volume]]\nname = \"a\"\npath = \"/var/lib/autonomous/volumes/a\"\n" <>
          "env = { MIX_ENV = \"test\" }\n"

      assert {0, _} = check(repo, ok_volume)
      assert {0, _} = check(repo, ok_manager)

      bad =
        "version = 1\n[image]\n" <>
          @manager <> "env = { RELEASE_COOKIE = \"x\", PHX_SERVER = \"1\" }\n"

      assert {2, out} = check(repo, bad)
      assert out =~ "RELEASE_COOKIE is reserved"
      assert out =~ "PHX_SERVER is reserved"
    end

    test "commands: line break, empty, whitespace only", %{repo: repo} do
      text =
        "version = 1\n[image]\nsetup = [\"a\\nb\", \"\", \"  \"]\n" <>
          "[[image.manager]]\nname = \"m\"\ninstall = [\"\"]\nrun = [\"x\\ry\"]\n"

      assert {2, out} = check(repo, text)
      assert out =~ "image.setup[1]: command must be a single line"
      assert out =~ "image.setup[2]: command is empty"
      assert out =~ "image.setup[3]: command is empty"
      assert out =~ "image.manager[1].install[1]: command is empty"
      assert out =~ "image.manager[1].run[1]: command must be a single line"
    end

    test "manager requires install and run", %{repo: repo} do
      text =
        "version = 1\n[[image.manager]]\nname = \"m\"\n"
        |> String.replace("[[image", "[image]\n[[image")

      assert {2, out} = check(repo, text)
      assert out =~ "image.manager[1].install: is required"
      assert out =~ "image.manager[1].run: is required"
    end

    test "files problems", %{repo: repo} do
      File.mkdir_p!(Path.join(repo, "adir"))

      files =
        ~s(["/abs", "C:/x", "a\\\\b", "a/../../x", "adir", "missing.txt"])

      text = "version = 1\n[image]\n" <> @manager <> "files = #{files}\n"
      assert {2, out} = check(repo, text)
      assert out =~ "files[1]: /abs is not relative"
      assert out =~ "files[2]: C:/x is not a relative POSIX path"
      assert out =~ "files[3]: a\\b is not a relative POSIX path"
      assert out =~ "files[4]: a/../../x is not normalized"
      assert out =~ "files[5]: adir is not a regular file"
      assert out =~ "files[6]: missing.txt is not a regular file"
    end

    test "path must be absolute", %{repo: repo} do
      text = "version = 1\n[image]\n" <> @manager <> "path = [\"rel/dir\"]\n"
      assert {2, out} = check(repo, text)
      assert out =~ "image.manager[1].path[1]: rel/dir is not absolute"
    end

    test "invalid apt names, including a trailing newline", %{repo: repo} do
      text = "version = 1\n[image]\napt = [\"ok-pkg\", \"Bad\", \"pkg\\n\"]\n"
      assert {2, out} = check(repo, text)
      assert out =~ "image.apt[2]: invalid package name"
      assert out =~ "image.apt[3]: invalid package name"
      refute out =~ "image.apt[1]"
    end

    test "two causes on one key are listed once each", %{repo: repo} do
      text = "version = 1\n[image]\nsetup = [\"\", \"\"]\n"
      assert {2, out} = check(repo, text)
      assert out =~ "image.setup[1]: command is empty"
      assert out =~ "image.setup[2]: command is empty"
      assert out =~ ": 2 problems"
    end

    test "empty file", %{repo: repo} do
      assert {2, out} = check(repo, "")
      assert lines(out) |> Enum.at(1) == "autonomous:   file is empty"
    end

    test "invalid TOML stops further checks", %{repo: repo} do
      assert {2, out} = check(repo, "version = \n")
      assert out =~ ": 1 problem\n"
      assert out =~ "autonomous:   not valid TOML:"
    end

    test "directory", %{repo: repo} do
      File.mkdir_p!(Path.join(repo, ".autonomous.toml"))
      assert {2, out} = run_target_file(repo)
      assert out =~ "is a directory, not a file"
    end

    test "not UTF-8", %{repo: repo} do
      File.write!(Path.join(repo, ".autonomous.toml"), <<"version = 1\n# ", 0xFF, "\n">>)
      assert {2, out} = run_target_file(repo)
      assert out =~ "is not valid UTF-8"
    end

    test "unreadable", %{repo: repo} do
      path = write_target_file(repo, "version = 1\n")
      File.chmod!(path, 0o000)

      if File.read(path) == {:error, :eacces} do
        assert {2, out} = run_target_file(repo)
        assert out =~ "cannot be read"
      end

      File.chmod!(path, 0o644)
    end

    test "symlink out of the repo", %{repo: repo, base: base} do
      File.write!(Path.join(base, "outside.toml"), "version = 1\n")
      File.ln_s!(Path.join(base, "outside.toml"), Path.join(repo, ".autonomous.toml"))
      assert {2, out} = run_target_file(repo)
      assert out =~ "resolving outside the repository"
    end

    test "dangling symlink", %{repo: repo} do
      File.ln_s!("nowhere", Path.join(repo, ".autonomous.toml"))
      assert {2, out} = run_target_file(repo)
      assert lines(out) |> Enum.at(1) == "autonomous:   does not resolve"
    end

    test "Python older than 3.11", %{base: base, repo: repo} do
      bin = Path.join(base, "bin")
      File.mkdir_p!(bin)
      py = Path.join(bin, "python3")

      File.write!(
        py,
        "#!/bin/sh\necho 'autonomous: .autonomous.toml needs python3 >= 3.11 (tomllib); found 3.9.0' >&2\nexit 2\n"
      )

      File.chmod!(py, 0o755)
      write_target_file(repo, "version = 1\n", commit: true)

      {out, code} =
        System.cmd(
          py,
          ["-I", Path.expand("../../scripts/target_file.py", __DIR__), "check", "--repo", repo],
          stderr_to_stdout: true
        )

      assert code == 2
      assert out =~ "needs python3 >= 3.11 (tomllib)"
    end
  end

  describe "drift warnings" do
    test "committed valid file is silent", %{repo: repo} do
      assert {0, ""} = check(repo, "version = 1\n")
    end

    test "working-tree edit warns once", %{repo: repo} do
      check(repo, "version = 1\n")
      File.write!(Path.join(repo, ".autonomous.toml"), "version = 1\n# edit\n")
      assert {0, out} = run_target_file(repo)
      assert lines(out) == [@warning]
    end

    test "staged but uncommitted edit warns", %{repo: repo} do
      check(repo, "version = 1\n")
      File.write!(Path.join(repo, ".autonomous.toml"), "version = 1\n# edit\n")
      git!(repo, ["add", ".autonomous.toml"])
      assert {0, out} = run_target_file(repo)
      assert lines(out) == [@warning]
    end

    test "untracked file warns", %{repo: repo} do
      assert {0, out} = check(repo, "version = 1\n", commit: false)
      assert lines(out) == [@warning]
    end

    test "repo with no commit warns", %{base: base} do
      repo = Path.join(base, "fresh")
      File.mkdir_p!(repo)
      git!(repo, ["init", "-q", "-b", "main"])
      write_target_file(repo, "version = 1\n")
      assert {0, out} = run_target_file(repo)
      assert lines(out) == [@warning]
    end

    test "uncommitted manager file warns naming it, once even if listed twice", %{repo: repo} do
      File.write!(Path.join(repo, "mise.toml"), "")
      text = "version = 1\n[image]\n" <> @manager <> "files = [\"mise.toml\", \"mise.toml\"]\n"
      assert {0, out} = check(repo, text)

      assert lines(out) == [
               "autonomous: warning: mise.toml differs from its committed version; using the working tree"
             ]
    end

    test "violations print no warnings", %{repo: repo} do
      assert {2, out} = check(repo, "version = 2\n", commit: false)
      refute out =~ "warning"
    end
  end

  # ---- [image.capabilities] (feature 055) ---------------------------------------------

  @script Path.expand("../../scripts/target_file.py", __DIR__)

  # `check --print-capabilities`: stdout and stderr kept apart.
  defp check_caps(repo, text) do
    write_target_file(repo, text, commit: true)
    err = Path.join(repo, ".stderr")

    {out, status} =
      System.cmd(
        "sh",
        [
          "-c",
          ~s(exec "$@" 2>"$ERR_FILE"),
          "sh",
          "python3",
          "-I",
          @script,
          "check",
          "--repo",
          repo,
          "--print-capabilities"
        ],
        env: [{"ERR_FILE", err}, {"PYTHONDONTWRITEBYTECODE", "1"}]
      )

    {status, out, File.read!(err)}
  end

  defp caps(body), do: "version = 1\n[image.capabilities]\n" <> body

  defp problems(err),
    do: err |> lines() |> Enum.filter(&String.starts_with?(&1, "autonomous:   "))

  describe "[image.capabilities] grammar" do
    test "web with an exact version, and booleans, are valid", %{repo: repo} do
      text =
        caps(
          ~s(web = { playwright = "1.49.1" }\ndesktop = true\nandroid = false\ndocker = true\n)
        )

      assert {0, out, ""} = check_caps(repo, text)
      assert out == "web=1.49.1 desktop=1 android=0 docker=1\n"
    end

    test "the table may be empty or absent: everything is off", %{repo: repo} do
      assert {0, "web=0 desktop=0 android=0 docker=0\n", ""} = check_caps(repo, caps(""))
      assert {0, "web=0 desktop=0 android=0 docker=0\n", ""} = check_caps(repo, "version = 1\n")
    end

    test "web = false is valid and off", %{repo: repo} do
      assert {0, "web=0 desktop=0 android=0 docker=0\n", ""} =
               check_caps(repo, caps("web = false\n"))
    end

    @reason_web ~s(must be false or a table { playwright = "<MAJOR.MINOR.PATCH>" })

    test "every violation reason is exact and names its key", %{repo: repo} do
      cases = [
        {"web = true\n", "image.capabilities.web: " <> @reason_web},
        {"web = \"1.49.1\"\n", "image.capabilities.web: " <> @reason_web},
        {"web = {}\n", "image.capabilities.web.playwright: is required"},
        {~s(web = { playwright = "^1.49" }\n),
         "image.capabilities.web.playwright: must be an exact version MAJOR.MINOR.PATCH"},
        {~s(web = { playwright = "latest" }\n),
         "image.capabilities.web.playwright: must be an exact version MAJOR.MINOR.PATCH"},
        {~s(web = { playwright = "1.50.0-beta-1" }\n),
         "image.capabilities.web.playwright: must be an exact version MAJOR.MINOR.PATCH"},
        {~s(web = { playwright = "1.49" }\n),
         "image.capabilities.web.playwright: must be an exact version MAJOR.MINOR.PATCH"},
        {"web = { playwright = 1 }\n",
         "image.capabilities.web.playwright: must be an exact version MAJOR.MINOR.PATCH"},
        {~s(web = { playwright = "1.49.1", extra = "x" }\n),
         "image.capabilities.web.extra: unknown key"},
        {~s(desktop = "yes"\n), "image.capabilities.desktop: must be a boolean"},
        {"android = 1\n", "image.capabilities.android: must be a boolean"},
        {"docker = \"true\"\n", "image.capabilities.docker: must be a boolean"},
        {"gpu = true\n", "image.capabilities.gpu: unknown key"},
        {"[image.capabilities.gpu]\nx = 1\n", "image.capabilities.gpu: unknown table"}
      ]

      for {body, expected} <- cases do
        assert {2, "", err} = check_caps(repo, caps(body)), body
        assert ("autonomous:   " <> expected) in problems(err), "#{body} => #{err}"

        assert List.last(lines(err)) ==
                 "autonomous: nothing was started; fix .autonomous.toml and retry"
      end
    end

    test "a non-table value is a violation", %{repo: repo} do
      text = "version = 1\n[image]\ncapabilities = true\n"
      assert {2, "", err} = check_caps(repo, text)
      assert "autonomous:   image.capabilities: must be a table" in problems(err)
    end

    test "all violations of the file come in one run (SC-007)", %{repo: repo} do
      text = """
      version = 1
      [image]
      apt = ["BAD"]
      [image.capabilities]
      web = { playwright = "^1" }
      desktop = "x"
      gpu = true
      """

      assert {2, "", err} = check_caps(repo, text)

      assert problems(err) == [
               "autonomous:   image.apt[1]: invalid package name",
               "autonomous:   image.capabilities.web.playwright: must be an exact version MAJOR.MINOR.PATCH",
               "autonomous:   image.capabilities.desktop: must be a boolean",
               "autonomous:   image.capabilities.gpu: unknown key"
             ]

      assert hd(lines(err)) =~ ": 4 problems"
    end
  end

  describe "--print-capabilities" do
    test "stdout is empty on exit 2", %{repo: repo} do
      assert {2, "", _} = check_caps(repo, caps("gpu = true\n"))
    end

    test "drift warnings stay on stderr next to the line", %{repo: repo} do
      write_target_file(repo, "version = 1\n[image.capabilities]\ndocker = true\n")
      git!(repo, ["add", "--", ".autonomous.toml"])
      git!(repo, ["commit", "-q", "-m", "x"])

      File.write!(
        Path.join(repo, ".autonomous.toml"),
        "version = 1\n[image.capabilities]\ndocker = true # edit\n"
      )

      err = Path.join(repo, ".stderr")

      {out, 0} =
        System.cmd(
          "sh",
          [
            "-c",
            ~s(exec "$@" 2>"$ERR_FILE"),
            "sh",
            "python3",
            "-I",
            @script,
            "check",
            "--repo",
            repo,
            "--print-capabilities"
          ],
          env: [{"ERR_FILE", err}, {"PYTHONDONTWRITEBYTECODE", "1"}]
        )

      assert out == "web=0 desktop=0 android=0 docker=1\n"
      assert File.read!(err) =~ "warning: .autonomous.toml differs"
    end

    test "without the flag stdout stays empty and the table is still validated", %{repo: repo} do
      assert {0, ""} = check(repo, caps(~s(web = { playwright = "1.49.1" }\n)))
      assert {2, out} = check(repo, caps("gpu = true\n"))
      assert out =~ "image.capabilities.gpu: unknown key"
    end
  end

  describe "one setter per variable (FR-008)" do
    @mgr_env "[[image.manager]]\nname = \"m\"\ninstall = [\"i\"]\nrun = [\"r\"]\n"

    test "a manager env naming a variable of a recipe in use is a violation", %{repo: repo} do
      text =
        caps(~s(web = { playwright = "1.49.1" }\nandroid = true\n)) <>
          @mgr_env <> ~s(env = { NODE_PATH = "/x", ANDROID_HOME = "/y", OTHER = "1" }\n)

      assert {2, "", err} = check_caps(repo, text)

      assert problems(err) == [
               "autonomous:   image.manager[1].env.NODE_PATH: NODE_PATH is set by image.capabilities.web",
               "autonomous:   image.manager[1].env.ANDROID_HOME: ANDROID_HOME is set by image.capabilities.android"
             ]
    end

    test "only while the capability is on", %{repo: repo} do
      text =
        caps("web = false\nandroid = false\n") <>
          @mgr_env <> ~s(env = { NODE_PATH = "/x", ANDROID_HOME = "/y" }\n)

      assert {0, _, ""} = check_caps(repo, text)
    end

    test "PLAYWRIGHT_BROWSERS_PATH is rejected only while web is on", %{repo: repo} do
      on =
        caps(~s(web = { playwright = "1.49.1" }\n)) <>
          @mgr_env <> ~s(env = { PLAYWRIGHT_BROWSERS_PATH = "/x" }\n)

      assert {2, "", err} = check_caps(repo, on)

      assert "autonomous:   image.manager[1].env.PLAYWRIGHT_BROWSERS_PATH: PLAYWRIGHT_BROWSERS_PATH is set by image.capabilities.web" in problems(
               err
             )

      off =
        "version = 1\n[image]\n" <> @mgr_env <> ~s(env = { PLAYWRIGHT_BROWSERS_PATH = "/x" }\n)

      assert {0, _, ""} = check_caps(repo, off)
    end
  end

  describe "[[volume]] table (feature 058)" do
    @parent "/var/lib/autonomous/volumes"

    defp volume(name, extra \\ ""),
      do: "[[volume]]\nname = \"#{name}\"\npath = \"#{@parent}/#{name}\"\n" <> extra

    defp volume_check(repo, body), do: check(repo, "version = 1\n" <> body)

    defp problem_lines(out), do: out |> lines() |> Enum.slice(1..-2//1)

    test "a valid declaration is accepted", %{repo: repo} do
      text =
        volume("go-cache", """
        path_dirs = ["#{@parent}/go-cache/bin"]
        [volume.env]
        GOCACHE = "#{@parent}/go-cache/build"
        """) <> "\n" <> volume("other")

      assert {0, ""} = volume_check(repo, text)
    end

    test "volume must be an array of tables", %{repo: repo} do
      assert {2, out} = volume_check(repo, "[volume]\nname = \"a\"\n")
      assert "autonomous:   volume: must be an array of tables" in lines(out)

      assert {2, out} = volume_check(repo, "volume = [1, 2]\n")
      assert "autonomous:   volume: must be an array of tables" in lines(out)
    end

    test "unknown key and unknown table inside an entry", %{repo: repo} do
      assert {2, out} =
               volume_check(repo, volume("a", "size = 5\n[volume.extra]\nx = 1\n"))

      assert "autonomous:   volume[1].size: unknown key" in lines(out)
      assert "autonomous:   volume[1].extra: unknown table" in lines(out)
    end

    for {label, entry, expected} <- [
          {"bad name", ~s(name = "Bad Name"\npath = "/var/lib/autonomous/volumes/x"\n),
           "volume[1].name: must be a lowercase slug of at most 63 characters"},
          {"missing name", ~s(path = "/var/lib/autonomous/volumes/x"\n),
           "volume[1].name: is required"},
          {"missing path", ~s(name = "a"\n), "volume[1].path: is required"},
          {"relative path", ~s(name = "a"\npath = "cache"\n),
           "volume[1].path: cache is not absolute"},
          {"protected path", ~s(name = "a"\npath = "/workspace/x"\n),
           "volume[1].path: /workspace/x is inside /workspace (orchestrator source)"},
          {"parent of a protected path", ~s(name = "a"\npath = "/home/autonomous"\n),
           "volume[1].path: /home/autonomous contains /home/autonomous/.autonomous (orchestrator state root)"},
          {"reserved variable",
           ~s(name = "a"\npath = "/var/lib/autonomous/volumes/a"\nenv = { AUTONOMOUS_X = "1" }\n),
           "volume[1].env.AUTONOMOUS_X: AUTONOMOUS_X is reserved (the AUTONOMOUS_ prefix belongs to the orchestrator)"},
          {"path_dirs outside its path",
           ~s(name = "a"\npath = "/var/lib/autonomous/volumes/a"\npath_dirs = ["/opt/bin"]\n),
           "volume[1].path_dirs[1]: /opt/bin is outside the entry's own path /var/lib/autonomous/volumes/a"},
          {"env not a table of strings",
           ~s(name = "a"\npath = "/var/lib/autonomous/volumes/a"\nenv = "x"\n),
           "volume[1].env: must be a table of strings"}
        ] do
      test "#{label}", %{repo: repo} do
        assert {2, out} = volume_check(repo, "[[volume]]\n" <> unquote(entry))
        assert ("autonomous:   " <> unquote(expected)) in lines(out)

        assert List.last(lines(out)) ==
                 "autonomous: nothing was started; fix .autonomous.toml and retry"
      end
    end

    test "duplicate name, nested and equal paths name the earlier entry", %{repo: repo} do
      text =
        volume("a") <>
          "\n[[volume]]\nname = \"a\"\npath = \"#{@parent}/a/inner\"\n" <>
          "\n[[volume]]\nname = \"c\"\npath = \"#{@parent}/a\"\n"

      assert {2, out} = volume_check(repo, text)
      ls = lines(out)
      assert "autonomous:   volume[2].name: a is declared more than once" in ls

      assert "autonomous:   volume[2].path: #{@parent}/a/inner is nested in volume[1].path (#{@parent}/a)" in ls

      assert "autonomous:   volume[3].path: #{@parent}/a is also volume[1].path" in ls
    end

    test "a volume env naming a capability variable is refused", %{repo: repo} do
      text =
        "[image.capabilities]\nandroid = true\n\n" <>
          volume("a", ~s(env = { ANDROID_HOME = "#{@parent}/a" }\n))

      assert {2, out} = volume_check(repo, text)

      assert "autonomous:   volume[1].env.ANDROID_HOME: ANDROID_HOME is set by image.capabilities.android" in lines(
               out
             )
    end

    test "volume violations are reported in one block with [image] ones, image first", %{
      repo: repo
    } do
      text =
        "[image]\nbogus = 1\n\n" <>
          volume("Bad") <> "\n" <> volume("b", ~s(env = { PATH = "x" }\n))

      assert {2, out} = volume_check(repo, text)
      assert hd(lines(out)) == "autonomous: #{repo}/.autonomous.toml: 3 problems"

      assert [
               "autonomous:   image.bogus: unknown key",
               "autonomous:   volume[1].name: " <> _,
               "autonomous:   volume[2].env.PATH: " <> _
             ] = problem_lines(out)

      assert List.last(lines(out)) ==
               "autonomous: nothing was started; fix .autonomous.toml and retry"
    end

    test "a file with only version and volumes needs no [image]", %{repo: repo} do
      assert {0, ""} = volume_check(repo, volume("a"))
    end
  end

  describe "managers and volumes overlap (feature 058, FR-003/FR-004)" do
    @vparent "/var/lib/autonomous/volumes"

    defp mgr(extra, name \\ "mise") do
      """
      [[image.manager]]
      name = "#{name}"
      install = ["true"]
      run = ["true"]
      #{extra}
      """
    end

    defp vol(path, extra \\ "", name \\ "v") do
      "[[volume]]\nname = \"#{name}\"\npath = \"#{path}\"\n" <> extra
    end

    defp overlap_check(repo, body), do: check(repo, "version = 1\n\n" <> body)

    test "a manager path inside a volume path is refused", %{repo: repo} do
      text = mgr(~s(path = ["/opt/toolchain/mise/shims"])) <> "\n" <> vol("/opt/toolchain")
      assert {2, out} = overlap_check(repo, text)

      assert "autonomous:   volume[1].path: /opt/toolchain would hide image.manager[1].path[1] (/opt/toolchain/mise/shims)" in lines(
               out
             )
    end

    test "a manager path equal to the volume path is refused", %{repo: repo} do
      text = mgr(~s(path = ["/opt/tc"])) <> "\n" <> vol("/opt/tc")
      assert {2, out} = overlap_check(repo, text)

      assert "autonomous:   volume[1].path: /opt/tc would hide image.manager[1].path[1] (/opt/tc)" in lines(
               out
             )
    end

    test "a manager path containing the volume path is refused", %{repo: repo} do
      text = mgr(~s(path = ["/opt/tc"])) <> "\n" <> vol("/opt/tc/cache")
      assert {2, out} = overlap_check(repo, text)

      assert "autonomous:   volume[1].path: /opt/tc/cache is inside image.manager[1].path[1] (/opt/tc)" in lines(
               out
             )
    end

    test "unrelated paths report nothing", %{repo: repo} do
      text = mgr(~s(path = ["/opt/tc/bin"])) <> "\n" <> vol(@vparent <> "/v")
      assert {0, ""} = overlap_check(repo, text)
    end

    test "a manager path that is itself invalid is not compared", %{repo: repo} do
      text = mgr(~s(path = ["relative/opt"])) <> "\n" <> vol(@vparent <> "/v")
      assert {2, out} = overlap_check(repo, text)
      assert Enum.all?(problem_lines(out), &(not String.contains?(&1, "volume[")))
    end

    test "a variable set by a manager and a volume is reported on the volume", %{repo: repo} do
      text =
        mgr(~s(env = { TOOL_HOME = "/opt/tool" })) <>
          "\n" <> vol(@vparent <> "/v", ~s(env = { TOOL_HOME = "#{@vparent}/v" }\n))

      assert {2, out} = overlap_check(repo, text)

      assert "autonomous:   volume[1].env.TOOL_HOME: TOOL_HOME is already set by image.manager[1]" in lines(
               out
             )
    end

    test "a variable set by two volumes is reported on the later one", %{repo: repo} do
      text =
        vol(@vparent <> "/a", ~s(env = { TOOL_HOME = "x" }\n), "a") <>
          "\n" <> vol(@vparent <> "/b", ~s(env = { TOOL_HOME = "y" }\n), "b")

      assert {2, out} = overlap_check(repo, text)

      assert "autonomous:   volume[2].env.TOOL_HOME: TOOL_HOME is already set by volume[1]" in lines(
               out
             )
    end

    test "overlap, a duplicate variable and other violations share one block", %{repo: repo} do
      text =
        mgr(~s(path = ["/opt/tc/bin"]\nenv = { TOOL_HOME = "/opt/tc" })) <>
          "\n[image]\nbogus = 1\n\n" <>
          vol("/opt/tc", ~s(env = { TOOL_HOME = "x" }\n))

      assert {2, out} = overlap_check(repo, text)
      ls = lines(out)
      assert Enum.any?(ls, &String.contains?(&1, "would hide image.manager[1].path[1]"))
      assert Enum.any?(ls, &String.contains?(&1, "is already set by image.manager[1]"))
      assert Enum.any?(ls, &String.contains?(&1, "image.bogus"))
      assert List.last(ls) == "autonomous: nothing was started; fix .autonomous.toml and retry"
    end
  end

  # ---- [run] (feature 059) ------------------------------------------------------------
  describe "[run] grammar" do
    @run_full """
    version = 1
    [run]
    plan_stack = ["Python 3"]
    [run.models]
    implement = "opus"
    describe = "sonnet"
    [run.analyze]
    auto_remediation = true
    auto_remediation_threshold = "high"
    auto_remediation_attempt_limit = 2
    auto_remediation_model = "opus"
    auto_remediation_exhaustion_policy = "escalate"
    [run.clarify]
    interactive = false
    answer_timeout_s = 1800
    max_rounds = 3
    [run.limits]
    phase_timeout_min = 50
    implement_chunk_timeout_per_task_min = 4
    """

    test "the full table is valid", %{repo: repo} do
      assert {0, ""} = check(repo, @run_full)
    end

    test "[run.bugfix] accepts the 072 keys at their bounds (feature 072)", %{repo: repo} do
      for body <- [
            "max_refixes = 0\naccept_deferred = false\n",
            "max_refixes = 3\naccept_deferred = true\n"
          ] do
        assert {0, ""} = check(repo, "version = 1\n[run.bugfix]\nmax_attempts = 2\n" <> body)
      end
    end

    test "[run.bugfix] refuses an out-of-range re-fix bound and a non-boolean opt-in by key",
         %{repo: repo} do
      assert {2, out} =
               check(
                 repo,
                 "version = 1\n[run.bugfix]\nmax_refixes = 4\naccept_deferred = \"yes\"\n"
               )

      assert out =~ "run.bugfix.max_refixes: must be an integer from 0 to 3"
      assert out =~ "run.bugfix.accept_deferred: must be a boolean"
    end

    test "an empty [run] and a no-op sub-table are valid", %{repo: repo} do
      assert {0, ""} = check(repo, "version = 1\n[run]\n")
      assert {0, ""} = check(repo, "version = 1\n[run.models]\n")
    end

    @run_rejected [
      {"[run]\nplan_stack = \"x\"\n", "run.plan_stack: must be a list of strings"},
      {"[run]\nplan_stack = [\" \"]\n", "run.plan_stack[1]: must not be blank"},
      {"[run.models]\ndeploy = \"opus\"\n",
       "run.models.deploy: unknown phase (routed phases: specify, clarify, plan, tasks, analyze, implement, converge, describe, assess, review, fix, test)"},
      {"[run.models]\nimplement = \"haiku\"\n",
       "run.models.implement: must be one of opus, sonnet"},
      {"[run.analyze]\nauto_remediation = \"yes\"\n",
       "run.analyze.auto_remediation: must be a boolean"},
      {"[run.analyze]\nauto_remediation_threshold = \"severe\"\n",
       "run.analyze.auto_remediation_threshold: must be one of"},
      {"[run.analyze]\nauto_remediation_attempt_limit = 0\n",
       "run.analyze.auto_remediation_attempt_limit: must be an integer from 1 to 5"},
      {"[run.analyze]\nauto_remediation_attempt_limit = true\n",
       "run.analyze.auto_remediation_attempt_limit: must be an integer from 1 to 5"},
      {"[run.analyze]\nauto_remediation_attempt_limit = 2.0\n",
       "run.analyze.auto_remediation_attempt_limit: must be an integer from 1 to 5"},
      {"[run.analyze]\nauto_remediation_model = \"x\"\n",
       "run.analyze.auto_remediation_model: must be one of opus, sonnet"},
      {"[run.analyze]\nauto_remediation_exhaustion_policy = \"retry\"\n",
       "run.analyze.auto_remediation_exhaustion_policy: must be one of escalate, proceed"},
      {"[run.clarify]\ninteractive = 1\n", "run.clarify.interactive: must be a boolean"},
      {"[run.clarify]\nanswer_timeout_s = 59\n",
       "run.clarify.answer_timeout_s: must be an integer from 60 to 86400"},
      {"[run.clarify]\nmax_rounds = 6\n",
       "run.clarify.max_rounds: must be an integer from 1 to 5"},
      {"[run.limits]\nphase_timeout_min = 0\n",
       "run.limits.phase_timeout_min: must be an integer >= 1"},
      {"[run.limits]\nimplement_max_turns = 200\n",
       "run.limits.implement_max_turns: is retired (065): a chunk is bounded by its deadline (run.limits.implement_chunk_timeout_per_task_min)"},
      {"[run]\npr_base = \"main\"\n", "run.pr_base: unknown key"},
      {"[run]\npr_remote = \"origin\"\n", "run.pr_remote: unknown key"},
      {"[run.extra]\nx = 1\n", "run.extra: unknown table"},
      {"[run.limits]\nbogus = 1\n", "run.limits.bogus: unknown key"},
      {"run = 1\n", "run: must be a table"},
      {"[run]\nmodels = 1\n", "run.models: must be a table"}
    ]

    for {body, expected} <- @run_rejected do
      test "rejects #{inspect(body)}", %{repo: repo} do
        assert {2, out} = check(repo, "version = 1\n" <> unquote(body))
        assert out =~ unquote(expected)
        assert out =~ "autonomous: nothing was started; fix .autonomous.toml and retry"
      end
    end

    test "accepts mixed-case severities, the critical synonym and mixed-case policy", %{
      repo: repo
    } do
      for value <- ~w(LOW Medium HIGH Critical BLOCKER blocker) do
        assert {0, ""} =
                 check(
                   repo,
                   "version = 1\n[run.analyze]\nauto_remediation_threshold = \"#{value}\"\n"
                 )
      end

      assert {0, ""} =
               check(
                 repo,
                 "version = 1\n[run.analyze]\nauto_remediation_exhaustion_policy = \"Proceed\"\n"
               )
    end

    test "every violation lands in the one block, after [image] and [[volume]]", %{repo: repo} do
      text =
        "version = 1\n[image]\napt = [\"Bad Pkg\"]\n" <>
          "[run.limits]\nphase_timeout_min = 0\n[run.models]\ndeploy = \"opus\"\n"

      assert {2, out} = check(repo, text)
      [header | rest] = lines(out)
      assert header =~ "3 problems"
      assert Enum.at(rest, 0) =~ "image.apt"
      assert Enum.at(rest, 1) =~ "run.models.deploy"
      assert Enum.at(rest, 2) =~ "run.limits.phase_timeout_min"
    end
  end

  describe "run-defaults subcommand" do
    test "no [run] and an empty [run] print nothing", %{repo: repo} do
      write_target_file(repo, "version = 1\n", commit: true)
      assert {0, ""} = run_defaults(repo)

      write_target_file(repo, "version = 1\n[run]\n[run.limits]\n", commit: true)
      assert {0, ""} = run_defaults(repo)
    end

    test "prints one sorted compact JSON v1 line", %{repo: repo} do
      write_target_file(repo, @run_full, commit: true)
      assert {0, out} = run_defaults(repo)
      assert String.ends_with?(out, "\n")
      assert length(lines(out)) == 1

      assert Jason.decode!(out) == %{
               "version" => 1,
               "run" => %{
                 "plan_stack" => ["Python 3"],
                 "models" => %{"implement" => "opus", "describe" => "sonnet"},
                 "analyze" => %{
                   "auto_remediation" => true,
                   "auto_remediation_threshold" => "high",
                   "auto_remediation_attempt_limit" => 2,
                   "auto_remediation_model" => "opus",
                   "auto_remediation_exhaustion_policy" => "escalate"
                 },
                 "clarify" => %{
                   "interactive" => false,
                   "answer_timeout_s" => 1800,
                   "max_rounds" => 3
                 },
                 "limits" => %{
                   "phase_timeout_min" => 50,
                   "implement_chunk_timeout_per_task_min" => 4
                 }
               }
             }
    end

    test "keeps the operator's strings unchanged and omits unset keys", %{repo: repo} do
      write_target_file(
        repo,
        "version = 1\n[run.analyze]\nauto_remediation_threshold = \"BLOCKER\"\n",
        commit: true
      )

      assert {0, out} = run_defaults(repo)
      assert out == ~s({"run":{"analyze":{"auto_remediation_threshold":"BLOCKER"}},"version":1}\n)
    end

    test "an invalid table prints the violation block and exits 2", %{repo: repo} do
      write_target_file(repo, "version = 1\n[run.limits]\nphase_timeout_min = 0\n", commit: true)
      assert {2, out} = run_defaults(repo)
      assert out =~ "run.limits.phase_timeout_min: must be an integer >= 1"
      assert out =~ "nothing was started"
    end
  end

  describe "[[registry]] grammar (feature 060)" do
    @registry ~s([[registry]]\nname = "internal-npm"\necosystem = "npm"\nurl = "https://npm.example.internal/"\n)

    defp registry_check(repo, body), do: check(repo, "version = 1\n" <> body)

    defp registry_problems(out), do: out |> lines() |> Enum.slice(1..-2//1)

    test "valid entry with and without scope", %{repo: repo} do
      assert {0, ""} = registry_check(repo, @registry)
      assert {0, ""} = registry_check(repo, @registry <> ~s(scope = "@acme"\n))
    end

    test "url query and fragment are allowed", %{repo: repo} do
      body = String.replace(@registry, "internal/", "internal/path?x=1#frag")
      assert {0, ""} = registry_check(repo, body)
    end

    test "no registry key leaves the output unchanged", %{repo: repo} do
      assert {0, ""} = registry_check(repo, "")
    end

    test "token and token_env are unknown keys", %{repo: repo} do
      body = @registry <> ~s(token = "abcdefgh1234"\ntoken_env = "X"\n)
      assert {2, out} = registry_check(repo, body)
      assert "autonomous:   registry[1].token: unknown key" in registry_problems(out)
      assert "autonomous:   registry[1].token_env: unknown key" in registry_problems(out)
      refute out =~ "abcdefgh1234"
    end

    test "name: duplicate on the later entry, malformed, missing, wrong type", %{repo: repo} do
      assert {2, out} = registry_check(repo, @registry <> "\n" <> @registry)
      assert out =~ "registry[2].name: internal-npm is declared more than once"
      refute out =~ "registry[1].name"

      for bad <- [~s("Bad_Name"), ~s("-x"), ~s(""), ~s("#{String.duplicate("a", 64)}")] do
        body = String.replace(@registry, ~s("internal-npm"), bad)
        assert {2, out} = registry_check(repo, body)

        assert out =~
                 "registry[1].name: must be a lowercase slug of at most 63 characters"
      end

      body = String.replace(@registry, ~s("internal-npm"), "7")
      assert {2, out} = registry_check(repo, body)
      assert out =~ "registry[1].name: must be a string"

      assert {2, out} =
               registry_check(repo, ~s([[registry]]\necosystem = "npm"\nurl = "https://h/"\n))

      assert out =~ "registry[1].name: is required"
    end

    test "ecosystem: malformed, missing, wrong type", %{repo: repo} do
      body = String.replace(@registry, ~s("npm"), ~s("NPM"))
      assert {2, out} = registry_check(repo, body)
      assert out =~ "registry[1].ecosystem: must be a lowercase slug of at most 63 characters"

      body = String.replace(@registry, ~s("npm"), "1")
      assert {2, out} = registry_check(repo, body)
      assert out =~ "registry[1].ecosystem: must be a string"

      assert {2, out} = registry_check(repo, ~s([[registry]]\nname = "a"\nurl = "https://h/"\n))
      assert out =~ "registry[1].ecosystem: is required"
    end

    test "url: missing, wrong type, not absolute http(s) with host", %{repo: repo} do
      assert {2, out} = registry_check(repo, ~s([[registry]]\nname = "a"\necosystem = "npm"\n))
      assert out =~ "registry[1].url: is required"

      body = String.replace(@registry, ~s("https://npm.example.internal/"), "1")
      assert {2, out} = registry_check(repo, body)
      assert out =~ "registry[1].url: must be a string"

      for bad <- ["npm.example.internal", "ftp://h/", "https://", "/path", "https://h :80/"] do
        body = String.replace(@registry, "https://npm.example.internal/", bad)
        assert {2, out} = registry_check(repo, body)
        assert out =~ "registry[1].url: must be an absolute http or https URL with a host"
      end
    end

    test "url with userinfo is refused and never echoed", %{repo: repo} do
      for bad <- ["https://deploy7@h/", "https://deploy7:s3cretpass@h/"] do
        body = String.replace(@registry, "https://npm.example.internal/", bad)
        assert {2, out} = registry_check(repo, body)
        assert out =~ "registry[1].url: must not carry credentials (user@ or user:pass@)"
        refute out =~ "s3cretpass"
        refute out =~ "deploy7"
      end
    end

    test "scope: wrong type, empty, multi-line", %{repo: repo} do
      assert {2, out} = registry_check(repo, @registry <> "scope = 1\n")
      assert out =~ "registry[1].scope: must be a string"

      assert {2, out} = registry_check(repo, @registry <> ~s(scope = "  "\n))
      assert out =~ "registry[1].scope: must not be empty"

      assert {2, out} = registry_check(repo, @registry <> ~s(scope = "a\\nb"\n))
      assert out =~ "registry[1].scope: must be a single line"
    end

    test "registry that is not an array of tables is one violation", %{repo: repo} do
      assert {2, out} = registry_check(repo, ~s(registry = "x"\n))
      assert registry_problems(out) == ["autonomous:   registry: must be an array of tables"]

      assert {2, out} = registry_check(repo, "[registry]\nname = \"a\"\n")
      assert out =~ "registry: must be an array of tables"
    end

    test "all violations land in one block with the existing closing line", %{repo: repo} do
      body = ~s(foo = 1\n[[registry]]\nname = "A"\nurl = "https://u:p@h/"\n)
      assert {2, out} = registry_check(repo, body)
      assert out =~ "foo: unknown key"
      assert out =~ "registry[1].name: must be a lowercase slug"
      assert out =~ "registry[1].ecosystem: is required"
      assert out =~ "registry[1].url: must not carry credentials"

      assert List.last(lines(out)) ==
               "autonomous: nothing was started; fix .autonomous.toml and retry"

      assert length(Regex.scan(~r/nothing was started/, out)) == 1
    end
  end

  describe "registries subcommand (feature 060)" do
    @two ~s([[registry]]\nname = "internal-npm"\necosystem = "npm"\nurl = "https://npm.example.internal/"\n) <>
           ~s([[registry]]\nname = "maven-central"\necosystem = "maven"\nurl = "https://m.example.internal/"\n)
    @npm_var "AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM"
    @mvn_var "AUTONOMOUS_REGISTRY_TOKEN_MAVEN_CENTRAL"
    @closing "autonomous: nothing was started; set the variables on the host and retry"

    defp registries(repo, body, env, args \\ []) do
      write_target_file(repo, "version = 1\n" <> body)
      run_registries(repo, env: env, args: args)
    end

    test "unset, empty and 7-character values are each refused with 85", %{repo: repo} do
      for value <- [nil, "", "abcdefg"] do
        assert {85, out} = registries(repo, @two, [{@npm_var, value}, {@mvn_var, "abcdefgh"}])
        assert out =~ "#{@npm_var} is "
        refute out =~ @mvn_var
        if value not in [nil, ""], do: refute(out =~ value)
        assert List.last(lines(out)) == @closing
      end
    end

    test "every problem in one block, declaration order, closing line once", %{repo: repo} do
      assert {85, out} = registries(repo, @two, [{@npm_var, nil}, {@mvn_var, "short"}])

      assert lines(out) == [
               "autonomous: .autonomous.toml declares registries whose token is missing:",
               "autonomous:   #{@npm_var} is not set (registry internal-npm)",
               "autonomous:   #{@mvn_var} is shorter than 8 characters (registry maven-central)",
               @closing
             ]
    end

    test "the token value never appears in output", %{repo: repo} do
      assert {85, out} = registries(repo, @two, [{@npm_var, "tok-aaaa"}, {@mvn_var, "sh"}])
      refute out =~ "tok-aaaa"
      refute out =~ ~s("sh")
    end

    test "success prints variable names in file order, never values", %{repo: repo} do
      assert {0, out} =
               registries(repo, @two, [{@npm_var, "npm-secret-1"}, {@mvn_var, "mvn-secret-2"}])

      assert lines(out) == [@npm_var, @mvn_var]
      refute out =~ "secret"
    end

    test "no registry prints nothing", %{repo: repo} do
      assert {0, ""} = registries(repo, "", [])
    end

    test "an invalid file exits 2, not 85", %{repo: repo} do
      body = ~s([[registry]]\nname = "A"\necosystem = "npm"\nurl = "https://h/"\n)
      assert {2, out} = registries(repo, body, [])
      assert out =~ "registry[1].name"

      assert List.last(lines(out)) ==
               "autonomous: nothing was started; fix .autonomous.toml and retry"
    end

    test "variables of undeclared registries are ignored", %{repo: repo} do
      body = ~s([[registry]]\nname = "internal-npm"\necosystem = "npm"\nurl = "https://h/"\n)

      assert {0, out} =
               registries(repo, body, [
                 {@npm_var, "npm-secret-1"},
                 {@mvn_var, nil},
                 {"AUTONOMOUS_REGISTRY_TOKEN_OTHER", "x"}
               ])

      assert lines(out) == [@npm_var]
    end

    test "check-time drift warnings are not repeated", %{repo: repo} do
      write_target_file(repo, "version = 1\n", commit: true)
      File.write!(Path.join(repo, ".autonomous.toml"), "version = 1\n# edit\n")
      assert {0, ""} = run_registries(repo)
    end
  end

  describe "registries --write-overlay (feature 060)" do
    @one ~s([[registry]]\nname = "internal-npm"\necosystem = "npm"\nurl = "https://h/"\n)

    defp overlay_path(base),
      do: Path.join([base, "state", "registries", "seg", "applied.compose.json"])

    test "names only, null values, agent services only, private modes", %{repo: repo, base: base} do
      path = overlay_path(base)

      assert {0, _} =
               registries(repo, @one, [{@npm_var, "npm-secret-1"}], ["--write-overlay", path])

      raw = File.read!(path)
      refute raw =~ "npm-secret-1"
      doc = Jason.decode!(raw)
      assert Map.keys(doc["services"]) |> Enum.sort() == ["console", "dev", "release"]
      refute Map.has_key?(doc["services"], "engine")

      for {_svc, svc} <- doc["services"] do
        assert svc == %{"environment" => %{@npm_var => nil}}
      end

      import Bitwise
      assert (File.stat!(path).mode &&& 0o777) == 0o600
      assert (File.stat!(Path.dirname(path)).mode &&& 0o777) == 0o700
    end

    test "no file without registries", %{repo: repo, base: base} do
      path = overlay_path(base)
      assert {0, ""} = registries(repo, "", [], ["--write-overlay", path])
      refute File.exists?(path)
    end

    test "no file when a token is missing or the file is invalid", %{repo: repo, base: base} do
      path = overlay_path(base)
      assert {85, _} = registries(repo, @one, [{@npm_var, nil}], ["--write-overlay", path])
      refute File.exists?(path)

      assert {2, _} =
               registries(repo, "foo = 1\n" <> @one, [{@npm_var, "npm-secret-1"}], [
                 "--write-overlay",
                 path
               ])

      refute File.exists?(path)
    end
  end
end
