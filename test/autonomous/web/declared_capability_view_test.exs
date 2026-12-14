defmodule Autonomous.Web.DeclaredCapabilityViewTest do
  use ExUnit.Case, async: true

  alias Autonomous.Web.DeclaredCapabilityView

  @annotated {:needs_human,
              {:missing_dependencies, ["playwright", "ffmpeg", "docker"],
               [declared_capabilities: [{"playwright", :web}, {"docker", :docker}]]}}

  @others [
    nil,
    :needs_human,
    "text",
    {:needs_human, {:missing_dependencies, ["libpq-dev"]}},
    {:needs_human, {:missing_dependencies, []}},
    {:empty_checkpoint, :plan}
  ]

  test "items/1 gives one item per annotated name with its key" do
    assert DeclaredCapabilityView.items(@annotated) == [
             %{name: "playwright", key: "image.capabilities.web"},
             %{name: "docker", key: "image.capabilities.docker"}
           ]
  end

  test "items/1 is empty for every other reason" do
    for reason <- @others, do: assert(DeclaredCapabilityView.items(reason) == [])
  end

  test "reason_line/1 gives 063's names-only string for an annotated reason" do
    assert DeclaredCapabilityView.reason_line(@annotated) ==
             "needs human — missing dependencies: playwright, ffmpeg, docker"
  end

  test "reason_line/1 is nil for every other reason" do
    for reason <- @others, do: assert(DeclaredCapabilityView.reason_line(reason) == nil)
  end
end
