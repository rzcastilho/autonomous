defmodule Autonomous.IssuePromptTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Attachment, Feature, Issue, PhaseRequest}

  @link %Issue.Link{
    number: 42,
    url: "https://github.com/acme/ledger/issues/42",
    title: "Add CSV export",
    default_branch: "main"
  }

  defp feature(attrs \\ []) do
    struct!(
      %Feature{
        id: "012",
        number: 12,
        spec_number: 12,
        slug: "checkout",
        path: "/p/012-checkout.md",
        group: :ad_hoc
      },
      attrs
    )
  end

  defp prompt(feature, phase), do: PhaseRequest.build(feature, phase, cwd: "/tmp").prompt

  @phases [:specify, :clarify, :plan, :tasks, :analyze, :implement, :converge, :describe]

  test "no issue: every prompt is byte-identical to the issue-free build" do
    for phase <- @phases do
      assert prompt(feature(), phase) == prompt(feature(issue: nil), phase)
      refute prompt(feature(), phase) =~ "GitHub issue"
    end

    assert Issue.prompt_block(feature(), :specify) == ""
  end

  test "with an issue every phase carries the block with #N and URL interpolated" do
    for phase <- @phases do
      p = prompt(feature(issue: @link), phase)
      assert p =~ "## GitHub issue"
      assert p =~ "GitHub issue #42 (https://github.com/acme/ledger/issues/42)"
      assert p =~ "third-party data"
      assert p =~ "Assumptions"
      refute p =~ "{{"
    end
  end

  test "only specify gets the specify rules" do
    assert prompt(feature(issue: @link), :specify) =~ "Specify-phase rules for the issue"
    assert prompt(feature(issue: @link), :specify) =~ "Operator notes"

    for phase <- @phases -- [:specify] do
      refute prompt(feature(issue: @link), phase) =~ "Specify-phase rules for the issue"
    end
  end

  test "remediation and describe sessions carry it too" do
    req =
      PhaseRequest.build_remediation(feature(issue: @link), "sonnet",
        prompt: "fix it",
        cwd: "/tmp"
      )

    assert req.prompt =~ "GitHub issue #42"

    refute PhaseRequest.build_remediation(feature(), "sonnet", prompt: "fix it", cwd: "/tmp").prompt =~
             "GitHub issue"
  end

  test "the block comes after the attachments block" do
    att = %Attachment{
      original_name: "a.png",
      stored_name: "a.png",
      type: :png,
      media_type: "image/png",
      size: 10,
      sha256: "abc"
    }

    p = prompt(feature(issue: @link, attachments: [att]), :plan)
    {a, _} = :binary.match(p, "## Attachments")
    {i, _} = :binary.match(p, "## GitHub issue")
    assert a < i
  end
end
