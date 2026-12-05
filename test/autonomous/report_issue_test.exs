defmodule Autonomous.ReportIssueTest do
  use ExUnit.Case, async: false

  alias Autonomous.Report

  @target %{host: "github.com", owner: "acme", repo: "ledger"}

  defp fmt(reason), do: Report.format_reason(reason)

  test "malformed names the accepted forms" do
    out = fmt({:issue, {:malformed, "abc"}})
    assert out =~ ~s("abc")
    assert out =~ "42, #42 or the issue URL"
  end

  test "pull request" do
    out = fmt({:issue, {:pull_request, 7}})
    assert out =~ "#7 is a pull request"
    assert out =~ ":issue"
  end

  test "other repository names both" do
    out =
      fmt({:issue, {:other_repository, %{@target | owner: "other"}, @target}})

    assert out =~ "github.com/other/ledger"
    assert out =~ "github.com/acme/ledger"
  end

  test "unsupported remote names pr_remote" do
    out = fmt({:issue, {:unsupported_remote, "/srv/git/x.git"}})
    assert out =~ "pr_remote"
    assert out =~ "/srv/git/x.git"
  end

  test "not found and closed" do
    assert fmt({:issue, {:not_found, 42}}) =~ "issue #42 was not found"
    assert fmt({:issue, {:closed, 42}}) =~ "issue #42 is closed"
    assert fmt({:issue, {:closed, 42}}) =~ "reopen"
  end

  test "unreadable details, each with a remedy" do
    for detail <- [
          :timeout,
          :bad_response,
          :no_default_branch,
          {:gh_failed, 1, "boom"},
          {:api, ["nope"]},
          {:pr_state, :timeout}
        ] do
      out = fmt({:issue, {:unreadable, detail}})
      assert out =~ "could not read the issue"
      assert out =~ "gh login"
    end

    assert fmt({:issue, {:unreadable, {:gh_failed, 4, "HTTP 401"}}}) =~ "gh exited 4: HTTP 401"
  end

  test "already started names feature, run, status and the remedies" do
    out =
      fmt(
        {:issue,
         {:already_started, %{feature_id: "003", run_id: "r000009", status: :halted, pr_url: nil}}}
      )

    assert out =~ "feature 003"
    assert out =~ "run r000009"
    assert out =~ "halted"
    assert out =~ "continue_run/1"
    assert out =~ "end_run/1"

    with_pr =
      fmt(
        {:issue,
         {:already_started,
          %{feature_id: "003", run_id: "r000009", status: :done, pr_url: "https://x/pull/1"}}}
      )

    assert with_pr =~ "https://x/pull/1"
  end

  test "credentials in detail are masked" do
    prior = Application.fetch_env(:autonomous, :publish_login_token)
    secret = "ghp_super_secret_value_123"
    System.put_env("GH_TOKEN", secret)

    on_exit(fn ->
      System.delete_env("GH_TOKEN")

      case prior do
        {:ok, v} -> Application.put_env(:autonomous, :publish_login_token, v)
        :error -> :ok
      end
    end)

    out = fmt({:issue, {:unreadable, {:gh_failed, 1, "bad credentials #{secret}"}}})
    refute out =~ secret
    assert out =~ "[masked:"
  end

  test "leftover worktree names the path and the remedies" do
    msg =
      Autonomous.Report.format_reason(
        {:issue,
         {:leftover_worktree,
          %{feature_id: "006", run_id: "r000003", status: :failed, path: "/w/004-x"}}}
      )

    assert msg =~ "leftover worktree from feature 006 (run r000003, failed): /w/004-x"
    assert msg =~ "Autonomous.resolve(\"006\")"
    assert msg =~ "git worktree remove /w/004-x"
  end
end
