defmodule Autonomous.CiFixtureGuardTest do
  @moduledoc """
  Guards over the CI fixture target `test/fixtures/ci_target/` (feature 056).
  Hermetic: reads files and runs the operator validator (`target_file.py`, as
  `target_file_py_test` does); no Docker, no network.
  """
  use ExUnit.Case, async: true

  @fixture "test/fixtures/ci_target"
  @target_file Path.join(@fixture, ".autonomous.toml")
  @manager_file Path.join(@fixture, "bin/fixture-tool")

  defp toml, do: File.read!(@target_file)

  # Values of every `key = [ "a", "b" ]` line, as a flat list of strings.
  defp string_list(text, key) do
    for [_, body] <- Regex.scan(~r/^#{key}\s*=\s*\[(.*)\]\s*$/m, text),
        [_, item] <- Regex.scan(~r/"((?:[^"\\]|\\.)*)"/, body),
        do: item
  end

  test "the fixture validates under the operator validator and prints its capabilities" do
    {out, status} =
      System.cmd(
        "python3",
        [
          "-I",
          "scripts/target_file.py",
          "check",
          "--repo",
          Path.expand(@fixture),
          "--print-capabilities"
        ],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}],
        stderr_to_stdout: true
      )

    # Drift warnings (uncommitted fixture) are allowed; violations are not.
    refute out =~ "problem", "fixture has violations:\n#{out}"
    assert status == 0, "validator exited #{status}:\n#{out}"
    assert out =~ "web=1.49.1 desktop=1 android=0 docker=1"
  end

  test "enables web, desktop and docker, and not android" do
    text = toml()
    assert text =~ ~r/^web\s*=\s*\{\s*playwright\s*=\s*"[0-9.]+"\s*\}/m
    assert text =~ ~r/^desktop\s*=\s*true/m
    assert text =~ ~r/^docker\s*=\s*true/m
    refute text =~ ~r/^android\s*=\s*true/m
  end

  test "declares exactly one manager with install, run, files and path" do
    text = toml()
    assert length(Regex.scan(~r/^\[\[image\.manager\]\]/m, text)) == 1

    for key <- ~w(install run files path) do
      assert string_list(text, key) != [], "manager has no `#{key}` entry"
    end
  end

  test "declares exactly one apt package and one setup step" do
    text = toml()
    assert [_] = string_list(text, "apt")
    assert [_] = string_list(text, "setup")
  end

  test "the manager file exists and is executable in git" do
    assert File.regular?(@manager_file)
    [file] = string_list(toml(), "files")
    assert Path.join(@fixture, file) == @manager_file

    {out, 0} = System.cmd("git", ["ls-files", "-s", "--", @manager_file])

    # `git add -N` or a commit both list the mode; an untracked file lists nothing.
    assert out =~ ~r/^100755 /, "#{@manager_file} is not tracked with mode 0755: #{inspect(out)}"
  end

  # Feature 064: the target file is the only place a Playwright version is declared.
  test "the fixture Playwright pin is an exact MAJOR.MINOR.PATCH and the Dockerfile has none" do
    assert [_, fixture] = Regex.run(~r/playwright\s*=\s*"([^"]+)"/, toml())
    assert fixture =~ ~r/^\d+\.\d+\.\d+$/
    refute File.read!("Dockerfile") =~ "PLAYWRIGHT_VERSION"
  end

  test "the repository root carries no .autonomous.toml" do
    refute File.exists?(".autonomous.toml")
  end
end
