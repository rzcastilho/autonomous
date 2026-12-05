defmodule Autonomous.TargetFileCase do
  @moduledoc """
  Case template for `.autonomous.toml` tests (feature 052).

  Hermetic: every test gets its own temp git repo (`git init -b main`, one empty
  commit). `scripts/target_file.py` runs isolated (`python3 -I`) so nothing from the
  working directory is imported. `seed!/1` is the one-liner the wrapper CLI tests use
  to give their temp repo a committed `version = 1` file.
  """
  use ExUnit.CaseTemplate

  @script Path.expand("../../scripts/target_file.py", __DIR__)
  @minimal "version = 1\n"

  using do
    quote do
      import Autonomous.TargetFileCase
    end
  end

  setup do
    base = Path.join(System.tmp_dir!(), "target_file_#{System.unique_integer([:positive])}")
    repo = Path.join(base, "repo")
    File.mkdir_p!(repo)
    init_repo!(repo)
    on_exit(fn -> File.rm_rf!(base) end)
    {:ok, %{base: base, repo: repo}}
  end

  @doc "Runs git inside `repo` with a fixed identity; raises on failure."
  def git!(repo, args) do
    {out, 0} =
      System.cmd(
        "git",
        ["-c", "user.name=test", "-c", "user.email=test@example.com", "-C", repo | args],
        stderr_to_stdout: true
      )

    out
  end

  @doc "`git init -b main` plus one empty commit."
  def init_repo!(repo) do
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["commit", "-q", "--allow-empty", "-m", "init"])
    repo
  end

  @doc "Writes `text` as `<repo>/.autonomous.toml`; `commit: true` also commits it."
  def write_target_file(repo, text, opts \\ []) do
    path = Path.join(repo, ".autonomous.toml")
    File.write!(path, text)
    if Keyword.get(opts, :commit, false), do: commit_paths!(repo, [".autonomous.toml"])
    path
  end

  @doc "Stages and commits `paths` (relative to `repo`)."
  def commit_paths!(repo, paths) do
    git!(repo, ["add", "--" | paths])
    git!(repo, ["commit", "-q", "-m", "add #{Enum.join(paths, " ")}"])
  end

  @doc "Gives an existing repo (even one with no commit) a committed minimal target file."
  def seed!(repo) do
    path = Path.join(repo, ".autonomous.toml")
    File.write!(path, @minimal)
    git!(repo, ["add", "--", ".autonomous.toml"])
    git!(repo, ["commit", "-q", "-m", "target file"])
    path
  end

  @doc "Runs `target_file.py check --repo <repo>`; returns `{exit, stderr}`."
  def run_target_file(repo, opts \\ []) do
    env = Keyword.get(opts, :env, [])

    {out, status} =
      System.cmd("python3", ["-I", @script, "check", "--repo", repo],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"} | env],
        stderr_to_stdout: true
      )

    {status, out}
  end

  @doc "Runs `target_file.py run-defaults --repo <repo>` (feature 059); returns `{exit, output}`."
  def run_defaults(repo) do
    {out, status} =
      System.cmd("python3", ["-I", @script, "run-defaults", "--repo", repo],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}],
        stderr_to_stdout: true
      )

    {status, out}
  end

  @doc """
  Runs `target_file.py registries --repo <repo>` (feature 060); returns `{exit, output}`.

  `:env` sets host variables (`{name, nil}` unsets); `:args` appends extra arguments.
  """
  def run_registries(repo, opts \\ []) do
    env = Keyword.get(opts, :env, [])

    {out, status} =
      System.cmd(
        "python3",
        ["-I", @script, "registries", "--repo", repo | Keyword.get(opts, :args, [])],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"} | env],
        stderr_to_stdout: true
      )

    {status, out}
  end
end
