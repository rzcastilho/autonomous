defmodule Autonomous.Init.RequestTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Config, PhaseRequest, Prompts}

  defp build(opts \\ []) do
    PhaseRequest.build_init(Keyword.merge([cwd: "/wt/init", attempt: 1], opts))
  end

  test "uses the :init model and the worktree as cwd" do
    request = build()
    assert request.model == Config.model_for(:init)
    assert request.cwd == "/wt/init"
  end

  test "shares the launch env of a phase request" do
    feature = %Autonomous.Feature{
      id: "001",
      number: 1,
      slug: "x",
      path: "/b/001-x.md",
      group: :backlog
    }

    phase = PhaseRequest.build(feature, :specify, cwd: "/wt/init")
    assert build().env == phase.env
  end

  test "carries none of the retired SDK fields (session_id, max_turns, permission set)" do
    request = build()

    for key <- [:session_id, :max_turns, :permission_mode, :allowed_tools, :metadata],
        do: refute(Map.has_key?(request, key))
  end

  test "the attempt 1 prompt is the init pack, the schema and the headless rule" do
    expected =
      Prompts.load("init") <>
        "\n\n---\n" <>
        Prompts.load("init_schema") <>
        "\n\n---\n" <> String.trim_trailing(Prompts.render("headless_rule"))

    assert build().prompt == expected
  end

  test "the prompt carries nothing derived from the options" do
    assert build(cwd: "/a/b").prompt == build(cwd: "/c/d").prompt
  end

  describe "attempt 2" do
    @fork "0123456789abcdef0123456789abcdef01234567"

    defp retry(opts \\ []) do
      build(
        Keyword.merge(
          [attempt: 2, fork: @fork, feedback: "check 2 (file validates) failed:\nbad key\n"],
          opts
        )
      )
    end

    test "is attempt 1's prompt plus the retry text with the two substitutions" do
      expected_tail =
        Prompts.load("init_retry")
        |> String.replace("{{FORK}}", @fork)
        |> String.replace(
          "{{FEEDBACK}}",
          "```\ncheck 2 (file validates) failed:\nbad key\n```"
        )

      assert retry().prompt == build().prompt <> "\n\n---\n" <> expected_tail
      refute retry().prompt =~ "{{"
    end

    test "only the fork and the feedback vary between two attempt-2 prompts" do
      a = retry(feedback: "FEEDBACK-AAA")
      b = retry(feedback: "FEEDBACK-BBB")
      c = retry(feedback: "FEEDBACK-AAA", fork: String.duplicate("f", 40))

      assert String.replace(a.prompt, "FEEDBACK-AAA", "FEEDBACK-BBB") == b.prompt
      assert String.replace(a.prompt, @fork, String.duplicate("f", 40)) == c.prompt
    end

    test "the feedback is fenced; a fence inside it cannot close the block early" do
      feedback = "line\n```toml\nx = 1\n```\n"
      prompt = retry(feedback: feedback).prompt
      assert prompt =~ "````\nline\n```toml\nx = 1\n```\n````"
    end

    test "feedback text is never itself substituted" do
      assert retry(feedback: "mentions {{FORK}} literally").prompt =~
               "mentions {{FORK}} literally"
    end

    test "still carries no session_id" do
      refute Map.has_key?(retry(), :session_id)
    end
  end

  describe "prompt statements (FR-006, US5)" do
    setup do
      %{pack: Prompts.load("init")}
    end

    test "tells the agent which repository sources to read", %{pack: pack} do
      for source <- ["mise.toml", ".tool-versions", "CI workflows", "Dockerfile", "README"] do
        assert pack =~ source or pack =~ String.downcase(source), "missing source #{source}"
      end

      assert pack =~ "Read the repository before writing anything"
    end

    test "state only what the repository states, versions from repository files", %{pack: pack} do
      assert pack =~ "State only what the repository states"
      assert pack =~ "exact version from a repository file"
    end

    test "prefers manager files over setup steps", %{pack: pack} do
      assert pack =~ "Prefer a manager's own files"
      assert pack =~ "over `[image] setup`"
    end

    test "omits keys without evidence", %{pack: pack} do
      assert pack =~ "Leave a key out when the repository gives no evidence"
      assert pack =~ "`version = 1`"
    end

    test "forbids credentials", %{pack: pack} do
      assert pack =~ "Never write a credential"
    end

    test "asks for one closing heading per declared section, keys exact (062)", %{pack: pack} do
      for key <-
            ~w(image.manager image.apt image.capabilities image.setup volume registry run) do
        assert pack =~ "`#{key}`", "missing closing key #{key}"
      end

      assert pack =~ "one `## <key>` heading for each section the file declares"
      assert pack =~ "Under `## image.manager`, write one line per manager"
      assert pack =~ "start each line with the manager's"
      assert pack =~ "name the repository files"
      assert pack =~ "Write no heading for a section the file does not declare"
      assert pack =~ "Do not write a `## version` heading"
      assert build().prompt =~ "## <key>"
    end

    test "writes one file, commits nothing", %{pack: pack} do
      assert pack =~ "Write exactly one file"
      assert pack =~ "Do not commit"
    end
  end
end
