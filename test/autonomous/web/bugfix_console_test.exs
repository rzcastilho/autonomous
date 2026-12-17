defmodule Autonomous.Web.BugfixConsoleTest do
  @moduledoc "Feature 070 (T036): the console's feature slice and drawer follow the workflow."
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias Autonomous.{ConsoleHydration, ConsoleReadModel, WaveHistory}
  alias Autonomous.Web.FeatureDrawerComponent, as: FeatureDrawer

  @now ~U[2026-12-17 12:00:00Z]

  defp recorded(workflow) do
    %{
      feature_id: "014",
      status: :done,
      slug: "login-timeout",
      group: :ad_hoc,
      spec_number: 14,
      workflow: workflow,
      checkpoint: nil,
      phase_attempts: [
        %{
          attempt_id: {"repo", "run", "014", :assess, 1},
          feature_id: "014",
          phase: :assess,
          ordinal: 1,
          bugfix_attempt: if(workflow == :bugfix, do: 1),
          outcome: :ok,
          model: "opus",
          cost_usd: 1.0,
          started_at: nil,
          ended_at: nil
        }
      ]
    }
  end

  defp phase_start(metadata) do
    ConsoleReadModel.new()
    |> ConsoleReadModel.apply_event(
      [:speckit, :phase, :start],
      %{system_time: System.system_time()},
      Map.merge(%{feature_id: "014", phase: :fix}, metadata)
    )
    |> get_in([:features, "014"])
  end

  test "a bugfix phase start puts the workflow and attempt on the slice" do
    assert %{workflow: :bugfix, bugfix_attempt: 2, current_phase: :fix} =
             phase_start(%{bugfix_attempt: 2})
  end

  test "the slice and the recorded row carry the run's attempt limit" do
    assert %{bugfix_max_attempts: 5} = phase_start(%{bugfix_attempt: 1, bugfix_max_attempts: 5})

    detail = %{
      features: [recorded(:bugfix)],
      cost_entries: [],
      settings: %{"bugfix_max_attempts" => 5}
    }

    view = ConsoleReadModel.hydrate(%{active?: false, per_feature: %{}}, detail, @now)

    assert %{bugfix_max_attempts: 5} = row = view.per_feature["014"]

    html = render_component(&FeatureDrawer.feature_drawer/1, feature_id: "014", feature: row)

    assert html =~ "attempt 1/5"
  end

  test "a new attempt drops the previous attempt's cells and keeps the spend" do
    start = fn model, phase, attempt ->
      ConsoleReadModel.apply_event(
        model,
        [:speckit, :phase, :start],
        %{system_time: System.system_time()},
        %{feature_id: "014", phase: phase, bugfix_attempt: attempt}
      )
    end

    stop = fn model, phase ->
      ConsoleReadModel.apply_event(model, [:speckit, :phase, :stop], %{duration: 1}, %{
        feature_id: "014",
        phase: phase,
        outcome: :ok,
        cost: 1.0
      })
    end

    first =
      Enum.reduce([:assess, :review, :fix, :test], ConsoleReadModel.new(), fn phase, model ->
        model |> start.(phase, 1) |> stop.(phase)
      end)

    second = start.(first, :assess, 2)
    slice = second.features["014"]

    assert Map.keys(slice.phases) == [:assess]
    assert slice.bugfix_attempt == 2
    assert slice.spend == first.features["014"].spend

    # A retry or the next phase of the same attempt drops nothing.
    third = second |> stop.(:assess) |> start.(:review, 2)
    assert Enum.sort(Map.keys(third.features["014"].phases)) == [:assess, :review]
  end

  test "a spec-driven phase start adds neither key" do
    slice = phase_start(%{bugfix_attempt: nil})

    refute Map.has_key?(slice, :workflow)
    refute Map.has_key?(slice, :bugfix_attempt)
  end

  test "a recorded bug fix hydrates its workflow, attempt and phase cells" do
    row = ConsoleHydration.from_record(recorded(:bugfix), [], @now)

    assert %{workflow: :bugfix, bugfix_attempt: 1} = row
    assert Map.has_key?(row.phases, :assess)
  end

  test "a recorded spec-driven feature hydrates without the bugfix keys" do
    row = ConsoleHydration.from_record(recorded(:sdd), [], @now)

    refute Map.has_key?(row, :workflow)
    refute Map.has_key?(row, :bugfix_attempt)
  end

  test "an interrupted bug fix marks the next bugfix phase" do
    row = %{status: :running, workflow: :bugfix, current_phase: :review, phases: %{}}

    assert %{phases: %{fix: %{state: :interrupted}}} = WaveHistory.interrupt(row, :ended)
  end

  test "the drawer lists the four bugfix phases" do
    feature =
      recorded(:bugfix)
      |> ConsoleHydration.from_record([], @now)
      |> Map.merge(%{status: :done})

    html =
      render_component(&FeatureDrawer.feature_drawer/1, feature_id: "014", feature: feature)

    assert html =~ "attempt 1/2"
    assert html =~ ~s(data-phase="test")
    refute html =~ ~s(data-phase="specify")
    refute html =~ "specify"
  end
end
