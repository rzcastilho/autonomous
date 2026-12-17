defmodule Autonomous.TargetPreflightTest do
  use ExUnit.Case, async: true

  alias Autonomous.TargetPreflight

  defp tmp_repo do
    dir = Path.join(System.tmp_dir!(), "tp_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  # The Spec Kit scaffold a target carries, with a template constitution.
  defp scaffold(repo) do
    File.mkdir_p!(Path.join(repo, ".claude/skills"))
    File.mkdir_p!(Path.join(repo, ".specify/memory"))

    File.write!(
      Path.join(repo, ".specify/memory/constitution.md"),
      "<!-- AUTONOMOUS_TEMPLATE -->\n# Template\n"
    )
  end

  test "verify/1 fails while the template constitution is in place" do
    repo = tmp_repo()
    scaffold(repo)
    assert {:error, problems} = TargetPreflight.verify(repo, check_git: false)
    assert Enum.any?(problems, &match?({:default_constitution, _}, &1))
  end

  test "verify/1 passes for a customized, committed target repo" do
    repo = tmp_repo()
    scaffold(repo)
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# Real\n\n1. cents only.\n")

    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "pack"])

    assert :ok = TargetPreflight.verify(repo)
  end

  test "verify/1 reports an uncommitted constitution when git-checking" do
    repo = tmp_repo()
    scaffold(repo)
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# Real\n\n1. cents.\n")
    git!(repo, ["init", "-q", "-b", "main"])

    assert {:error, problems} = TargetPreflight.verify(repo)
    assert Enum.any?(problems, &match?({:uncommitted, _}, &1))
  end

  test "verify/1 reports missing scaffold on a bare repo" do
    repo = tmp_repo()
    assert {:error, problems} = TargetPreflight.verify(repo, check_git: false)

    assert Enum.any?(
             problems,
             &match?({:harness_integration_missing, "claude", ".claude/skills", _}, &1)
           )

    refute Enum.any?(problems, &match?({:missing, ".claude/settings.json"}, &1))
  end

  # A committed, customized target that tracks its own settings.json.
  defp committed_target do
    repo = tmp_repo()
    scaffold(repo)
    File.write!(Path.join(repo, ".claude/settings.json"), ~s({"env": {"FOO": "bar"}}))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# Real\n\n1. cents.\n")
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "pack"])
    repo
  end

  test "verify(check_remote: true) fails when the target has no remote" do
    repo = committed_target()
    assert {:error, problems} = TargetPreflight.verify(repo, check_remote: true)
    assert Enum.any?(problems, &match?({:no_remote, "origin"}, &1))
  end

  test "verify(check_remote: true) passes once origin is configured" do
    repo = committed_target()
    remote = Path.join(System.tmp_dir!(), "tp_remote_#{System.unique_integer([:positive])}")
    File.mkdir_p!(remote)
    git!(remote, ["init", "-q", "--bare"])
    on_exit(fn -> File.rm_rf(remote) end)
    git!(repo, ["remote", "add", "origin", remote])

    assert :ok = TargetPreflight.verify(repo, check_remote: true)
  end

  test "verify(check_remote: <name>) checks a named remote" do
    repo = committed_target()
    assert {:error, problems} = TargetPreflight.verify(repo, check_remote: "upstream")
    assert Enum.any?(problems, &match?({:no_remote, "upstream"}, &1))
  end

  defp commit_all(repo, msg) do
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", msg])
  end

  test "verify/2 has no :profile option any more — passing one raises" do
    repo = committed_target()
    assert_raise ArgumentError, fn -> TargetPreflight.verify(repo, profile: "strict") end
  end

  test "the pack, its marker, its contract and the install helper are gone" do
    Code.ensure_loaded!(TargetPreflight)

    for {name, arity} <- [
          contract: 0,
          source: 1,
          supply: 1,
          check_worktree: 1,
          check_pack_contract: 1,
          check_pack_contract: 2,
          install: 1,
          install: 2,
          local_settings: 2
        ] do
      refute function_exported?(TargetPreflight, name, arity)
    end

    refute File.exists?(Path.join(:code.priv_dir(:autonomous), "target_pack"))
  end

  describe "committed `.claude/` content is the target's own business" do
    # Everything earlier releases refused (pack contract < 6, the scope-guard
    # hook and its registration, a deny list, a tracked local file, a
    # settings.json that is not an object) now passes preflight untouched.
    test "verify/2 passes and modifies nothing" do
      repo = committed_target()
      File.mkdir_p!(Path.join(repo, ".claude/hooks"))

      files = %{
        ".claude/autonomous-pack.json" => ~s({"contract": 5}),
        ".claude/hooks/scope_guard.py" => "# old hook\n",
        ".claude/settings.json" =>
          Jason.encode!(%{
            "hooks" => %{
              "PreToolUse" => [
                %{"hooks" => [%{"type" => "command", "command" => "scope_guard.py"}]}
              ]
            },
            "permissions" => %{"deny" => ["Bash"]}
          }),
        ".claude/settings.local.json" => "{}"
      }

      for {rel, content} <- files, do: File.write!(Path.join(repo, rel), content)
      git!(repo, ["add", "-f", ".claude/settings.local.json"])
      commit_all(repo, "legacy pack")

      assert :ok = TargetPreflight.verify(repo)
      for {rel, content} <- files, do: assert(File.read!(Path.join(repo, rel)) == content)
    end

    test "a tracked settings.json that is not a JSON object passes preflight" do
      repo = committed_target()
      File.write!(Path.join(repo, ".claude/settings.json"), "[1, 2]")
      commit_all(repo, "odd settings")

      assert :ok = TargetPreflight.verify(repo)
    end
  end

  # ---- bugfix skills (feature 070, T023) ----------------------------------

  describe "workflow: :bugfix" do
    defp bug_target(commands, harness_dir \\ ".claude/skills") do
      repo = tmp_repo()
      scaffold(repo)
      File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# Real\n")

      for command <- commands do
        File.mkdir_p!(Path.join([repo, harness_dir, "speckit-" <> command]))
      end

      repo
    end

    test "passes with the three bug skills" do
      repo = bug_target(["bug-assess", "bug-fix", "bug-test"])
      assert :ok = TargetPreflight.verify(repo, check_git: false, workflow: :bugfix)
    end

    test "names every missing command in one problem, with the folder and the harness" do
      repo = bug_target(["bug-fix"])

      assert {:error, [problem]} =
               TargetPreflight.verify(repo, check_git: false, workflow: :bugfix)

      assert problem ==
               {:bugfix_skills_missing, "claude", ".claude/skills",
                ["speckit-bug-assess", "speckit-bug-test"]}

      assert Autonomous.Report.format_reason(problem) ==
               "harness Claude Code: .claude/skills lacks speckit-bug-assess, speckit-bug-test; " <>
                 "install with: specify extension add bug"
    end

    test "the spec-driven workflow does not look for them" do
      repo = bug_target([])
      assert :ok = TargetPreflight.verify(repo, check_git: false)
      assert :ok = TargetPreflight.verify(repo, check_git: false, workflow: :sdd)
    end

    test "checks each harness routed to assess, fix or test" do
      repo = bug_target(["bug-assess", "bug-fix", "bug-test"])

      assert {:error, problems} =
               TargetPreflight.verify(repo,
                 check_git: false,
                 workflow: :bugfix,
                 harnesses: ["claude", "stub"],
                 bugfix_harnesses: %{assess: "claude", fix: "stub", test: "claude"}
               )

      assert Enum.any?(
               problems,
               &match?({:bugfix_skills_missing, "stub", _, ["speckit-bug-fix"]}, &1)
             )

      refute Enum.any?(problems, &match?({:bugfix_skills_missing, "claude", _, _}, &1))
    end
  end
end
