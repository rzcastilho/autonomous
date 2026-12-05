defmodule Autonomous.HarnessDialectTest do
  @moduledoc """
  Feature 066, US4 (T042, T043): each session speaks the dialect of the harness it runs on. The
  request builders take the routed harness (`:harness`) and read the skill invocation, the tool
  words of every prompt pack, the default model and the approval rule from its description. The
  test-only stub harness differs from Claude Code in every one of them; Claude's bytes are the
  065 goldens (`golden_065_test`).
  """
  use ExUnit.Case, async: true

  alias Autonomous.Harness.{Events, Permission}
  alias Autonomous.{Attachments, Feature, HarnessCatalog, PhaseRequest, Prompts, PromptText}
  alias Autonomous.TaskPlan.TaskPhase

  defp feature,
    do: %Feature{id: "001", number: 1, slug: "core", path: "/abs/docs/breakdown/001-core.md"}

  defp build(phase, harness, opts \\ []),
    do: PhaseRequest.build(feature(), phase, [harness: harness, container_engine: false] ++ opts)

  describe "invocation" do
    test "the stub invokes skills with its own template, Claude with the slash command" do
      for {phase, claude, stub} <- [
            {:plan, "/speckit-plan", "$speckit-plan"},
            {:tasks, "/speckit-tasks", "$speckit-tasks"},
            {:analyze, "/speckit-analyze", "$speckit-analyze"},
            {:implement, "/speckit-implement", "$speckit-implement"}
          ] do
        assert build(phase, "claude").prompt =~ claude
        refute build(phase, "claude").prompt =~ "$speckit-"

        assert build(phase, "stub").prompt =~ stub
        refute build(phase, "stub").prompt =~ "/speckit-"
      end
    end

    test "no harness chosen is the built-in default" do
      assert PhaseRequest.build(feature(), :plan, container_engine: false).prompt ==
               build(:plan, HarnessCatalog.default_name()).prompt
    end

    test "every phase's request carries its harness and that harness's model" do
      for phase <- ~w(plan tasks analyze implement converge describe)a do
        claude = build(phase, "claude")
        stub = build(phase, "stub")

        assert {claude.harness, stub.harness} == {"claude", "stub"}
        assert claude.model in ["opus", "sonnet"]
        assert stub.model in ["fast", "deep", "stub-impl"]
      end

      assert build(:implement, "stub").model == "stub-impl"
    end
  end

  describe "tool words" do
    test "headless rule, describe and the implement chunk scopes use the harness's tool names" do
      task_phase = %TaskPhase{number: 1, title: "Setup"}

      for request <- [
            build(:implement, "stub", scope: {:task_phase, task_phase}),
            build(:implement, "stub", scope: :whole_list),
            build(:converge, "stub"),
            build(:describe, "stub")
          ] do
        refute request.prompt =~ ~r/\b(Bash|Read)\b tool/, "Claude tool words in a stub prompt"
        assert request.prompt =~ "shell", "the stub's name for the shell is missing"
      end

      assert build(:describe, "claude").prompt =~ "Bash"
      assert build(:implement, "claude", scope: :whole_list).prompt =~ "Bash"
    end

    test "remediation and attachment text follow the harness" do
      remediation = &PhaseRequest.build_remediation(feature(), &2, harness: &1, prompt: "fix it")
      assert remediation.("claude", "sonnet").prompt =~ "fix it"
      assert remediation.("stub", "fast").harness == "stub"

      attachment = %Autonomous.Attachment{
        original_name: "a.png",
        stored_name: "a.png",
        type: :image,
        media_type: "image/png",
        size: 3,
        sha256: String.duplicate("0", 64)
      }

      feature = %{feature() | attachments: [attachment]}

      claude = Attachments.prompt_block(feature, :specify, "claude")
      stub = Attachments.prompt_block(feature, :specify, "stub")
      assert claude =~ "Read tool"
      assert stub =~ "read_file"
      refute stub =~ "Read tool"
    end

    test "a prompt rendered for each harness has no placeholder left" do
      for name <- ~w(analyze_remediation attachments attachments_specify describe headless_rule),
          harness <- HarnessCatalog.names() do
        refute Prompts.render(name, harness) =~ "{{tool:"
        refute Prompts.render(name, harness) =~ "{{invoke:"
      end
    end

    test "an unknown placeholder is an error, never silently left in a prompt" do
      d = HarnessCatalog.fetch!("stub")
      assert_raise ArgumentError, fn -> PromptText.render("use {{tool:Telepathy}}", d) end
    end
  end

  describe "approval (permission responder)" do
    defp stub_call(name), do: %{"title" => name}

    test "each harness denies its own headless tools and approves the rest" do
      assert Permission.decide(
               %{"_meta" => %{"claudeCode" => %{"toolName" => "Agent"}}},
               "claude"
             ) ==
               :deny

      assert Permission.decide(stub_call("spawn_agent run it"), "stub") == :deny
      assert Permission.decide(stub_call("shell ls"), "stub") == :approve
    end

    test "a name that is excluded for one harness is not for another" do
      assert Permission.headless_disallowed("claude") == ~w(Agent Task ScheduleWakeup Monitor)
      assert Permission.headless_disallowed("stub") == ["spawn_agent"]

      assert Permission.decide(stub_call("Agent x"), "stub") == :approve
      assert Permission.decide(stub_call("spawn_agent x"), "claude") == :approve
    end
  end

  describe "tool vocabulary (Events.tool_name/2)" do
    test "a native name maps to the canonical vocabulary through the description" do
      tools = HarnessCatalog.fetch!("stub").tools

      assert Events.tool_name(%{"title" => "shell ls"}, tools) == "Bash"
      assert Events.tool_name(%{"title" => "read_file x"}, tools) == "Read"
      # unmapped words pass through; the kind map still applies
      assert Events.tool_name(%{"kind" => "execute", "title" => "weird"}, tools) == "Bash"
    end

    test "the meta key is the harness's own: another harness's key is not read" do
      meta = %{"_meta" => %{"claudeCode" => %{"toolName" => "Grep"}}}

      assert Events.tool_name(meta, HarnessCatalog.fetch!("claude").tools) == "Grep"
      refute Events.tool_name(meta, HarnessCatalog.fetch!("stub").tools) == "Grep"
    end
  end
end
