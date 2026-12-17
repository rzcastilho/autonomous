defmodule Autonomous.WorktreeRevertTest do
  @moduledoc "Reverting a failed bugfix attempt (feature 070, research R5)."
  use ExUnit.Case, async: true

  alias Autonomous.Worktree

  @moduletag :tmp_dir
  @keep ".specify/bugs/"
  @message "speckit: 014 revert bugfix attempt 1"

  setup %{tmp_dir: repo} do
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@example.com"])
    git!(repo, ["config", "user.name", "Tester"])
    git!(repo, ["config", "commit.gpgsign", "false"])

    write(repo, "lib/session.py", "base\n")
    write(repo, "lib/obsolete.py", "old\n")
    write(repo, ".specify/bugs/001-earlier/assessment.md", "earlier\n")
    commit!(repo, "base")

    {:ok, base} = rev(repo)
    wt = %Worktree{path: repo, repo: repo, branch: "main", feature_id: "014"}
    {:ok, wt: wt, base: base, repo: repo}
  end

  test "restores modified and deleted files, removes added ones, keeps the reports, in one commit",
       %{wt: wt, base: base, repo: repo} do
    write(repo, "lib/session.py", "attempt\n")
    write(repo, "lib/new dir/added file.py", "new\n")
    File.rm!(Path.join(repo, "lib/obsolete.py"))
    write(repo, ".specify/bugs/014-login/fix.md", "report\n")
    write(repo, ".specify/bugs/001-earlier/assessment.md", "amended\n")
    commit!(repo, "speckit: 014 checkpoint after fix")

    assert Worktree.revert_attempt(wt, base, @keep, @message) == :ok

    assert read(repo, "lib/session.py") == "base\n"
    assert read(repo, "lib/obsolete.py") == "old\n"
    refute File.exists?(Path.join(repo, "lib/new dir/added file.py"))
    assert read(repo, ".specify/bugs/014-login/fix.md") == "report\n"
    assert read(repo, ".specify/bugs/001-earlier/assessment.md") == "amended\n"

    assert subjects(repo) |> Enum.take(2) == [@message, "speckit: 014 checkpoint after fix"]
    assert git!(repo, ["status", "--porcelain"]) == ""
    assert git!(repo, ["diff", "--name-only", base, "HEAD", "--", "lib"]) == ""
  end

  test "a file replaced by a directory is restored", %{wt: wt, base: base, repo: repo} do
    File.rm!(Path.join(repo, "lib/session.py"))
    write(repo, "lib/session.py/__init__.py", "package\n")
    commit!(repo, "attempt")

    assert Worktree.revert_attempt(wt, base, @keep, @message) == :ok
    assert read(repo, "lib/session.py") == "base\n"
  end

  test ":noop when the attempt changed nothing outside the reports",
       %{wt: wt, base: base, repo: repo} do
    assert Worktree.revert_attempt(wt, base, @keep, @message) == :noop

    write(repo, ".specify/bugs/014-login/assessment.md", "report\n")
    commit!(repo, "reports only")

    assert Worktree.revert_attempt(wt, base, @keep, @message) == :noop
    assert hd(subjects(repo)) == "reports only"
  end

  test "a failing git command reports its stderr", %{wt: wt} do
    assert {:error, detail} = Worktree.revert_attempt(wt, "no-such-ref", @keep, @message)
    assert detail =~ "git diff"
    assert detail =~ "no-such-ref"
  end

  test "a path git cannot restore fails the revert", %{wt: wt, base: base, repo: repo} do
    write(repo, "lib/session.py", "attempt\n")
    commit!(repo, "attempt")
    lib = Path.join(repo, "lib")
    File.chmod!(lib, 0o500)
    on_exit(fn -> File.chmod(lib, 0o700) end)

    assert {:error, detail} = Worktree.revert_attempt(wt, base, @keep, @message)
    assert detail =~ "git checkout"
  end

  defp git!(repo, args) do
    {out, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)
    String.trim(out)
  end

  defp rev(repo), do: {:ok, git!(repo, ["rev-parse", "HEAD"])}
  defp subjects(repo), do: git!(repo, ["log", "--format=%s"]) |> String.split("\n")
  defp read(repo, path), do: File.read!(Path.join(repo, path))

  defp write(repo, path, content) do
    full = Path.join(repo, path)
    File.mkdir_p!(Path.dirname(full))
    File.write!(full, content)
  end

  defp commit!(repo, message) do
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", message])
  end
end
