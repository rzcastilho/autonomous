defmodule Autonomous.Web.CoreComponentsTest do
  use ExUnit.Case, async: true

  alias Autonomous.Pipeline
  alias Autonomous.Web.CoreComponents

  @phases Pipeline.phases()
  @total length(@phases)

  defp cells(states), do: Map.new(states, fn {phase, state} -> {phase, %{state: state}} end)

  describe "phase_position/1" do
    test "the active cell wins" do
      [p1, p2, p3 | _] = @phases
      phases = cells([{p1, :completed}, {p2, :active}, {p3, :pending}])

      assert CoreComponents.phase_position(phases) == {p2, 2, @total}
    end

    test "without an active cell, the last completed one" do
      [p1, p2, p3 | _] = @phases
      phases = cells([{p1, :completed}, {p2, :completed}, {p3, :pending}])

      assert CoreComponents.phase_position(phases) == {p2, 2, @total}
    end

    test "with nothing started, the first phase at n = 1" do
      [first | _] = @phases

      assert CoreComponents.phase_position(%{}) == {first, 1, @total}
      assert CoreComponents.phase_position(nil) == {first, 1, @total}
    end

    test "total tracks Pipeline.phases/0" do
      assert {_, _, total} = CoreComponents.phase_position(%{})
      assert total == length(Pipeline.phases())
    end
  end

  describe "bugfix workflow (070)" do
    import Phoenix.LiveViewTest, only: [render_component: 2]

    test "phase_position/2 counts the four bugfix phases" do
      phases = cells([{:assess, :completed}, {:review, :active}])

      assert CoreComponents.phase_position(phases, :bugfix) == {:review, 2, 4}
      assert CoreComponents.phase_position(%{}, :bugfix) == {:assess, 1, 4}
    end

    test "the strip renders four cells with the attempt under assess" do
      html =
        render_component(&CoreComponents.phase_strip/1,
          phases: %{},
          workflow: :bugfix,
          attempt: 1
        )

      assert Regex.scan(~r/data-phase="([a-z]+)"/, html, capture: :all_but_first) ==
               [["assess"], ["review"], ["fix"], ["test"]]

      assert html =~ "attempt 1/2"
    end

    test "the visible position line carries the attempt of a bug fix only" do
      label = fn assigns ->
        render_component(&CoreComponents.phase_position_label/1, assigns)
      end

      assert label.(phases: %{}, workflow: :bugfix, attempt: 2, attempt_limit: 3) =~
               "assess · 1/4 · attempt 2/3"

      assert label.(phases: %{}) == label.(phases: %{}, attempt: nil, attempt_limit: nil)
      refute label.(phases: %{}) =~ "attempt"
    end

    test "without the new attributes the strip is the spec-driven one" do
      plain = render_component(&CoreComponents.phase_strip/1, phases: %{})

      assert plain ==
               render_component(&CoreComponents.phase_strip/1,
                 phases: %{},
                 workflow: :sdd,
                 attempt: nil
               )

      refute plain =~ "attempt"
      refute plain =~ ~s(data-phase="assess")
    end
  end

  test "039: the cost gauge is gone" do
    Code.ensure_loaded!(CoreComponents)
    refute function_exported?(CoreComponents, :cost_gauge, 1)
    refute function_exported?(CoreComponents, :gauge_band, 2)
  end
end
