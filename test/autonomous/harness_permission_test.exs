defmodule Autonomous.HarnessPermissionTest do
  use ExUnit.Case, async: true

  alias Autonomous.Harness.{Events, Permission}

  defp call(name), do: %{"_meta" => %{"claudeCode" => %{"toolName" => name}}}

  test "the four headless tools are denied" do
    for name <- ~w(Agent Task ScheduleWakeup Monitor) do
      assert Permission.decide(call(name)) == :deny, name
    end
  end

  test "every other tool is approved, unknown names included" do
    for name <-
          ~w(Read Write Edit MultiEdit NotebookEdit Bash Grep Glob WebFetch WebSearch Mystery) do
      assert Permission.decide(call(name)) == :approve, name
    end

    assert Permission.decide(%{}) == :approve
    assert Permission.decide(nil) == :approve
  end

  test "the name comes from the same rule as Events: _meta, then kind, then title's first word" do
    assert Permission.decide(%{"kind" => "execute", "title" => "Agent"}) == :approve
    assert Permission.decide(%{"kind" => "other", "title" => "Task do it"}) == :deny
    assert Permission.decide(%{"title" => "Monitor stuff"}) == :deny

    for tc <- [call("Bash"), %{"kind" => "other", "title" => "Agent x"}, %{}] do
      expected =
        if Events.tool_name(tc) in Permission.headless_disallowed(), do: :deny, else: :approve

      assert Permission.decide(tc) == expected
    end
  end
end
