defmodule Autonomous.PullRequestTest do
  use ExUnit.Case, async: true

  alias Autonomous.{PullRequest, Remediation}

  test "build_args produces the gh pr create argv (head/base/title/body)" do
    args =
      PullRequest.build_args(%{
        head: "feature/002-vote",
        base: "feature/001-core",
        title: "feat(002-vote): autonomous build",
        body: "Stacked on `feature/001-core`."
      })

    assert args == [
             "pr",
             "create",
             "--head",
             "feature/002-vote",
             "--base",
             "feature/001-core",
             "--title",
             "feat(002-vote): autonomous build",
             "--body",
             "Stacked on `feature/001-core`."
           ]
  end

  # ---- feature 062: open/3 with a gh runner seam ----------------------------

  describe "open/3 (feature 062)" do
    @spec_pr %{head: "autonomous-init", base: "main", title: "t", body: "b"}

    test "the runner gets the same argv build_args/1 produces, run in the repo with gh_env" do
      test = self()

      runner = fn args, opts ->
        send(test, {:gh, args, opts})
        {"https://github.com/o/r/pull/3\n", 0}
      end

      assert {:ok, "https://github.com/o/r/pull/3"} =
               PullRequest.open("/some/repo", @spec_pr, gh: runner)

      assert_received {:gh, args, opts}
      assert args == PullRequest.build_args(@spec_pr)
      assert opts[:cd] == "/some/repo"
      assert opts[:stderr_to_stdout] == true
      assert {"GH_PROMPT_DISABLED", "1"} in opts[:env]
    end

    test "a non-zero exit maps to {:gh_failed, code, trimmed output}" do
      runner = fn _args, _opts -> {"boom\n", 4} end

      assert {:error, {:gh_failed, 4, "boom"}} =
               PullRequest.open("/some/repo", @spec_pr, gh: runner)
    end

    test "open/2 is open/3 with no options: the same gh invocation" do
      dir = Path.join(System.tmp_dir!(), "pr_gh_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)
      gh = Path.join(dir, "gh")
      File.write!(gh, "#!/bin/sh\necho \"$@\" > #{dir}/argv\necho https://x/1\n")
      File.chmod!(gh, 0o755)

      prev = System.get_env("PATH")
      System.put_env("PATH", dir <> ":" <> prev)
      on_exit(fn -> System.put_env("PATH", prev) end)

      assert {:ok, "https://x/1"} = PullRequest.open(dir, @spec_pr)

      assert File.read!(Path.join(dir, "argv")) |> String.trim() ==
               Enum.join(PullRequest.build_args(@spec_pr), " ")
    end
  end

  # ---- feature 048: gh runs with the captured publishing env only ----------

  describe "gh_env/1" do
    test "login dir and token both reach gh, plus the non-interactive switches" do
      env =
        PullRequest.gh_env(%{
          "GH_CONFIG_DIR" => "/run/autonomous/gh",
          "GH_TOKEN" => "ghp_token",
          "GITHUB_TOKEN" => nil
        })

      assert {"GH_CONFIG_DIR", "/run/autonomous/gh"} in env
      assert {"GH_TOKEN", "ghp_token"} in env
      assert {"GH_PROMPT_DISABLED", "1"} in env
      assert {"GH_NO_UPDATE_NOTIFIER", "1"} in env
      assert {"GH_SPINNER_DISABLED", "1"} in env
    end

    test "unset values are not passed, so the token wins only when present" do
      env =
        PullRequest.gh_env(%{"GH_CONFIG_DIR" => nil, "GH_TOKEN" => nil, "GITHUB_TOKEN" => nil})

      refute Enum.any?(env, fn {name, _} -> name in ["GH_CONFIG_DIR", "GH_TOKEN"] end)
      assert {"GH_PROMPT_DISABLED", "1"} in env
    end

    test "GITHUB_TOKEN is used when GH_TOKEN is unset" do
      env = PullRequest.gh_env(%{"GH_TOKEN" => nil, "GITHUB_TOKEN" => "ghp_other"})
      assert {"GH_TOKEN", "ghp_other"} in env
    end
  end

  # ---- feature 021: pr_text/2 appends Remediation.pr_note/1 -----------------
  #
  # `Autonomous.pr_text/2` is private and Store-backed (exercised
  # end-to-end by feature_runner_test.exs's stacked-PR tests); what's tested
  # here is the append contract both its branches share (contracts/
  # advanced-record.md §5.2): unconditional `<> Remediation.pr_note(record)`,
  # which is `<> ""` — i.e. byte-identical — when the feature wasn't marked.

  @claude_authored_body "## Summary\n- built the ledger"
  @template_fallback_body "Autonomous build of feature 001 (core-ledger) by " <>
                            "autonomous.\n\nStacked on `main`."

  @record %{
    policy: "proceed",
    attempts_used: 2,
    attempt_limit: 2,
    threshold: "high",
    max_severity: "high",
    findings: [%{"severity" => "high", "title" => "tasks.md has no task for FR-004"}],
    advanced_at: ~U[2026-07-31 12:00:00Z]
  }

  test "pr_note(nil) leaves either branch's PR body byte-identical to today" do
    assert @claude_authored_body <> Remediation.pr_note(nil) == @claude_authored_body
    assert @template_fallback_body <> Remediation.pr_note(nil) == @template_fallback_body
  end

  test "the findings section renders on the Claude-authored branch" do
    body = @claude_authored_body <> Remediation.pr_note(@record)

    assert body =~ @claude_authored_body
    assert body =~ "Advanced with unresolved analyze findings"
    assert body =~ "tasks.md has no task for FR-004"
  end

  test "the findings section renders on the template-fallback branch" do
    body = @template_fallback_body <> Remediation.pr_note(@record)

    assert body =~ @template_fallback_body
    assert body =~ "Advanced with unresolved analyze findings"
    assert body =~ "tasks.md has no task for FR-004"
  end

  # 039: the PR body carries no containment note — the module is gone.
  test "no containment note module remains" do
    refute Code.ensure_loaded?(Autonomous.Containment)
  end

  describe "open_from/3 (062)" do
    alias Autonomous.PullRequest

    test "parses urls; non-zero, bad JSON and a raising runner are errors" do
      ok = fn _a, _o -> {~s([{"url":"u1","number":1},{"url":"u2","number":2}]), 0} end
      assert {:ok, ["u1", "u2"]} = PullRequest.open_from("/r", "b", gh: ok)
      assert {:ok, []} = PullRequest.open_from("/r", "b", gh: fn _, _ -> {"[]", 0} end)
      assert {:error, "boom"} = PullRequest.open_from("/r", "b", gh: fn _, _ -> {"boom\n", 1} end)

      assert {:error, "unreadable gh output: " <> _} =
               PullRequest.open_from("/r", "b", gh: fn _, _ -> {"{}", 0} end)

      assert {:error, _} = PullRequest.open_from("/r", "b", gh: fn _, _ -> raise "x" end)
    end
  end
end
