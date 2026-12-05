defmodule Autonomous.HarnessIntegrationPreflightTest do
  @moduledoc """
  Feature 066, US3 (T036): preflight and the worktree scaffold require the integration directory
  of every harness the run routes to, and no other. The stub harness (test-only) keeps its Spec
  Kit skills in `.stub/skills`; Claude Code in `.claude/skills`.
  """
  # Swaps the catalog in `:persistent_term` for the shared-directory case.
  use ExUnit.Case, async: false

  alias Autonomous.{Feature, HarnessCatalog, HarnessRoute, TargetPreflight, Worktree}

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  # A committed target with the Claude scaffold and a real constitution; `extra` dirs are added.
  defp target(extra \\ []) do
    repo = Path.join(System.tmp_dir!(), "hip_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# Real\n\n1. cents.\n")

    for dir <- [".claude/skills" | extra] do
      File.mkdir_p!(Path.join(repo, dir))
      File.write!(Path.join([repo, dir, ".gitkeep"]), "")
    end

    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])
    on_exit(fn -> File.rm_rf(repo) end)
    repo
  end

  defp feature,
    do: %Feature{id: "001", number: 1, slug: "core-ledger", path: "001-core-ledger.md"}

  defp wt_opts(repo, harnesses) do
    root = Path.join(System.tmp_dir!(), "hip_wt_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(root) end)
    [repo: repo, worktree_root: root, harnesses: harnesses]
  end

  describe "TargetPreflight.verify/2" do
    test "a routed harness with no integration directory is refused with its install hint" do
      repo = target()

      assert {:error, problems} =
               TargetPreflight.verify(repo, harnesses: ["claude", "stub"])

      assert [{:harness_integration_missing, "stub", ".stub/skills", "stub-init --here"}] =
               Enum.filter(problems, &match?({:harness_integration_missing, _, _, _}, &1))
    end

    test "every missing directory is reported, one per harness" do
      repo = target()
      File.rm_rf!(Path.join(repo, ".claude"))

      assert {:error, problems} = TargetPreflight.verify(repo, harnesses: ["claude", "stub"])

      assert [{_, "claude", ".claude/skills", _}, {_, "stub", ".stub/skills", _}] =
               Enum.filter(problems, &match?({:harness_integration_missing, _, _, _}, &1))
    end

    test "a harness no route names is not required" do
      repo = target()
      assert :ok = TargetPreflight.verify(repo, harnesses: ["claude"])
      assert :ok = TargetPreflight.verify(repo)
    end

    test "a route that moves everything off the default does not require the default's directory" do
      repo = target([".stub/skills"])
      File.rm_rf!(Path.join(repo, ".claude"))
      git!(repo, ["add", "-A"])
      git!(repo, ["commit", "-q", "-m", "drop claude"])

      assert :ok = TargetPreflight.verify(repo, harnesses: ["stub"])
    end

    test "both directories present passes" do
      repo = target([".stub/skills"])
      assert :ok = TargetPreflight.verify(repo, harnesses: ["claude", "stub"])
    end
  end

  describe "Worktree.create/2" do
    test "creates when the routed harnesses' directories travelled in" do
      repo = target([".stub/skills"])

      assert {:ok, wt} = Worktree.create(feature(), wt_opts(repo, ["claude", "stub"]))
      assert File.dir?(Path.join(wt.path, ".stub/skills"))
    end

    test "aborts, tears the worktree down and names the harness when its directory is missing" do
      repo = target()
      opts = wt_opts(repo, ["claude", "stub"])

      assert {:error, {:harness_integration_missing, "stub", ".stub/skills", _hint}} =
               Worktree.create(feature(), opts)

      refute File.dir?(Path.join(opts[:worktree_root], "001-core-ledger"))
    end

    test "an unrouted harness's directory is not required" do
      repo = target()
      assert {:ok, _wt} = Worktree.create(feature(), wt_opts(repo, ["claude"]))
    end
  end

  describe "a directory two harnesses share" do
    setup do
      key = {HarnessCatalog, :catalog}
      before = :persistent_term.get(key, nil)

      twin =
        "priv/harnesses/claude.json"
        |> File.read!()
        |> Jason.decode!()
        |> Map.put("name", "claude_twin")

      dir = Path.join(System.tmp_dir!(), "hip_cat_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "claude_twin.json"), Jason.encode!(twin))

      assert {:ok, catalog} =
               HarnessCatalog.read(HarnessCatalog.dirs() ++ [dir])

      :persistent_term.put(key, catalog)

      on_exit(fn ->
        if before, do: :persistent_term.put(key, before), else: :persistent_term.erase(key)
        File.rm_rf(dir)
      end)

      :ok
    end

    test "is required once and named by the first harness" do
      assert [{"claude", ".claude/skills", _}] =
               HarnessRoute.integration_dirs(["claude", "claude_twin"])

      repo = target()
      File.rm_rf!(Path.join(repo, ".claude"))

      assert {:error, problems} =
               TargetPreflight.verify(repo, harnesses: ["claude", "claude_twin"])

      assert [{:harness_integration_missing, "claude", ".claude/skills", _}] =
               Enum.filter(problems, &match?({:harness_integration_missing, _, _, _}, &1))
    end
  end
end
