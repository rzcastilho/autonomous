defmodule Autonomous.ImplementPromptTest do
  @moduledoc """
  Feature 065, FR-011: the implement prompt does not describe a turn limit as in force — the
  v3 harness has none, and a prompt that promised one would mislead the session.
  """
  use ExUnit.Case, async: true

  alias Autonomous.{Feature, PhaseRequest}

  defp feature,
    do: %Feature{id: "001", number: 1, slug: "core", path: "/abs/docs/breakdown/001-core.md"}

  @forbidden ~r/turn (limit|cap|budget)|max[ _-]?turns|turns? (remain|left)|limited to \d+ turns/i

  test "the whole-list implement prompt names no turn limit" do
    refute PhaseRequest.build(feature(), :implement).prompt =~ @forbidden
  end

  test "no prompt template names a turn limit" do
    for path <- Path.wildcard("priv/prompts/**/*.md") do
      refute File.read!(path) =~ @forbidden, "#{path} describes a turn limit"
    end
  end

  test "an implement chunk prompt names no turn limit" do
    task_phase = %Autonomous.TaskPlan.TaskPhase{number: 1, title: "Setup"}
    request = PhaseRequest.build(feature(), :implement, scope: {:task_phase, task_phase})

    refute request.prompt =~ @forbidden
  end
end
