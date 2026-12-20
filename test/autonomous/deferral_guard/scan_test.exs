defmodule Autonomous.DeferralGuard.ScanTest do
  @moduledoc "Feature 072 (T039): the edge reads tracked manifests only."
  use ExUnit.Case, async: true

  alias Autonomous.DeclaredEnvironment.Manager
  alias Autonomous.DeferralGuard.Scan
  alias Autonomous.Worktree

  setup do
    repo = Path.join(System.tmp_dir!(), "dgscan_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    on_exit(fn -> File.rm_rf(repo) end)
    %{repo: repo, worktree: %Worktree{path: repo, repo: repo, branch: "main", feature_id: "014"}}
  end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp commit(repo, files) do
    for {name, text} <- files do
      File.mkdir_p!(Path.dirname(Path.join(repo, name)))
      File.write!(Path.join(repo, name), text)
    end

    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "files"])
  end

  test "reads the well-known manifests and lockfiles that are tracked", ctx do
    commit(ctx.repo, [
      {"poetry.lock", "poetry\n"},
      {"requirements-dev.txt", "pytest\n"},
      {"README.md", "poetry\n"},
      {"src/package.json", "{}"}
    ])

    assert [{"poetry.lock", "poetry\n"}, {"requirements-dev.txt", "pytest\n"}] =
             Enum.sort(Scan.manifests(ctx.worktree, []))
  end

  test "an untracked manifest is not the project's dependency list", ctx do
    commit(ctx.repo, [{"README.md", "x"}])
    File.write!(Path.join(ctx.repo, "Cargo.lock"), "redis\n")

    assert Scan.manifests(ctx.worktree, []) == []
  end

  test "the declared managers' files count, by path", ctx do
    commit(ctx.repo, [{"tools/versions.txt", "redis 7\n"}, {"other.txt", "redis\n"}])
    managers = [%Manager{name: "asdf", files: ["tools/versions.txt"]}]

    assert Scan.manifests(ctx.worktree, managers) == [{"tools/versions.txt", "redis 7\n"}]
  end

  test "no worktree, or a tree git cannot list, is unreadable", ctx do
    assert Scan.manifests(nil, []) == :unreadable

    gone = %Worktree{
      path: Path.join(ctx.repo, "missing"),
      repo: ctx.repo,
      branch: "main",
      feature_id: "014"
    }

    assert Scan.manifests(gone, []) == :unreadable
  end
end
