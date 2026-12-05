defmodule Autonomous.IssueReadIntegrationTest do
  @moduledoc """
  Opt-in real read (feature 051, quickstart §2). Needs a working `gh` login:

      AUTONOMOUS_ISSUE_IT_REPO=<clone> AUTONOMOUS_ISSUE_IT_NUMBER=<open issue> \\
        mise exec -- mix test --include integration test/autonomous/issue_read_integration_test.exs
  """
  use ExUnit.Case, async: false

  alias Autonomous.{Issue, IssueReader, IssueRef}

  @moduletag :integration

  setup do
    repo = System.get_env("AUTONOMOUS_ISSUE_IT_REPO")
    number = System.get_env("AUTONOMOUS_ISSUE_IT_NUMBER")

    if is_nil(repo) or is_nil(number) do
      flunk("set AUTONOMOUS_ISSUE_IT_REPO and AUTONOMOUS_ISSUE_IT_NUMBER")
    end

    {url, 0} = System.cmd("git", ["-C", repo, "remote", "get-url", "origin"])
    {:ok, target} = IssueRef.parse_remote(String.trim(url))
    {:ok, repo: repo, number: String.to_integer(number), target: target}
  end

  test "reads title, labels, body and the default branch", %{
    repo: repo,
    number: number,
    target: target
  } do
    assert {:ok, %Issue{number: ^number} = issue, default_branch} =
             IssueReader.read(target, number, repo: repo)

    assert is_binary(issue.title) and issue.title != ""
    assert is_list(issue.labels)
    assert is_binary(issue.body)
    assert is_binary(default_branch) and default_branch != ""
  end
end
