defmodule Autonomous.IssueSessionIsolationTest do
  @moduledoc """
  Feature 051, Principle III: the issue is read orchestrator-side with the
  boot-captured login. No session launch env carries a publishing variable and
  no session-side module reads issues.
  """
  use ExUnit.Case, async: true

  alias Autonomous.{Feature, PhaseRequest}

  @publishing ~w(SSH_AUTH_SOCK GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN)

  test "issue-origin feature requests carry no publishing variable" do
    feature = %Feature{
      id: "001",
      number: 1,
      slug: "core-ledger",
      path: "/abs/docs/breakdown/001-core-ledger.md",
      issue: %Autonomous.Issue.Link{
        number: 42,
        url: "https://github.com/acme/ledger/issues/42",
        title: "Export",
        default_branch: "main"
      }
    }

    for request <- [
          PhaseRequest.build(feature, :specify),
          PhaseRequest.build(feature, :implement),
          PhaseRequest.build_remediation(feature, "sonnet", prompt: "fix it")
        ] do
      env = request.env || %{}
      for key <- @publishing, do: refute(Map.has_key?(env, key))
    end
  end

  test "IssueReader is referenced only by the facade" do
    users =
      "lib/**/*.ex"
      |> Path.wildcard()
      |> Enum.reject(&(&1 in ["lib/autonomous.ex", "lib/autonomous/issue_reader.ex"]))
      |> Enum.filter(fn f ->
        File.read!(f) |> String.replace(~r/#.*$/m, "") |> String.contains?("IssueReader.")
      end)

    assert users == []
  end
end
