defmodule Autonomous.SettingSourceTest do
  use ExUnit.Case, async: true

  alias Autonomous.{RunDefaults, SettingSource}

  defp snapshot(run) do
    {:ok, t} = RunDefaults.decode(Jason.encode!(%{"version" => 1, "run" => run}))
    t
  end

  describe "capture_sources/3" do
    test "covers exactly the nine recorded keys, never pr_base/pr_remote" do
      sources = SettingSource.capture_sources([], nil, [])
      assert map_size(sources) == 9
      refute Map.has_key?(sources, "pr_base")
      refute Map.has_key?(sources, "pr_remote")
      assert Enum.all?(Map.values(sources), &(&1 == "default"))
    end

    test "each source wins in order: recorded, run option, file, default" do
      snap = snapshot(%{"plan_stack" => ["a"], "clarify" => %{"max_rounds" => 2}})

      sources =
        SettingSource.capture_sources(
          [clarify_max_rounds: 3, auto_remediation: false],
          snap,
          [:plan_stack, :clarify_max_rounds]
        )

      # recorded beats option and file
      assert sources["plan_stack"] == "recorded"
      assert sources["clarify_max_rounds"] == "recorded"
      # option beats file/default
      assert sources["auto_remediation"] == "run_option"
      assert sources["interactive_clarify"] == "default"
    end

    test "a file-declared key not given as an option is file, even when equal to the default" do
      snap = snapshot(%{"analyze" => %{"auto_remediation_attempt_limit" => 2}})
      sources = SettingSource.capture_sources([], snap, [])
      assert sources["auto_remediation_attempt_limit"] == "file"
    end

    test "an option beats the file" do
      snap = snapshot(%{"analyze" => %{"auto_remediation_model" => "opus"}})

      assert SettingSource.capture_sources([auto_remediation_model: "sonnet"], snap, [])[
               "auto_remediation_model"
             ] == "run_option"
    end
  end

  describe "config_source/2" do
    test "models: live edit beats file beats default, per phase" do
      snap = snapshot(%{"models" => %{"implement" => "opus", "plan" => "opus"}})
      ctx = %{snapshot: snap, live_edited: MapSet.new([:implement])}

      assert SettingSource.config_source("run.models.implement", ctx) == :live_edit
      assert SettingSource.config_source("run.models.plan", ctx) == :file
      assert SettingSource.config_source("run.models.tasks", ctx) == :default
    end

    test "other keys are file or default" do
      snap = snapshot(%{"limits" => %{"implement_chunk_timeout_per_task_min" => 9}})
      ctx = %{snapshot: snap, live_edited: MapSet.new()}

      assert SettingSource.config_source("run.limits.implement_chunk_timeout_per_task_min", ctx) ==
               :file

      assert SettingSource.config_source("run.limits.phase_timeout_min", ctx) == :default
      assert SettingSource.config_source("run.plan_stack", %{ctx | snapshot: nil}) == :default
    end
  end

  describe "label/1 and normalize/1" do
    test "labels render with spaces, nil reads as recorded" do
      assert SettingSource.label("run_option") == "run option"
      assert SettingSource.label(:live_edit) == "live edit"
      assert SettingSource.label(nil) == "recorded"
    end

    test "normalize maps unknown and nil to :recorded" do
      assert SettingSource.normalize("file") == :file
      assert SettingSource.normalize(nil) == :recorded
      assert SettingSource.normalize("weird") == :recorded
    end
  end
end
